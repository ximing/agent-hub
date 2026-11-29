import AgentHubCore
import Foundation
import Observation

public struct ExternalInstallationServices: Sendable {
    public var apply: @Sendable (LocalExternalSkillInstallRequest) async throws -> ManagedInstallationRecord
    public var records: @Sendable () async throws -> [ManagedInstallationRecord]
    public var status: @Sendable (ManagedInstallationRecord) async -> ManagedInstallationStatus
    public var uninstall: @Sendable (ManagedInstallationRecord, ManagedInstallationAuthorization) async throws -> Void
    public var setAutomaticUpdates: @Sendable (ManagedInstallationRecord, Bool) async throws -> Void
    public var fetchPreview: @Sendable (String, ExternalSkillSummary, any SkillSourceProvider) async throws -> ExternalSkillPreview
    public init(installer: LocalExternalSkillInstaller, store: ManagedInstallationStore) {
        apply = { try await installer.apply($0) }
        records = { try await store.records() }
        status = { await installer.status(record: $0) }
        uninstall = { try await installer.uninstall(id: $0.id, identity: $0.identity, authorization: $1) }
        setAutomaticUpdates = { try await store.setAutomaticUpdates(id: $0.id, identity: $0.identity, enabled: $1) }
        fetchPreview = { id, summary, provider in
            try await ExternalSourceServices(pluginID: id, provider: { _ in provider }).fetch(summary)
        }
    }
}

@MainActor @Observable
public final class ExternalInstallationCoordinator {
    public private(set) var records: [ManagedInstallationRecord] = []
    public private(set) var integrity: [String: ManagedInstallationStatus] = [:]
    public private(set) var updates: [String: Bool] = [:]
    public private(set) var isBusy = false
    public private(set) var failure: PresentedFailure?
    public private(set) var status = ""
    public private(set) var installedRecord: ManagedInstallationRecord?
    public var onChange: (@MainActor () -> Void)?
    public var mayManage: @MainActor (ManagedInstallationRecord) -> Bool = { $0.identity == .localOnly }
    public let services: ExternalInstallationServices
    public let metadataSync: ExternalReferenceSyncModel
    public let checkouts: LocalExternalSkillCheckoutStore?
    public private(set) var checkoutMessages: [String: String] = [:]
    public private(set) var checkoutRevision = 0

    /// Local checkout path for an imported marketplace Skill. Copy stays disabled until the file exists.
    public func externalCheckoutPath(pluginID: String, externalID: String, slug: String?) -> ExternalCheckoutPath? {
        guard let checkouts else { return nil }
        if let owned = checkouts.record(pluginID: pluginID, externalID: externalID) {
            return ExternalCheckoutPath(path: owned.markdownURL.path, ready: true)
        }
        let installedSlug = records.first { record in
            guard case .externalPlugin(let plugin, let external, _, _, _, _) = record.origin else { return false }
            return plugin == pluginID && external == externalID
        }?.slug
        let candidate = [slug, installedSlug].compactMap { $0 }.first { PluginManifestValidator.validID($0) }
        guard let candidate, let url = checkouts.markdownURL(pluginID: pluginID, slug: candidate) else { return nil }
        return ExternalCheckoutPath(path: url.path, ready: false)
    }

    /// Writes the checkout for a Skill that is already installed on this Mac.
    public func rememberImportedCheckout(preview: ExternalSkillPreview, pluginID: String) {
        guard records.contains(where: { record in
            guard case .externalPlugin(let plugin, let external, _, _, _, _) = record.origin else { return false }
            return plugin == pluginID && external == preview.summary.externalId
        }) else { return }
        if checkouts?.record(pluginID: pluginID, externalID: preview.summary.externalId)?.digest == preview.digest { return }
        rememberCheckout(preview: preview, pluginID: pluginID)
    }
    public init(services: ExternalInstallationServices, metadataSync: ExternalReferenceSyncModel? = nil,
                checkouts: LocalExternalSkillCheckoutStore? = nil) {
        self.services = services; self.metadataSync = metadataSync ?? ExternalReferenceSyncModel(); self.checkouts = checkouts
    }

    public func refresh() async {
        do {
            records = try await services.records().filter { if case .externalPlugin = $0.origin { true } else { false } }
            for record in records { integrity[record.id] = await services.status(record) }
        } catch { failure = externalFailure(error) }
    }
    @discardableResult
    public func install(preview: ExternalSkillPreview, pluginID: String, authorization: ManagedInstallationAuthorization,
                        identity: ManagedInstallationIdentity = .localOnly, existing: ManagedInstallationRecord? = nil,
                        hubAssetID: String? = nil, automaticUpdates: Bool = true) async -> ManagedInstallationRecord? {
        guard !isBusy, preview.canInstall else { return nil }
        if let existing, !mayManage(existing) {
            failure = .init(code: "OWNERSHIP_MISMATCH", message: "请登录此安装所属账户后管理。", status: nil); return nil
        }
        isBusy = true; failure = nil; installedRecord = nil; status = "正在校验并安装…"
        defer { isBusy = false }
        do {
            let record = try await services.apply(.init(identity: existing?.identity ?? identity, pluginID: pluginID,
                externalID: preview.summary.externalId, externalName: preview.summary.name, hubAssetID: hubAssetID ?? existing?.externalHubAssetID,
                upstreamVersion: preview.upstreamVersion, title: preview.summary.title, sourceDirectory: preview.directory,
                authorization: authorization, existingInstallationID: existing?.id, automaticUpdates: automaticUpdates))
            installedRecord = record; status = "已安装到此 Mac。"; updates[record.id] = false
            rememberCheckout(preview: preview, pluginID: pluginID)
            await refresh(); onChange?(); return record
        } catch { failure = externalFailure(error); status = "安装失败，未报告为已安装。"; return nil }
    }

    /// Installs one local copy per distinct skill directory. Agents that share a directory are written once.
    /// A failure stops the rest of the selection and keeps the copies already committed.
    @discardableResult
    public func install(preview: ExternalSkillPreview, pluginID: String, products: [LocalAgentProduct],
                        projectDirectory: URL? = nil, home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
                        identity: ManagedInstallationIdentity = .localOnly, hubAssetID: String? = nil,
                        automaticUpdates: Bool = true) async -> [ManagedInstallationRecord] {
        guard !isBusy, preview.canInstall else { return [] }
        let destinations: [InstallationAgentDestination]
        do {
            destinations = try InstallationAgentSelection.destinations(products: products, home: home, projectDirectory: projectDirectory)
        } catch {
            failure = externalFailure(error)
            status = "所选 Agent 的安装位置无效。"
            return []
        }
        guard !destinations.isEmpty else {
            failure = .init(code: "INVALID_REQUEST", message: "请至少选择一个 Agent。", status: nil)
            status = failure?.message ?? ""
            return []
        }
        isBusy = true; failure = nil; installedRecord = nil
        defer { isBusy = false }
        await refresh()
        guard failure == nil else { status = "无法读取此 Mac 的安装记录。"; return [] }
        var installed: [ManagedInstallationRecord] = []
        var completed: [LocalAgentProduct] = []
        for destination in destinations {
            guard let product = destination.installProduct else { continue }
            status = "正在安装到 \(product.displayName)…"
            do {
                let authorization = try ManagedInstallationAuthorization(home: home, product: product, projectDirectory: projectDirectory)
                let record = try await services.apply(.init(identity: identity, pluginID: pluginID,
                    externalID: preview.summary.externalId, externalName: preview.summary.name, hubAssetID: hubAssetID,
                    upstreamVersion: preview.upstreamVersion, title: preview.summary.title, sourceDirectory: preview.directory,
                    authorization: authorization, existingInstallationID: existingInstallationID(identity: identity, authorization: authorization, pluginID: pluginID, preview: preview), automaticUpdates: automaticUpdates))
                installed.append(record)
                completed.append(product)
                installedRecord = record
                updates[record.id] = false
            } catch {
                let presented = externalFailure(error)
                if completed.isEmpty {
                    failure = presented
                    status = "安装失败，未报告为已安装。"
                } else {
                    let message = InstallationAgentSelection.partialFailureMessage(destinations: destinations,
                        completed: completed, failed: product, underlying: presented.message)
                    failure = .init(code: presented.code, message: message, status: presented.status)
                    status = message
                }
                if !installed.isEmpty { rememberCheckout(preview: preview, pluginID: pluginID) }
                await refresh(); onChange?()
                return installed
            }
        }
        if !installed.isEmpty { rememberCheckout(preview: preview, pluginID: pluginID) }
        status = InstallationAgentSelection.successStatus(for: destinations)
        await refresh(); onChange?()
        return installed
    }

    private func existingInstallationID(identity: ManagedInstallationIdentity, authorization: ManagedInstallationAuthorization,
                                        pluginID: String, preview: ExternalSkillPreview) -> String? {
        let root = authorization.rootURL.standardizedFileURL.path
        let slug = preview.parsedFrontmatter.name
        return records.first { record in
            guard record.identity == identity, record.product == authorization.product, record.slug == slug,
                  record.rootURL.standardizedFileURL.path == root,
                  case .externalPlugin(let plugin, let externalID, _, _, _, _) = record.origin else { return false }
            return plugin == pluginID && externalID == preview.summary.externalId
        }?.id
    }
    public func checkUpdate(record: ManagedInstallationRecord, provider: any SkillSourceProvider, manifest: PluginManifest) async {
        guard !isBusy, case .externalPlugin(_, let id, let name, _, let version, let digest) = record.origin else { return }
        isBusy = true; failure = nil
        defer { isBusy = false }
        do {
            if manifest.capabilities.contains("checkUpdates") {
                let values = try await provider.checkUpdates([.init(externalId: id, externalName: name, upstreamVersion: version)])
                guard let update = values.first(where: { $0.externalId == id }) else { throw PluginError(code: "INVALID_RESPONSE", message: "来源没有返回此 Skill 的更新状态。") }
                updates[record.id] = update.hasUpdate
            } else {
                let fetched = try await services.fetchPreview(manifest.id, .init(externalId: id, slug: record.slug, name: name, title: record.assetName), provider)
                defer { fetched.cleanup() }
                updates[record.id] = fetched.digest != digest
            }
            status = updates[record.id] == true ? "上游有新版本。" : "已是最新版本。"
        } catch { failure = externalFailure(error) }
    }
    public func uninstall(_ record: ManagedInstallationRecord) async {
        guard !isBusy else { return }; isBusy = true; failure = nil
        defer { isBusy = false }
        do {
            guard mayManage(record) else { throw ManagedInstallationError.ownershipMismatch }
            let authorization = try Self.authorization(record)
            try await services.uninstall(record, authorization)
            metadataSync.disableAutomaticSync(record.id)
            status = "已从此 Mac 卸载。"; await refresh(); onChange?()
            removeCheckoutIfUnused(record)
        } catch { failure = externalFailure(error) }
    }
    public func setAutomaticUpdates(_ record: ManagedInstallationRecord, enabled: Bool) async {
        guard !isBusy, mayManage(record) else { return }
        do { try await services.setAutomaticUpdates(record, enabled); await refresh() }
        catch { failure = externalFailure(error) }
    }
    public func checkAutomaticUpdates(plugins: PluginManagementModel) async {
        guard !isBusy, !metadataSync.isSyncing else { return }
        await refresh()
        await syncMarketplaceCheckouts(plugins: plugins)
        for record in records where record.automaticUpdates && mayManage(record) {
            guard integrity[record.id] == .intact else {
                if integrity[record.id] == .modified { status = "本机有修改，未覆盖。" }
                continue
            }
            guard let id = record.externalPluginID, let plugin = plugins.searchablePlugins.first(where: { $0.id == id }) else { continue }
            do {
                let provider = try await plugins.services.provider(id)
                await checkUpdate(record: record, provider: provider, manifest: plugin.manifest)
                guard updates[record.id] == true, !isBusy, mayManage(record) else { continue }
                guard case .externalPlugin(_, let externalID, let name, _, _, _) = record.origin else { continue }
                let preview = try await services.fetchPreview(id, .init(externalId: externalID, slug: record.slug, name: name, title: record.assetName), provider)
                defer { preview.cleanup() }
                guard !Task.isCancelled, mayManage(record), records.first(where: { $0.id == record.id })?.automaticUpdates == true else { continue }
                let authorization = try Self.authorization(record)
                if let updated = await install(preview: preview, pluginID: id, authorization: authorization, existing: record) {
                    await metadataSync.syncUpdateIfSelected(record: updated, preview: preview, manifest: plugin.manifest)
                }
            } catch { failure = externalFailure(error) }
        }
    }
    public func runAutomaticUpdates(plugins: PluginManagementModel) async {
        while !Task.isCancelled {
            await checkAutomaticUpdates(plugins: plugins)
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
        }
    }
    /// Refreshes `~/.agent-hub/external` for imported marketplace skills.
    /// Agent directories stay on their own automatic-update rule.
    private func syncMarketplaceCheckouts(plugins: PluginManagementModel) async {
        guard let checkouts else { return }
        var seen = Set<String>()
        for record in records where mayManage(record) {
            guard case .externalPlugin(let pluginID, let externalID, let name, _, let version, let digest) = record.origin else { continue }
            guard seen.insert(pluginID + "\n" + externalID).inserted else { continue }
            guard let plugin = plugins.searchablePlugins.first(where: { $0.id == pluginID }) else { continue }
            let key = pluginID + "\n" + externalID
            do {
                let provider = try await plugins.services.provider(pluginID)
                let current = checkouts.record(pluginID: pluginID, externalID: externalID)
                if plugin.manifest.capabilities.contains("checkUpdates"), let current, current.digest == digest {
                    let values = try await provider.checkUpdates([.init(externalId: externalID, externalName: name, upstreamVersion: version)])
                    guard let update = values.first(where: { $0.externalId == externalID }) else { continue }
                    if !update.hasUpdate { checkoutMessages.removeValue(forKey: key); continue }
                }
                let preview = try await services.fetchPreview(pluginID, .init(externalId: externalID, slug: record.slug, name: name, title: record.assetName), provider)
                defer { preview.cleanup() }
                if Task.isCancelled { break }
                guard !isBusy, records.contains(where: {
                    guard mayManage($0), case .externalPlugin(let plugin, let external, _, _, _, _) = $0.origin else { return false }
                    return plugin == pluginID && external == externalID
                }) else { continue }
                if checkouts.record(pluginID: pluginID, externalID: externalID)?.digest == preview.digest {
                    checkoutMessages.removeValue(forKey: key)
                    continue
                }
                rememberCheckout(preview: preview, pluginID: pluginID)
            } catch {
                checkoutMessages[key] = "未能更新 ~/.agent-hub 检出，已保留上次成功的文件。"
            }
        }
        guard !isBusy else { return }
        var keeping: [String: Set<String>] = [:]
        for record in records {
            guard case .externalPlugin(let pluginID, let externalID, _, _, _, _) = record.origin else { continue }
            keeping[pluginID, default: []].insert(externalID)
        }
        for (pluginID, ids) in keeping {
            checkouts.prune(pluginID: pluginID, keeping: ids)
        }
    }

    private func rememberCheckout(preview: ExternalSkillPreview, pluginID: String) {
        guard let checkouts else { return }
        let key = pluginID + "\n" + preview.summary.externalId
        guard let slug = preview.parsedFrontmatter.name else {
            checkoutMessages[key] = "这个 Skill 没有合法名称，未写入 ~/.agent-hub。"
            return
        }
        let files = preview.externalPackage.files.map {
            LocalExternalSkillCheckoutFile(relativePath: $0.relativePath, data: $0.data, executable: $0.executable)
        }
        do {
            _ = try checkouts.apply(pluginID: pluginID, externalID: preview.summary.externalId, slug: slug, files: files)
            checkoutMessages.removeValue(forKey: key)
            checkoutRevision += 1
        } catch {
            checkoutMessages[key] = "未能写入 ~/.agent-hub，已保留上次成功的检出。"
            checkoutRevision += 1
        }
    }

    private func removeCheckoutIfUnused(_ record: ManagedInstallationRecord) {
        guard let checkouts, case .externalPlugin(let pluginID, let externalID, _, _, _, _) = record.origin else { return }
        guard !records.contains(where: {
            guard case .externalPlugin(let plugin, let external, _, _, _, _) = $0.origin else { return false }
            return plugin == pluginID && external == externalID
        }) else { return }
        checkouts.remove(pluginID: pluginID, externalIDs: [externalID])
        checkoutMessages.removeValue(forKey: pluginID + "\n" + externalID)
        checkoutRevision += 1
    }

    public static func authorization(_ record: ManagedInstallationRecord) throws -> ManagedInstallationAuthorization {
        try .init(home: record.homeDirectory, product: record.product, projectDirectory: record.projectDirectory, configurationRoot: record.configurationRoot)
    }
}

public struct ExternalCheckoutPath: Equatable, Sendable {
    public var path: String
    public var ready: Bool
}

public extension ManagedInstallationRecord {
    var externalPluginID: String? { if case .externalPlugin(let id, _, _, _, _, _) = origin { id } else { nil } }
    var externalHubAssetID: String? { if case .externalPlugin(_, _, _, let id, _, _) = origin { id } else { nil } }
}
