import AgentHubContract
import AgentHubCore
import ArgumentParser
import Foundation

struct PluginEnableCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "enable", abstract: "启用已安装插件。不改动已安装的 Skill。")
    @OptionGroup var globals: GlobalOptions
    @Argument var id: String
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await setPluginEnabled(invocation, id: id, enabled: true)
    }
}

struct PluginDisableCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "disable", abstract: "禁用插件。之后不能搜索、拉取或后台更新；已安装的 Skill 保留。")
    @OptionGroup var globals: GlobalOptions
    @Argument var id: String
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await setPluginEnabled(invocation, id: id, enabled: false)
    }
}

struct SourceCheckoutCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "checkout", abstract: "把外部 Skill 写入本机可查看的检出目录。不上传文件。")
    @OptionGroup var globals: GlobalOptions
    @Argument var pluginID: String
    @Argument var externalID: String
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await ExternalInstallationDispatch.checkout(invocation, pluginID: pluginID, externalID: externalID)
    }
}

struct SourcePathCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "path", abstract: "打印外部 Skill 检出的 SKILL.md 路径。")
    @OptionGroup var globals: GlobalOptions
    @Option var plugin: String
    @Option var external: String
    var values: [String: String] { ["plugin": plugin, "external": external] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let context = pluginContext(invocation)
        guard let record = LocalExternalSkillCheckoutStore(home: context.home).record(pluginID: plugin, externalID: external) else {
            throw CLIFailure.usage("no checkout for this external skill")
        }
        return try pluginResult(invocation, value: ["path": record.markdownURL.path, "plugin": plugin, "external": external], text: record.markdownURL.path)
    }
}

struct SourceRevokeMetadataCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "revoke-metadata", abstract: "撤销一条外部安装的元数据同步授权。不删除 Skill 文件。")
    @OptionGroup var globals: GlobalOptions
    @Option(name: .customLong("installation-id")) var installationID: String
    var values: [String: String] { ["installation-id": installationID] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        if installationID.isEmpty { throw CLIFailure.usage("revoke-metadata 需要 --installation-id。") }
        let context = pluginContext(invocation)
        try ExternalMetadataOutboxStore(home: context.home).revoke(installationID: installationID)
        return try finish(invocation, value: ["installationId": installationID, "metadataConsent": "revoked"], text: "已撤销元数据同步授权。")
    }
}

struct SourceSyncMetadataCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "sync-metadata", abstract: "重试已保存的外部引用元数据。不重新安装，不改 Skill 文件。")
    @OptionGroup var globals: GlobalOptions
    @Option(name: .customLong("installation-id")) var installationID: String?
    @Flag(name: .customLong("pending")) var pending = false
    var values: [String: String] {
        var result: [String: String] = [:]
        if let installationID { result["installation-id"] = installationID }
        if pending { result["pending"] = "true" }
        return result
    }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        if pending == (installationID != nil) { throw CLIFailure.usage("sync-metadata needs exactly one of --installation-id or --pending") }
        return try await ExternalInstallationDispatch.syncMetadata(invocation, session: session, installationID: installationID, pending: pending)
    }
}

struct SourceCheckUpdatesCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "check-updates", abstract: "检查外部来源是否有新版本。不安装，不把跳过说成已是最新。")
    @OptionGroup var globals: GlobalOptions
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await ExternalInstallationDispatch.report(invocation, session: session, apply: false, externalOnly: true)
    }
}

struct SourceUpdateCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "update", abstract: "更新已开启自动更新且文件完整的外部 Skill。不使用一次性覆盖。")
    @OptionGroup var globals: GlobalOptions
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await ExternalInstallationDispatch.report(invocation, session: session, apply: true, externalOnly: true)
    }
}

struct SourceConfigureCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "configure", abstract: "打开或关闭一条外部安装的自动更新。")
    @OptionGroup var globals: GlobalOptions
    @Option var id: String
    @Option(name: .customLong("automatic-updates")) var automaticUpdates: String
    var values: [String: String] { ["id": id, "automatic-updates": automaticUpdates] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let enabled = try externalAutomaticUpdates(automaticUpdates)
        try await ExternalInstallationDispatch.configure(invocation, session: session, id: id, enabled: enabled)
        return try finish(invocation, value: ["id": id, "automaticUpdates": enabled ? "true" : "false"], text: enabled ? "已开启自动更新。" : "已固定当前版本。")
    }
}

struct SourceUninstallCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "uninstall", abstract: "卸载一条外部来源安装。不删除已修改的检出，不影响其他 Skill。")
    @OptionGroup var globals: GlobalOptions
    @Option var id: String
    var values: [String: String] { ["id": id] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await ExternalInstallationDispatch.uninstall(invocation, session: session, id: id)
        return try finish(invocation, value: ["id": id, "uninstalled": "true"], text: "已卸载外部来源安装。")
    }
}

struct CheckInstallationUpdatesCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "check-updates", abstract: "按来源检查更新。外部来源只报告是否有新版本；不在这里安装。")
    @OptionGroup var globals: GlobalOptions
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await ExternalInstallationDispatch.report(invocation, session: session, apply: false, externalOnly: false)
    }
}

private struct SourceInstallItemBody: Encodable {
    var agents: [String]
    var status: String
    var installationID: String?
    var errorCode: String?
    var message: String?
    var metadataSync: String?
    var hubAssetId: String?
    var syncErrorCode: String?
}

private struct SourceInstallationBody: Encodable {
    var installed: Bool
    var installation: ManagedInstallationRecord
    var metadataSync: String
    var hubAssetId: String?
    var syncErrorCode: String?
    var agents: [String]
    var items: [SourceInstallItemBody]
}

private final class HeldExternalFetch: @unchecked Sendable {
    var fetched: ExternalSkillFetchResult?
    private var cleaned = false

    func cleanup() {
        guard !cleaned, let fetched else { return }
        cleaned = true
        try? fetched.cleanup()
    }

    deinit { cleanup() }
}

enum ExternalInstallationDispatch {
    static func install(_ invocation: Invocation, command: SourceInstallCommand, session: URLSession) async throws -> CLIResult {
        let products = try externalProducts(command.agent)
        let automaticUpdates = try externalAutomaticUpdates(command.automaticUpdates)
        guard ["global", "project"].contains(command.scope), (command.scope == "project") == (command.project != nil) else {
            throw CLIFailure.usage("scope must be global or project; --project is required only for project scope")
        }
        guard !(command.syncMetadata && command.localOnly) else { throw CLIFailure.usage("--sync-metadata and --local-only are mutually exclusive") }
        guard command.note == nil || command.syncMetadata else { throw CLIFailure.usage("--note requires --sync-metadata") }
        guard command.note.map({ $0.utf16.count <= 4000 }) ?? true else { throw CLIFailure.usage("note must be at most 4000 characters") }
        if command.syncMetadata && invocation.token == nil { throw CLIFailure.unauthenticated("--sync-metadata requires a PAT") }
        let context = pluginContext(invocation)
        let registration = try await requirePlugin(command.pluginID, context: context)
        if !registration.enabled { throw PluginError(code: "PLUGIN_DISABLED", message: "Plugin is missing or disabled.") }
        let project = try externalProject(command.scope, project: command.project)
        let provider = try await context.registry.provider(id: command.pluginID, resolver: context.resolver)
        let fetched = try await provider.fetch(ExternalSkillFetchRequest(externalId: command.externalID, name: command.externalID))
        defer { try? fetched.cleanup() }
        let store = ManagedInstallationStore(directory: context.installationDirectory)
        let known = try await store.records()
        let installer = LocalExternalSkillInstaller(stateDirectory: context.installationDirectory)
        let package = try fetched.readExternalPackage()
        let source = ExternalInstallSource(pluginID: command.pluginID, externalID: command.externalID, externalName: fetched.externalName,
            title: fetched.title, slug: package.suggestedSlug, upstreamVersion: fetched.upstreamVersion, sourceDirectory: fetched.skillDirectory)
        let batch: ExternalAgentInstallBatch
        do {
            batch = try await ExternalLifecycle.installAgents(source: source, products: products, projectDirectory: project, home: context.home,
                identity: .localOnly, automaticUpdates: automaticUpdates,
                replacePolicy: command.replaceSelected ? .replaceSelectedDirectory : .preserveUnmanaged, records: known) { request in
                try await installer.apply(request)
            }
        } catch let error as ExternalLifecycleError {
            let described = ExternalLifecycle.describe(error)
            throw CLIFailure(exitCode: 2, errorCode: "VALIDATION", message: described.message, details: .null)
        }
        guard let primary = batch.records.first else {
            let failed = batch.items.first { $0.status == "failed" }
            throw CLIFailure(exitCode: externalFailureCode(failed?.errorCode), errorCode: failed?.errorCode ?? "INSTALLATION_ERROR",
                message: failed?.message ?? "安装未完成。", details: .null)
        }
        let files = package.files.map { LocalExternalSkillCheckoutFile(relativePath: $0.relativePath, data: $0.data, executable: $0.executable) }
        _ = ExternalCheckoutSync.remember(store: LocalExternalSkillCheckoutStore(home: context.home), pluginID: command.pluginID,
            externalID: command.externalID, slug: package.suggestedSlug, files: files, installationDirectory: context.installationDirectory)
        var metadataSync = command.syncMetadata ? "pending" : "localOnly"
        var hubID: String?
        var syncError: String?
        var metadataByInstallation: [String: MetadataSyncItemOutcome] = [:]
        var record = primary
        if command.syncMetadata {
            let synced = await syncInstalledMetadata(invocation, session: session, context: context, registration: registration, fetched: fetched,
                records: batch.records, note: command.note)
            metadataSync = synced.status
            hubID = synced.hubAssetID
            syncError = synced.errorCode
            metadataByInstallation = synced.byInstallationID
            if let refreshed = try? await store.records(identity: primary.identity).first(where: { $0.id == primary.id }) { record = refreshed }
        }
        let items = batch.items.map { item in
            let outcome = item.installationID.flatMap { metadataByInstallation[$0] }
            return SourceInstallItemBody(agents: item.agents, status: item.status, installationID: item.installationID,
                errorCode: item.errorCode, message: item.message,
                metadataSync: outcome?.status ?? (item.status == "completed" && !command.syncMetadata ? "localOnly" : nil),
                hubAssetId: outcome?.hubAssetID, syncErrorCode: outcome?.errorCode)
        }
        let body = SourceInstallationBody(installed: true, installation: record, metadataSync: metadataSync, hubAssetId: hubID,
            syncErrorCode: syncError, agents: products.map(\.rawValue), items: items)
        let status = metadataSync == "pending" ? "Installed on this Mac; cloud metadata pending. Retry with sources sync-metadata --pending."
            : "Installed on this Mac; metadata: \(metadataSync)."
        let paths = batch.records.map { "\($0.product.rawValue) \(command.scope): \($0.entityURL.path)" }.joined(separator: "\n")
        if batch.items.contains(where: { $0.status == "failed" || $0.status == "pending" }) {
            let failed = batch.items.first { $0.status == "failed" }
            let failure = CLIFailure(exitCode: externalFailureCode(failed?.errorCode), errorCode: failed?.errorCode ?? "VALIDATION",
                message: failed?.message ?? "部分 Agent 未安装。", details: try jsonValue(body))
            return renderOutcome(json: invocation.json, requestId: invocation.requestId, code: failure.exitCode, data: try jsonValue(body), failure: failure, text: status + "\n" + paths)
        }
        return try pluginResult(invocation, value: body, text: "\(status)\n\(paths)")
    }

    static func checkout(_ invocation: Invocation, pluginID: String, externalID: String) async throws -> CLIResult {
        let context = pluginContext(invocation)
        let registration = try await requirePlugin(pluginID, context: context)
        guard registration.enabled else { throw PluginError(code: "PLUGIN_DISABLED", message: "Plugin is missing or disabled.") }
        let provider = try await context.registry.provider(id: pluginID, resolver: context.resolver)
        let fetched = try await provider.fetch(ExternalSkillFetchRequest(externalId: externalID, name: externalID))
        defer { try? fetched.cleanup() }
        let package = try fetched.readExternalPackage()
        let files = package.files.map { LocalExternalSkillCheckoutFile(relativePath: $0.relativePath, data: $0.data, executable: $0.executable) }
        if let message = ExternalCheckoutSync.remember(store: LocalExternalSkillCheckoutStore(home: context.home), pluginID: pluginID,
            externalID: externalID, slug: package.textDraft.suggestedSlug, files: files, installationDirectory: context.installationDirectory) {
            throw CLIFailure(exitCode: 5, errorCode: "EXTERNAL_WRITE_CONFLICT", message: message, details: .null)
        }
        guard let record = LocalExternalSkillCheckoutStore(home: context.home).record(pluginID: pluginID, externalID: externalID) else {
            throw CLIFailure.usage("checkout was not recorded")
        }
        return try pluginResult(invocation, value: ["path": record.markdownURL.path, "plugin": pluginID, "external": externalID], text: record.markdownURL.path)
    }

    static func configure(_ invocation: Invocation, session: URLSession, id: String, enabled: Bool) async throws {
        let context = pluginContext(invocation)
        let record = try await requireExternalRecord(context, id: id, invocation: invocation, session: session)
        try await ManagedInstallationStore(directory: context.installationDirectory).setAutomaticUpdates(id: record.id, identity: record.identity, enabled: enabled)
    }

    static func configureKnown(_ record: ManagedInstallationRecord, enabled: Bool, context: PluginCLIContext) async throws {
        try await ManagedInstallationStore(directory: context.installationDirectory).setAutomaticUpdates(id: record.id, identity: record.identity, enabled: enabled)
    }

    static func uninstall(_ invocation: Invocation, session: URLSession, id: String) async throws {
        let context = pluginContext(invocation)
        let record = try await requireExternalRecord(context, id: id, invocation: invocation, session: session)
        try await uninstallRecord(record, context: context)
    }

    /// `installations uninstall` already holds the ledger record. `localOnly` does not need a Hub login.
    static func uninstallLoaded(_ record: ManagedInstallationRecord, invocation: Invocation, session: URLSession) async throws {
        let context = pluginContext(invocation)
        var service: String?
        var account: String?
        var device: String?
        if invocation.token != nil, let identity = try? await checkoutIdentity(invocation, api: invocation.client(session: session), home: context.home) {
            service = identity.serviceURL
            account = identity.accountID
            device = identity.deviceID
        }
        guard ExternalLifecycle.mayManage(record, serviceURL: service, accountID: account, deviceID: device) else {
            throw CLIFailure(exitCode: 5, errorCode: "EXTERNAL_WRITE_CONFLICT", message: "安装记录不属于当前服务、账户或这台 Mac。", details: .null)
        }
        try await uninstallRecord(record, context: context)
    }

    static func uninstallRecord(_ record: ManagedInstallationRecord, context: PluginCLIContext) async throws {
        guard case .externalPlugin(let pluginID, let externalID, _, _, _, _) = record.origin else {
            throw CLIFailure.usage("这条命令只卸载外部来源。")
        }
        let authorization = try ManagedInstallationAuthorization(home: record.homeDirectory, product: record.product,
            projectDirectory: record.projectDirectory, configurationRoot: record.configurationRoot)
        try await LocalExternalSkillInstaller(stateDirectory: context.installationDirectory).uninstall(id: record.id, identity: record.identity, authorization: authorization)
        try ExternalMetadataOutboxStore(home: context.home).revoke(installationID: record.id)
        let report = await ExternalCheckoutSync.coordinatedRemoveIfUnused(installationDirectory: context.installationDirectory,
            store: LocalExternalSkillCheckoutStore(home: context.home), pluginID: pluginID, externalID: externalID,
            writeGate: processWriteGate())
        if report.ledgerUnavailable {
            throw CLIFailure(exitCode: 2, errorCode: "VALIDATION", message: "安装台账无法读取，未删除检出。", details: .null)
        }
    }

    static func report(_ invocation: Invocation, session: URLSession, apply: Bool, externalOnly: Bool) async throws -> CLIResult {
        let context = pluginContext(invocation)
        let store = ManagedInstallationStore(directory: context.installationDirectory)
        var records = try await externalRecords(context, invocation: invocation, session: session)
        if !externalOnly, invocation.token != nil {
            let client = invocation.client(session: session)
            if let identity = try? await checkoutIdentity(invocation, api: client, home: context.home) {
                let hosted = try await store.records(identity: identity)
                let seen = Set(records.map(\.id))
                records.append(contentsOf: hosted.filter { !seen.contains($0.id) })
            }
        }
        if records.isEmpty {
            throw CLIFailure.usage(apply ? "没有可更新的外部来源安装。" : "没有可检查的外部来源安装。")
        }
        var trusted: TrustedSessionIdentity?
        var authorization: OperationAuthorization = processAuthorization()
        if invocation.token != nil, let identity = try? await checkoutIdentity(invocation, api: invocation.client(session: session), home: context.home) {
            trusted = TrustedSessionIdentity(serviceURL: identity.serviceURL, accountID: identity.accountID, deviceID: identity.deviceID)
            authorization = commandAuthorization(invocation: invocation, session: session, identity: identity)
        }
        var items: [InstallationUpdateItem] = []
        var seen = Set<String>()
        for record in records {
            let key = record.centralEntityKey ?? record.id
            guard seen.insert(key).inserted else { continue }
            if case .externalPlugin = record.origin {
                if apply && !record.automaticUpdates {
                    items.append(InstallationUpdateItem(id: record.id, slug: record.slug, origin: installationOriginName(record.origin), outcome: "skipped",
                        receiptPending: false, message: "已固定当前版本，未覆盖。"))
                    continue
                }
                items.append(await (apply ? updateExternal(record, context: context, trusted: trusted, authorization: authorization) : checkExternal(record, context: context)))
            } else if !externalOnly {
                items.append(await checkHosted(record, invocation: invocation, session: session))
            }
        }
        if apply {
            let bound = authorization
            _ = await syncExternalCheckouts(context, writeGate: { bound.writeGate() })
        }
        return try finishUpdate(invocation, items: items)
    }

    static func updateExternal(_ record: ManagedInstallationRecord, context: PluginCLIContext,
                               trusted: TrustedSessionIdentity? = nil, authorization: OperationAuthorization? = nil,
                               contentChecks: ExternalContentCheckSchedule? = nil) async -> InstallationUpdateItem {
        let authorization = authorization ?? processAuthorization()
        let origin = installationOriginName(record.origin)
        guard case .externalPlugin(let pluginID, let externalID, let name, _, _, _) = record.origin else {
            return InstallationUpdateItem(id: record.id, slug: record.slug, origin: origin, outcome: "skipped", receiptPending: false, message: "不是外部来源。")
        }
        let installer = LocalExternalSkillInstaller(stateDirectory: context.installationDirectory)
        let held = HeldExternalFetch()
        let outcome = await ExternalSkillUpdateService.update(
            record: record, trusted: trusted, authorization: authorization, requireAutomaticUpdates: true,
            verifyContent: contentChecks == nil, contentChecks: contentChecks,
            intact: { await installer.status(record: record) == .intact },
            registration: { try? await context.registry.plugin(id: pluginID) },
            integrityMessage: "本机有修改，未覆盖。",
            checkUpdates: { items in
                let provider = try await context.registry.provider(id: pluginID, resolver: context.resolver)
                return try await provider.checkUpdates(items)
            },
            fetchDigest: {
                let provider = try await context.registry.provider(id: pluginID, resolver: context.resolver)
                let fetched = try await provider.fetch(ExternalSkillFetchRequest(externalId: externalID, name: name))
                held.fetched = fetched
                return try fetched.readExternalPackage().treeDigest
            },
            fetch: {
                if let fetched = held.fetched { return fetched }
                let provider = try await context.registry.provider(id: pluginID, resolver: context.resolver)
                let fetched = try await provider.fetch(ExternalSkillFetchRequest(externalId: externalID, name: name))
                held.fetched = fetched
                return fetched
            },
            apply: { (fetched: ExternalSkillFetchResult) in
                let fileAuthorization = try ManagedInstallationAuthorization(home: record.homeDirectory, product: record.product,
                    projectDirectory: record.projectDirectory, configurationRoot: record.configurationRoot)
                let hubAssetID: String?
                if case .externalPlugin(_, _, _, let hub, _, _) = record.origin { hubAssetID = hub } else { hubAssetID = nil }
                return try await installer.apply(LocalExternalSkillInstallRequest(identity: record.identity, pluginID: pluginID, externalID: externalID,
                    externalName: name, hubAssetID: hubAssetID, upstreamVersion: fetched.upstreamVersion, title: fetched.title,
                    sourceDirectory: fetched.skillDirectory, authorization: fileAuthorization, existingInstallationID: record.id,
                    automaticUpdates: record.automaticUpdates, access: authorization.access, replacePolicy: .preserveUnmanaged))
            },
            remember: { fetched in
                if let package = try? fetched.readExternalPackage() {
                    let files = package.files.map { LocalExternalSkillCheckoutFile(relativePath: $0.relativePath, data: $0.data, executable: $0.executable) }
                    _ = ExternalCheckoutSync.remember(store: LocalExternalSkillCheckoutStore(home: context.home), pluginID: pluginID, externalID: externalID,
                        slug: package.textDraft.suggestedSlug, files: files, installationDirectory: context.installationDirectory)
                }
            },
            enqueueMetadata: { updated, fetched in
                defer { held.cleanup() }
                guard let registration = try? await context.registry.plugin(id: pluginID) else { return }
                let outbox = ExternalMetadataOutboxStore(home: context.home)
                guard let snapshot = try? outbox.load(), let consent = snapshot.consents[updated.id] else { return }
                let expected = ExternalMetadataAuthorization(installationID: updated.id, serviceURL: consent.serviceURL,
                    accountID: consent.accountID, generation: consent.generation)
                let linkedHub: String?
                if case .externalPlugin(_, _, _, let hub, _, _) = updated.origin { linkedHub = hub } else { linkedHub = nil }
                guard let entry = try? ExternalMetadataSync.makeEntry(record: updated, policy: registration.manifest.metadataSyncPolicy,
                    title: registration.manifest.metadataSyncPolicy.allowTitle ? fetched.title : updated.slug, tags: [], note: "",
                    pluginID: registration.id, externalID: fetched.externalId, externalName: fetched.externalName,
                    upstreamVersion: fetched.upstreamVersion, digest: updated.outputDigest, locatorHints: fetched.locatorHints,
                    serviceURL: consent.serviceURL, accountID: consent.accountID, hubAssetID: linkedHub) else { return }
                _ = try? outbox.refresh(entry, expected: expected)
            })
        if outcome.outcome != "updated" { held.cleanup() }
        return InstallationUpdateItem(id: record.id, slug: outcome.slug, origin: origin, outcome: outcome.outcome, receiptPending: false,
            errorCode: outcome.errorCode, message: outcome.message)
    }

    static func checkExternal(_ record: ManagedInstallationRecord, context: PluginCLIContext) async -> InstallationUpdateItem {
        let origin = installationOriginName(record.origin)
        guard case .externalPlugin(let pluginID, let externalID, let name, _, let version, let digest) = record.origin else {
            return InstallationUpdateItem(id: record.id, slug: record.slug, origin: origin, outcome: "skipped", receiptPending: false, message: "不是外部来源。")
        }
        let registration = try? await context.registry.plugin(id: pluginID)
        switch ExternalLifecycle.gate(registration) {
        case .disabled:
            return InstallationUpdateItem(id: record.id, slug: record.slug, origin: origin, outcome: "skipped", receiptPending: false, message: ExternalCheckoutSync.disabledMessage)
        case .missing:
            return InstallationUpdateItem(id: record.id, slug: record.slug, origin: origin, outcome: "skipped", receiptPending: false, message: ExternalCheckoutSync.missingMessage)
        case .ready:
            break
        }
        guard let registration else {
            return InstallationUpdateItem(id: record.id, slug: record.slug, origin: origin, outcome: "skipped", receiptPending: false, message: ExternalCheckoutSync.missingMessage)
        }
        do {
            let provider = try await context.registry.provider(id: pluginID, resolver: context.resolver)
            let hasUpdate = try await ExternalLifecycle.remoteHasUpdate(externalID: externalID, externalName: name, upstreamVersion: version,
                installedDigest: digest, capabilities: registration.manifest.capabilities, verifyContent: true, checkUpdates: { try await provider.checkUpdates($0) },
                fetchDigest: {
                    let fetched = try await provider.fetch(ExternalSkillFetchRequest(externalId: externalID, name: name))
                    defer { try? fetched.cleanup() }
                    return try fetched.readExternalPackage().treeDigest
                })
            if hasUpdate {
                return InstallationUpdateItem(id: record.id, slug: record.slug, origin: origin, outcome: "available", receiptPending: false, message: "上游有新版本。")
            }
            return InstallationUpdateItem(id: record.id, slug: record.slug, origin: origin, outcome: "skipped", receiptPending: false, message: "已是当前版本。")
        } catch {
            let described = ExternalLifecycle.describe(error)
            return InstallationUpdateItem(id: record.id, slug: record.slug, origin: origin, outcome: "failed", receiptPending: false,
                errorCode: described.code, message: described.message)
        }
    }

    static func syncExternalCheckouts(_ context: PluginCLIContext, shouldContinue: @Sendable () async -> Bool = { true },
                                      writeGate: @Sendable () -> Bool = { true }) async -> ExternalCheckoutSyncReport {
        let store = ManagedInstallationStore(directory: context.installationDirectory)
        let records: [ManagedInstallationRecord]
        do { records = try await store.records() } catch {
            return ExternalCheckoutSyncReport(ledgerUnavailable: true)
        }
        let registrations = (try? await context.registry.list()) ?? []
        let byID = Dictionary(registrations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return await ExternalCheckoutSync.sync(records: records, listIsComplete: true,
            mayManage: { ExternalLifecycle.mayManage($0, serviceURL: nil, accountID: nil, deviceID: nil) || $0.identity == .localOnly },
            registration: { byID[$0] },
            checkUpdates: { id, items in try await context.registry.provider(id: id, resolver: context.resolver).checkUpdates(items) },
            fetch: { pluginID, externalID, name, slug in
                let provider = try await context.registry.provider(id: pluginID, resolver: context.resolver)
                let fetched = try await provider.fetch(ExternalSkillFetchRequest(externalId: externalID, name: name))
                defer { try? fetched.cleanup() }
                let package = try fetched.readExternalPackage()
                return ExternalCheckoutPayload(digest: package.treeDigest, slug: package.textDraft.suggestedSlug,
                    files: package.files.map { LocalExternalSkillCheckoutFile(relativePath: $0.relativePath, data: $0.data, executable: $0.executable) })
            },
            store: LocalExternalSkillCheckoutStore(home: context.home),
            stillReferenced: { pluginID, externalID in
                records.contains { record in
                    guard case .externalPlugin(let plugin, let external, _, _, _, _) = record.origin else { return false }
                    return plugin == pluginID && external == externalID
                }
            },
            installationDirectory: context.installationDirectory,
            shouldContinue: shouldContinue,
            writeGate: writeGate)
    }

    static func syncMetadata(_ invocation: Invocation, session: URLSession, installationID: String?, pending: Bool) async throws -> CLIResult {
        if invocation.token == nil { throw CLIFailure.unauthenticated("sync-metadata requires a PAT") }
        let context = pluginContext(invocation)
        let client = invocation.client(session: session)
        let me = try await client.me()
        let service = LocalInstallationStore.normalizeServiceURL(invocation.baseURL.absoluteString)
        let account = me.account.id.raw
        let store = ExternalMetadataOutboxStore(home: context.home)
        let snapshot = try store.load()
        let selected = snapshot.entries.filter { entry in
            if let installationID { return entry.installationID == installationID }
            return pending
        }
        if selected.isEmpty { throw CLIFailure.usage("没有待同步的元数据。不会重新安装。") }
        var items: [[String: String]] = []
        var failed: CLIFailure?
        for entry in selected {
            if entry.accountID != account || entry.serviceURL != service {
                items.append(["installationId": entry.installationID, "metadataSync": "skipped", "message": "当前账户与待同步记录不一致，未发送。"])
                failed = CLIFailure(exitCode: 8, errorCode: "FORBIDDEN", message: "当前账户与待同步记录不一致，未发送。", details: .null)
                continue
            }
            do {
                let asset = try await publish(entry, client: client, service: service, account: account, context: context, emptyDescriptionIsNull: true)
                try store.drop(entryID: entry.id)
                items.append(["installationId": entry.installationID, "metadataSync": "synced", "hubAssetId": asset.id.raw])
            } catch ExternalMetadataError.consentRevoked {
                items.append(["installationId": entry.installationID, "metadataSync": "skipped", "message": "元数据授权已撤销，未发送。"])
            } catch {
                let failure = metadataFailure(error)
                failed = failure
                items.append(["installationId": entry.installationID, "metadataSync": "pending", "errorCode": failure.errorCode])
            }
        }
        let data = try jsonValue(items)
        if let failed {
            return renderOutcome(json: invocation.json, requestId: invocation.requestId, code: failed.exitCode, data: data, failure: failed, text: failed.message)
        }
        return try pluginResult(invocation, value: items, text: "已同步 \(items.count) 条元数据。")
    }
}

private func setPluginEnabled(_ invocation: Invocation, id: String, enabled: Bool) async throws -> CLIResult {
    let context = pluginContext(invocation)
    _ = try await requirePlugin(id, context: context)
    try await context.registry.setEnabled(id: id, enabled: enabled)
    let record = try await requirePlugin(id, context: context)
    return try pluginResult(invocation, value: PluginDisplay(record), text: enabled ? "Enabled \(id)" : "Disabled \(id)")
}

private func externalProducts(_ names: [String]) throws -> [LocalAgentProduct] {
    if names.isEmpty { throw CLIFailure.usage("请至少选择一个 Agent。") }
    var seen = Set<String>()
    return try names.map { name in
        guard seen.insert(name).inserted else { throw CLIFailure.usage("duplicate agent \(name)") }
        guard let product = LocalAgentProduct(rawValue: name) else {
            throw CLIFailure.usage("agent must be \(LocalAgentProduct.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        return product
    }
}

func externalAutomaticUpdates(_ raw: String?) throws -> Bool {
    switch raw {
    case nil, "true": true
    case "false": false
    default: throw CLIFailure.usage("--automatic-updates 只能是 true 或 false。")
    }
}

private func externalProject(_ scope: String, project: String?) throws -> URL? {
    guard scope == "project" else { return nil }
    guard let project else { throw CLIFailure.usage("scope must be global or project; --project is required only for project scope") }
    let path = (project as NSString).expandingTildeInPath
    guard path.hasPrefix("/") else { throw CLIFailure.usage("--project 必须是绝对路径。") }
    return URL(fileURLWithPath: path, isDirectory: true)
}

func externalFailureCode(_ code: String?) -> Int32 {
    switch code {
    case "BUSY", "EXTERNAL_WRITE_CONFLICT", "OWNERSHIP_MISMATCH": return 5
    case "CONFLICT": return 4
    case "AUTH_REQUIRED", "UNAUTHENTICATED": return 3
    case "NETWORK_UNAVAILABLE", "PLUGIN_TIMEOUT", "GIT_FAILED", "NETWORK": return 6
    case "PLUGIN_DISABLED", "BINARY_NOT_FOUND", "UNSUPPORTED_ACTION", "UNSUPPORTED": return 7
    case "UNSAFE_REGISTRY", "FORBIDDEN", "INSTALLATION_ERROR": return 8
    default: return 2
    }
}

private struct MetadataSyncItemOutcome {
    var status: String
    var hubAssetID: String?
    var errorCode: String?
}

private struct MetadataSyncOutcome {
    var status: String
    var hubAssetID: String?
    var errorCode: String?
    var byInstallationID: [String: MetadataSyncItemOutcome]
}

private func syncInstalledMetadata(_ invocation: Invocation, session: URLSession, context: PluginCLIContext, registration: PluginRegistration,
                                   fetched: ExternalSkillFetchResult, records: [ManagedInstallationRecord], note: String?) async -> MetadataSyncOutcome {
    let client = invocation.client(session: session)
    let me: Me
    do { me = try await client.me() } catch {
        let code = metadataFailure(error).errorCode
        let outcomes = Dictionary(uniqueKeysWithValues: records.map {
            ($0.id, MetadataSyncItemOutcome(status: "pending", hubAssetID: nil, errorCode: code))
        })
        return MetadataSyncOutcome(status: "pending", hubAssetID: nil, errorCode: code, byInstallationID: outcomes)
    }
    let service = invocation.baseURL.absoluteString
    let account = me.account.id.raw
    let outbox = ExternalMetadataOutboxStore(home: context.home)
    var hub: String?
    var errorCode: String?
    var revoked = false
    var outcomes: [String: MetadataSyncItemOutcome] = [:]
    for record in records {
        do {
            let entry = try ExternalMetadataSync.makeEntry(record: record, policy: registration.manifest.metadataSyncPolicy,
                title: registration.manifest.metadataSyncPolicy.allowTitle ? fetched.title : record.slug,
                tags: registration.manifest.metadataSyncPolicy.allowTags ? invocation.tags : [], note: note ?? "",
                pluginID: registration.id, externalID: fetched.externalId, externalName: fetched.externalName,
                upstreamVersion: fetched.upstreamVersion, digest: record.outputDigest, locatorHints: fetched.locatorHints,
                serviceURL: service, accountID: account)
            try outbox.enqueue(entry)
            let asset = try await publish(entry, client: client, service: LocalInstallationStore.normalizeServiceURL(service), account: account,
                context: context, emptyDescriptionIsNull: true)
            try outbox.drop(entryID: entry.id)
            hub = asset.id.raw
            outcomes[record.id] = MetadataSyncItemOutcome(status: "synced", hubAssetID: asset.id.raw, errorCode: nil)
        } catch ExternalMetadataError.consentRevoked {
            revoked = true
            outcomes[record.id] = MetadataSyncItemOutcome(status: "skipped", hubAssetID: nil, errorCode: nil)
        } catch {
            let code = metadataFailure(error).errorCode
            errorCode = code
            outcomes[record.id] = MetadataSyncItemOutcome(status: "pending", hubAssetID: nil, errorCode: code)
        }
    }
    if errorCode != nil {
        return MetadataSyncOutcome(status: "pending", hubAssetID: hub, errorCode: errorCode, byInstallationID: outcomes)
    }
    if revoked, hub == nil {
        return MetadataSyncOutcome(status: "skipped", hubAssetID: nil, errorCode: nil, byInstallationID: outcomes)
    }
    return MetadataSyncOutcome(status: "synced", hubAssetID: hub, errorCode: nil, byInstallationID: outcomes)
}

func pendingMetadataSyncItems(context: PluginCLIContext, client: HubAPIClient, service: String, account: String,
                              isCurrent: @escaping @Sendable () async -> Bool) async -> [SyncLaneItem] {
    let store = ExternalMetadataOutboxStore(home: context.home)
    let snapshot: ExternalMetadataSnapshot
    do {
        snapshot = try store.load()
    } catch {
        return [SyncLaneItem(lane: "metadata", target: "*", status: .failed, exitCode: 2, message: "元数据队列无法读取，未发送。", wrote: false, errorCode: "VALIDATION")]
    }
    if snapshot.entries.isEmpty {
        return [SyncLaneItem(lane: "metadata", target: "*", status: .skipped, exitCode: 0, message: "没有待同步的元数据。", wrote: false)]
    }
    let currentService = LocalInstallationStore.normalizeServiceURL(service)
    var items: [SyncLaneItem] = []
    for entry in snapshot.entries {
        let entryService = LocalInstallationStore.normalizeServiceURL(entry.serviceURL)
        if entry.accountID != account || entryService != currentService {
            items.append(SyncLaneItem(lane: "metadata", target: entry.installationID, status: .failed, exitCode: 8,
                message: "当前账户与待同步记录不一致，未发送。", wrote: false, errorCode: "FORBIDDEN"))
            continue
        }
        if await !isCurrent() {
            items.append(SyncLaneItem(lane: "metadata", target: entry.installationID, status: .failed, exitCode: 2,
                message: "已取消，未写入。", wrote: false, stopsLaterLanes: true, errorCode: "CANCELLED"))
            break
        }
        do {
            _ = try await publish(entry, client: client, service: currentService, account: account, context: context,
                isCurrent: { await isCurrent() }, emptyDescriptionIsNull: true)
            try store.drop(entryID: entry.id)
            items.append(SyncLaneItem(lane: "metadata", target: entry.installationID, status: .completed, exitCode: 0,
                message: "已同步元数据。", wrote: true))
        } catch ExternalMetadataError.consentRevoked {
            items.append(SyncLaneItem(lane: "metadata", target: entry.installationID, status: .skipped, exitCode: 0,
                message: "元数据授权已撤销，未发送。", wrote: false))
        } catch is CancellationError {
            items.append(SyncLaneItem(lane: "metadata", target: entry.installationID, status: .failed, exitCode: 2,
                message: "已取消，未写入。", wrote: false, stopsLaterLanes: true, errorCode: "CANCELLED"))
            break
        } catch {
            let failure = metadataFailure(error)
            items.append(SyncLaneItem(lane: "metadata", target: entry.installationID, status: .pending, exitCode: failure.exitCode,
                message: failure.message, wrote: false, followUp: "metadata", errorCode: failure.errorCode))
        }
    }
    return items
}

private func publish(_ entry: ExternalMetadataEntry, client: HubAPIClient, service: String, account: String, context: PluginCLIContext,
                     isCurrent: @escaping () async -> Bool = { true },
                     emptyDescriptionIsNull: Bool) async throws -> Asset {
    let outbox = ExternalMetadataOutboxStore(home: context.home)
    let snapshot = try outbox.load()
    let serviceURL = LocalInstallationStore.normalizeServiceURL(service)
    guard let consent = snapshot.consents[entry.installationID],
          consent.accountID == account,
          LocalInstallationStore.normalizeServiceURL(consent.serviceURL) == serviceURL,
          consent.generation > (snapshot.revokedGenerations[entry.installationID] ?? 0),
          snapshot.entries.contains(where: { $0.id == entry.id }) else {
        throw ExternalMetadataError.consentRevoked
    }
    let generation = consent.generation
    let installations = ManagedInstallationStore(directory: context.installationDirectory)
    let probe = CurrentProbe(isCurrent)
    let entryID = entry.id
    let installationID = entry.installationID
    return try await ExternalMetadataSync.publish(entry: entry, serviceURL: service, accountID: account, isCurrent: { await probe.call() },
        listAssets: { try await client.listAssets($0) },
        fetchAsset: { try await client.asset(id: $0) },
        createAsset: { try await client.createAsset($0, idempotencyKey: $1) },
        updateAsset: { try await client.updateAsset(id: $0, request: $1, idempotencyKey: $2) },
        rememberHubAssetID: { try outbox.rememberHubAssetID(entryID: entry.id, hubAssetID: $0) },
        link: { try await installations.setExternalHubAssetID(id: entry.installationID, identity: entry.identity, hubAssetID: $0) },
        emptyDescriptionIsNull: emptyDescriptionIsNull,
        mutationAuthorized: {
            outbox.allowsSubmission(entryID: entryID, installationID: installationID, serviceURL: serviceURL, accountID: account, generation: generation)
        })
}

private final class CurrentProbe: @unchecked Sendable {
    private let body: () async -> Bool
    init(_ body: @escaping () async -> Bool) { self.body = body }
    func call() async -> Bool { await body() }
}

private func metadataFailure(_ error: Error) -> CLIFailure {
    if let failure = error as? CLIFailure { return failure }
    if let error = error as? HubClientError { return mapClientError(error, deploy: false) }
    if let metadata = error as? ExternalMetadataError {
        if metadata == .consentRevoked {
            return CLIFailure(exitCode: 0, errorCode: "SKIPPED", message: "元数据授权已撤销，未发送。", details: .null)
        }
        return CLIFailure(exitCode: 8, errorCode: "FORBIDDEN", message: "当前账户与待同步记录不一致，未发送。", details: .null)
    }
    if let url = error as? URLError { return .network(url.localizedDescription) }
    let described = ExternalLifecycle.describe(error)
    return CLIFailure(exitCode: externalFailureCode(described.code), errorCode: described.code, message: described.message, details: .null)
}

private func externalRecords(_ context: PluginCLIContext, invocation: Invocation, session: URLSession) async throws -> [ManagedInstallationRecord] {
    let store = ManagedInstallationStore(directory: context.installationDirectory)
    var records = try await store.records(identity: .localOnly).filter { if case .externalPlugin = $0.origin { true } else { false } }
    if invocation.token != nil {
        let client = invocation.client(session: session)
        if let identity = try? await checkoutIdentity(invocation, api: client, home: context.home) {
            let owned = try await store.records(identity: identity).filter { record in
                guard case .externalPlugin = record.origin else { return false }
                return ExternalLifecycle.mayManage(record, serviceURL: identity.serviceURL, accountID: identity.accountID, deviceID: identity.deviceID)
            }
            let seen = Set(records.map(\.id))
            records.append(contentsOf: owned.filter { !seen.contains($0.id) })
        }
    }
    return records
}

private func requireExternalRecord(_ context: PluginCLIContext, id: String, invocation: Invocation, session: URLSession) async throws -> ManagedInstallationRecord {
    let records = try await ManagedInstallationStore(directory: context.installationDirectory).records()
    guard let record = records.first(where: { $0.id == id }) else { throw CLIFailure.usage("installation was not found") }
    guard case .externalPlugin = record.origin else { throw CLIFailure.usage("这条命令只修改外部来源。") }
    var service: String?
    var account: String?
    var device: String?
    if invocation.token != nil, let identity = try? await checkoutIdentity(invocation, api: invocation.client(session: session), home: context.home) {
        service = identity.serviceURL
        account = identity.accountID
        device = identity.deviceID
    }
    guard ExternalLifecycle.mayManage(record, serviceURL: service, accountID: account, deviceID: device) else {
        throw CLIFailure(exitCode: 5, errorCode: "EXTERNAL_WRITE_CONFLICT", message: "安装记录不属于当前服务、账户或这台 Mac。", details: .null)
    }
    return record
}

private func checkHosted(_ record: ManagedInstallationRecord, invocation: Invocation, session: URLSession) async -> InstallationUpdateItem {
    let origin = installationOriginName(record.origin)
    let client = invocation.client(session: session)
    do {
        let asset = try await client.asset(id: record.assetID)
        guard let head = asset.headRevisionId?.raw else {
            return InstallationUpdateItem(id: record.id, slug: record.slug, origin: origin, outcome: "skipped", receiptPending: record.receiptPending, message: "没有可比较的云端版本。")
        }
        if head == record.revisionID {
            return InstallationUpdateItem(id: record.id, slug: record.slug, origin: origin, outcome: "skipped", receiptPending: record.receiptPending, message: "已是当前版本。")
        }
        return InstallationUpdateItem(id: record.id, slug: record.slug, origin: origin, outcome: "available", receiptPending: record.receiptPending, message: "上游有新版本。")
    } catch {
        let failure = mapHostedInstallationError(error)
        return InstallationUpdateItem(id: record.id, slug: record.slug, origin: origin, outcome: "failed", receiptPending: false, errorCode: failure.errorCode, message: failure.message)
    }
}

private func finishUpdate(_ invocation: Invocation, items: [InstallationUpdateItem]) throws -> CLIResult {
    let report = InstallationUpdateReport(items: items, updated: items.filter { $0.outcome == "updated" }.count,
        skipped: items.filter { $0.outcome == "skipped" }.count, failed: items.filter { $0.outcome == "failed" }.count,
        receiptPending: items.filter(\.receiptPending).count)
    let text = items.map { "\($0.slug)\t\($0.outcome)\t\($0.message ?? "")" }.joined(separator: "\n")
    if let failed = items.first(where: { $0.outcome == "failed" }) {
        let failure = CLIFailure(exitCode: externalFailureCode(failed.errorCode), errorCode: failed.errorCode ?? "VALIDATION",
            message: failed.message ?? "更新未完成。", details: .null)
        return renderOutcome(json: invocation.json, requestId: invocation.requestId, code: failure.exitCode, data: try jsonValue(report), failure: failure, text: text)
    }
    return try finish(invocation, value: report, text: text.isEmpty ? "0 items" : text)
}
