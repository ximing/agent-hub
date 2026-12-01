import Foundation

public enum ExternalPluginGate: Equatable, Sendable {
    case ready
    case disabled
    case missing
}

public enum ExternalLifecycleError: Error, Equatable, Sendable {
    case noAgent
    case ambiguousReplace
    case invalidDestination
}

public struct ExternalInstallSource: Sendable, Equatable {
    public var pluginID: String
    public var externalID: String
    public var externalName: String
    public var title: String
    public var slug: String?
    public var upstreamVersion: String?
    public var sourceDirectory: URL
    public var hubAssetID: String?

    public init(pluginID: String, externalID: String, externalName: String, title: String, slug: String?,
                upstreamVersion: String?, sourceDirectory: URL, hubAssetID: String? = nil) {
        self.pluginID = pluginID
        self.externalID = externalID
        self.externalName = externalName
        self.title = title
        self.slug = slug
        self.upstreamVersion = upstreamVersion
        self.sourceDirectory = sourceDirectory
        self.hubAssetID = hubAssetID
    }
}

public struct ExternalAgentInstallItem: Sendable, Equatable {
    public var agents: [String]
    public var status: String
    public var installationID: String?
    public var errorCode: String?
    public var message: String?

    public init(agents: [String], status: String, installationID: String? = nil, errorCode: String? = nil, message: String? = nil) {
        self.agents = agents
        self.status = status
        self.installationID = installationID
        self.errorCode = errorCode
        self.message = message
    }
}

public struct ExternalAgentInstallBatch: Sendable {
    public var destinations: [InstallationAgentDestination]
    public var items: [ExternalAgentInstallItem]
    public var records: [ManagedInstallationRecord]

    public init(destinations: [InstallationAgentDestination], items: [ExternalAgentInstallItem], records: [ManagedInstallationRecord]) {
        self.destinations = destinations
        self.items = items
        self.records = records
    }
}

public enum ExternalLifecycle {
    public static func gate(_ registration: PluginRegistration?) -> ExternalPluginGate {
        guard let registration else { return .missing }
        return registration.enabled ? .ready : .disabled
    }

    /// One install per distinct skill directory. A later failure keeps earlier copies and does not start the rest.
    /// `replaceSelectedDirectory` is refused when the selection resolves to more than one directory.
    @MainActor
    public static func installAgents(
        source: ExternalInstallSource,
        products: [LocalAgentProduct],
        projectDirectory: URL?,
        home: URL,
        identity: ManagedInstallationIdentity,
        automaticUpdates: Bool,
        replacePolicy: ManagedSkillReplacePolicy,
        records: [ManagedInstallationRecord],
        apply: @MainActor (LocalExternalSkillInstallRequest) async throws -> ManagedInstallationRecord
    ) async throws -> ExternalAgentInstallBatch {
        if products.isEmpty { throw ExternalLifecycleError.noAgent }
        let destinations = try InstallationAgentSelection.destinations(products: products, home: home, projectDirectory: projectDirectory)
        if destinations.isEmpty { throw ExternalLifecycleError.invalidDestination }
        if replacePolicy == .replaceSelectedDirectory, destinations.count > 1 {
            throw ExternalLifecycleError.ambiguousReplace
        }
        var items: [ExternalAgentInstallItem] = []
        var installed: [ManagedInstallationRecord] = []
        var stopped = false
        var known = records
        for destination in destinations {
            let names = destination.products.map(\.rawValue)
            guard let product = destination.installProduct else { continue }
            if stopped {
                items.append(ExternalAgentInstallItem(agents: names, status: "pending", message: "前一项未完成，未开始。"))
                continue
            }
            do {
                let authorization = try ManagedInstallationAuthorization(home: home, product: product, projectDirectory: projectDirectory)
                let existing = existingInstallationID(records: known, identity: identity, authorization: authorization,
                    pluginID: source.pluginID, externalID: source.externalID, slug: source.slug)
                let record = try await apply(LocalExternalSkillInstallRequest(
                    identity: identity, pluginID: source.pluginID, externalID: source.externalID, externalName: source.externalName,
                    hubAssetID: source.hubAssetID, upstreamVersion: source.upstreamVersion, title: source.title,
                    sourceDirectory: source.sourceDirectory, authorization: authorization, existingInstallationID: existing,
                    automaticUpdates: automaticUpdates, replacePolicy: replacePolicy))
                installed.append(record)
                known.append(record)
                items.append(ExternalAgentInstallItem(agents: names, status: "completed", installationID: record.id))
            } catch {
                let described = describe(error)
                items.append(ExternalAgentInstallItem(agents: names, status: "failed", errorCode: described.code, message: described.message))
                stopped = true
            }
        }
        return ExternalAgentInstallBatch(destinations: destinations, items: items, records: installed)
    }

    /// Uses `checkUpdates` when the plugin declares it. Otherwise compares a freshly fetched package digest.
    /// The function stays on the caller's actor, so the App can touch its model and the CLI can stay off the main actor.
    nonisolated(nonsending)
    public static func remoteHasUpdate(
        externalID: String,
        externalName: String,
        upstreamVersion: String?,
        installedDigest: String,
        capabilities: [String],
        checkUpdates: nonisolated(nonsending) ([ExternalSkillUpdateItem]) async throws -> [ExternalSkillUpdate],
        fetchDigest: nonisolated(nonsending) () async throws -> String
    ) async throws -> Bool {
        if capabilities.contains("checkUpdates") {
            let values = try await checkUpdates([
                ExternalSkillUpdateItem(externalId: externalID, externalName: externalName, upstreamVersion: upstreamVersion)
            ])
            guard let update = values.first(where: { $0.externalId == externalID }) else {
                throw PluginError(code: "INVALID_RESPONSE", message: "来源没有返回此 Skill 的更新状态。")
            }
            return update.hasUpdate
        }
        let fetched = try await fetchDigest()
        return fetched != installedDigest
    }

    public static func describe(_ error: Error) -> (code: String, message: String) {
        if let managed = error as? ManagedInstallationError {
            let code: String
            switch managed {
            case .busy: code = "BUSY"
            case .ownershipMismatch: code = "OWNERSHIP_MISMATCH"
            case .versionConflict: code = "CONFLICT"
            case .unownedTarget, .modifiedTarget, .missingTarget, .corruptState, .recoveryRequired:
                code = "EXTERNAL_WRITE_CONFLICT"
            case .io: code = "INSTALLATION_ERROR"
            default: code = "VALIDATION"
            }
            return (code, managed.localizedDescription)
        }
        if let plugin = error as? PluginError { return (plugin.code, plugin.message) }
        if let intake = error as? SkillIntakeError {
            return ("INVALID_SKILL_PACKAGE", intake.errorDescription ?? String(describing: intake))
        }
        if let lifecycle = error as? ExternalLifecycleError {
            switch lifecycle {
            case .noAgent: return ("VALIDATION", "请至少选择一个 Agent。")
            case .ambiguousReplace: return ("VALIDATION", "覆盖选定目录一次只能指向一个真实 Skill 目录。请只选择一个 Agent，或选择共用同一目录的 Agent。")
            case .invalidDestination: return ("VALIDATION", "所选 Agent 的安装位置无效。")
            }
        }
        if let localized = error as? LocalizedError, let description = localized.errorDescription, !description.isEmpty {
            return ("INSTALLATION_ERROR", description)
        }
        return ("INSTALLATION_ERROR", "安装未完成。")
    }

    public static func mayManage(_ record: ManagedInstallationRecord, serviceURL: String?, accountID: String?, deviceID: String?) -> Bool {
        if record.identity == .localOnly { return true }
        guard let serviceURL, let accountID, let deviceID else { return false }
        return record.identity.accountID == accountID
            && record.identity.deviceID == deviceID
            && record.identity.serviceURL == LocalInstallationStore.normalizeServiceURL(serviceURL)
    }

    static func existingInstallationID(records: [ManagedInstallationRecord], identity: ManagedInstallationIdentity,
                                       authorization: ManagedInstallationAuthorization, pluginID: String,
                                       externalID: String, slug: String?) -> String? {
        guard let slug else { return nil }
        let root = authorization.rootURL.standardizedFileURL.path
        return records.first { record in
            guard record.identity == identity, record.product == authorization.product, record.slug == slug,
                  record.rootURL.standardizedFileURL.path == root,
                  case .externalPlugin(let plugin, let external, _, _, _, _) = record.origin else { return false }
            return plugin == pluginID && external == externalID
        }?.id
    }
}
