import AgentHubCore
import Foundation
import Observation

public struct ExternalInstallationServices: Sendable {
    public var apply: @Sendable (LocalExternalSkillInstallRequest) async throws -> ManagedInstallationRecord
    public var records: @Sendable () async throws -> [ManagedInstallationRecord]
    public var status: @Sendable (ManagedInstallationRecord) async -> ManagedInstallationStatus
    public var uninstall: @Sendable (ManagedInstallationRecord, ManagedInstallationAuthorization) async throws -> Void
    public var setAutomaticUpdates: @Sendable (ManagedInstallationRecord, Bool) async throws -> Void
    public var migrate: @Sendable () async throws -> Void
    public var fetchPreview: @Sendable (String, ExternalSkillSummary, any SkillSourceProvider) async throws -> ExternalSkillPreview
    public init(installer: LocalExternalSkillInstaller, store: ManagedInstallationStore) {
        apply = { try await installer.apply($0) }
        records = { try await store.records() }
        status = { await installer.status(record: $0) }
        uninstall = { try await installer.uninstall(id: $0.id, identity: $0.identity, authorization: $1) }
        setAutomaticUpdates = { try await store.setAutomaticUpdates(id: $0.id, identity: $0.identity, enabled: $1) }
        migrate = { try await installer.migrateOwnedEntries() }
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
    /// Spans the whole external update check, including the record refresh and
    /// marketplace checkout gaps that do not raise `isBusy`. Manual checks wait for it.
    public private(set) var isCheckingUpdates = false
    public private(set) var failure: PresentedFailure?
    public private(set) var status = ""
    public private(set) var waitingStatus: String?
    public private(set) var successStatus: TransientOperationStatus?
    public private(set) var activity: BackgroundActivityItem?
    public private(set) var checkoutActivity: BackgroundActivityItem?
    public private(set) var automaticUpdateActivity: BackgroundActivityItem?
    public private(set) var installedRecord: ManagedInstallationRecord?
    public var onChange: (@MainActor () -> Void)?
    public var mayManage: @MainActor (ManagedInstallationRecord) -> Bool = { $0.identity == .localOnly }
    public let services: ExternalInstallationServices
    public let metadataSync: ExternalReferenceSyncModel
    public let checkouts: LocalExternalSkillCheckoutStore?
    /// Shared settings for the automatic check cadence. Nil keeps the 60-second default.
    public let checkSettings: BackgroundCheckSettings?
    /// Injectable wait so tests can drive the inter-round delay without real time.
    @ObservationIgnored public var checkSleep: @Sendable (Int) async throws -> Void = { seconds in
        try await Task.sleep(for: .seconds(seconds))
    }
    private var activitySequence = 0
    private var checkoutActivitySequence = 0
    private var successSequence = 0
    private var refreshSequence = 0
    private var automaticUpdateSequence = 0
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
                checkouts: LocalExternalSkillCheckoutStore? = nil, checkSettings: BackgroundCheckSettings? = nil) {
        self.services = services; self.metadataSync = metadataSync ?? ExternalReferenceSyncModel(); self.checkouts = checkouts
        self.checkSettings = checkSettings
    }

    public func refresh() async {
        refreshSequence += 1
        let readID = refreshSequence
        do {
            try await services.migrate()
            let values = try await services.records().filter { if case .externalPlugin = $0.origin { true } else { false } }
            var statuses: [String: ManagedInstallationStatus] = [:]
            for record in values { statuses[record.id] = await services.status(record) }
            guard refreshSequence == readID, !Task.isCancelled else { return }
            records = values
            integrity = statuses
            if !isBusy { waitingStatus = nil }
        } catch {
            guard refreshSequence == readID else { return }
            presentFailure(error, fallbackStatus: "无法读取此 Mac 的外部来源安装记录。")
        }
    }

    public func dismissSuccess(id: Int) {
        guard successStatus?.id == id else { return }
        successStatus = nil
    }
    @discardableResult
    public func install(preview: ExternalSkillPreview, pluginID: String, authorization: ManagedInstallationAuthorization,
                        identity: ManagedInstallationIdentity = .localOnly, existing: ManagedInstallationRecord? = nil,
                        hubAssetID: String? = nil, automaticUpdates: Bool = true,
                        replacePolicy: ManagedSkillReplacePolicy = .preserveUnmanaged,
                        reportsSuccess: Bool = true) async -> ManagedInstallationRecord? {
        guard !isBusy, preview.canInstall else { return nil }
        if let existing, !mayManage(existing) {
            failure = .init(code: "OWNERSHIP_MISMATCH", message: "请登录此安装所属账户后管理。", status: nil); return nil
        }
        let activityID = beginActivity(
            title: existing == nil ? "安装外部 Skill" : "更新外部 Skill",
            detail: "正在校验 \(preview.summary.title)",
            stage: .validating,
            clearsFailure: reportsSuccess
        )
        installedRecord = nil; status = "正在校验并安装…"
        defer { endActivity(activityID) }
        do {
            let record = try await services.apply(.init(identity: existing?.identity ?? identity, pluginID: pluginID,
                externalID: preview.summary.externalId, externalName: preview.summary.name, hubAssetID: hubAssetID ?? existing?.externalHubAssetID,
                upstreamVersion: preview.upstreamVersion, title: preview.summary.title, sourceDirectory: preview.directory,
                authorization: authorization, existingInstallationID: existing?.id, automaticUpdates: automaticUpdates,
                replacePolicy: replacePolicy))
            installedRecord = record
            if reportsSuccess { showSuccess("已安装到此 Mac。") } else { waitingStatus = nil; status = "已安装到此 Mac。" }
            updates[record.id] = false
            rememberCheckout(preview: preview, pluginID: pluginID)
            await refresh(); onChange?(); return record
        } catch {
            if reportsSuccess || failure == nil { presentFailure(error, fallbackStatus: "安装失败，未报告为已安装。") }
            return nil
        }
    }

    /// Installs one local copy per distinct skill directory. Agents that share a directory are written once.
    /// A failure stops the rest of the selection and keeps the copies already committed.
    @discardableResult
    public func install(preview: ExternalSkillPreview, pluginID: String, products: [LocalAgentProduct],
                        projectDirectory: URL? = nil, home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
                        identity: ManagedInstallationIdentity = .localOnly, hubAssetID: String? = nil,
                        automaticUpdates: Bool = true,
                        replacePolicy: ManagedSkillReplacePolicy = .preserveUnmanaged) async -> [ManagedInstallationRecord] {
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
        let activityID = beginActivity(
            title: "安装外部 Skill",
            detail: "正在准备 \(preview.summary.title)",
            stage: .preparing
        )
        installedRecord = nil
        defer { endActivity(activityID) }
        await refresh()
        guard failure == nil else { status = "无法读取此 Mac 的安装记录。"; return [] }
        var installed: [ManagedInstallationRecord] = []
        var completed: [LocalAgentProduct] = []
        for destination in destinations {
            guard let product = destination.installProduct else { continue }
            status = "正在安装到 \(product.displayName)…"
            updateActivity(activityID, detail: "正在将 \(preview.summary.title) 安装到 \(product.displayName)", stage: .installing)
            do {
                let authorization = try ManagedInstallationAuthorization(home: home, product: product, projectDirectory: projectDirectory)
                let record = try await services.apply(.init(identity: identity, pluginID: pluginID,
                    externalID: preview.summary.externalId, externalName: preview.summary.name, hubAssetID: hubAssetID,
                    upstreamVersion: preview.upstreamVersion, title: preview.summary.title, sourceDirectory: preview.directory,
                    authorization: authorization, existingInstallationID: existingInstallationID(identity: identity, authorization: authorization, pluginID: pluginID, preview: preview), automaticUpdates: automaticUpdates, replacePolicy: replacePolicy))
                installed.append(record)
                completed.append(product)
                installedRecord = record
                updates[record.id] = false
            } catch {
                let presented = externalFailure(error)
                let message: String
                if completed.isEmpty {
                    message = "安装失败，未报告为已安装。"
                } else {
                    message = InstallationAgentSelection.partialFailureMessage(destinations: destinations,
                        completed: completed, failed: product, underlying: presented.message)
                }
                if Self.isBusyError(error) {
                    presentFailure(error, fallbackStatus: message)
                } else if completed.isEmpty {
                    failure = presented
                    waitingStatus = nil
                    status = message
                } else {
                    failure = .init(code: presented.code, message: message, status: presented.status)
                    waitingStatus = nil
                    status = message
                }
                if !installed.isEmpty { rememberCheckout(preview: preview, pluginID: pluginID) }
                await refresh(); onChange?()
                return installed
            }
        }
        if !installed.isEmpty { rememberCheckout(preview: preview, pluginID: pluginID) }
        showSuccess(InstallationAgentSelection.successStatus(for: destinations))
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
    public func checkUpdate(record: ManagedInstallationRecord, provider: any SkillSourceProvider, manifest: PluginManifest,
                            reportsSuccess: Bool = true) async {
        guard !isBusy, !isCheckingUpdates, case .externalPlugin(_, let id, let name, _, let version, let digest) = record.origin else { return }
        await performUpdateCheck(record: record, externalID: id, name: name, version: version, digest: digest,
            provider: provider, manifest: manifest, reportsSuccess: reportsSuccess)
    }

    /// Performs one per-record update check. Raises `isBusy` itself, so it keeps
    /// its own protection inside a running automatic round without touching
    /// `isCheckingUpdates`.
    @discardableResult
    private func performUpdateCheck(record: ManagedInstallationRecord, externalID: String, name: String,
                                    version: String?, digest: String, provider: any SkillSourceProvider,
                                    manifest: PluginManifest, reportsSuccess: Bool) async -> Bool {
        let activityID = beginActivity(title: "检查外部 Skill 更新", detail: "正在检查 \(record.assetName)", stage: .checking, clearsFailure: reportsSuccess)
        defer { endActivity(activityID) }
        do {
            if manifest.capabilities.contains("checkUpdates") {
                let values = try await provider.checkUpdates([.init(externalId: externalID, externalName: name, upstreamVersion: version)])
                guard let update = values.first(where: { $0.externalId == externalID }) else { throw PluginError(code: "INVALID_RESPONSE", message: "来源没有返回此 Skill 的更新状态。") }
                updates[record.id] = update.hasUpdate
            } else {
                updateActivity(activityID, detail: "正在获取并比对 \(record.assetName)", stage: .downloading)
                let fetched = try await services.fetchPreview(manifest.id, .init(externalId: externalID, slug: record.slug, name: name, title: record.assetName), provider)
                defer { fetched.cleanup() }
                updates[record.id] = fetched.digest != digest
            }
            let message = updates[record.id] == true ? "上游有新版本。" : "已是最新版本。"
            if reportsSuccess { showSuccess(message) } else { waitingStatus = nil; status = message }
            return true
        } catch {
            if reportsSuccess || failure == nil { presentFailure(error, fallbackStatus: "未能检查这个 Skill 的更新。") }
            return false
        }
    }
    public func uninstall(_ record: ManagedInstallationRecord) async {
        guard !isBusy else { return }
        let activityID = beginActivity(title: "卸载外部 Skill", detail: "正在安全移除 \(record.assetName)", stage: .installing)
        defer { endActivity(activityID) }
        do {
            guard mayManage(record) else { throw ManagedInstallationError.ownershipMismatch }
            let authorization = try Self.authorization(record)
            try await services.uninstall(record, authorization)
            metadataSync.disableAutomaticSync(record.id)
            showSuccess("已从此 Mac 卸载。"); await refresh(); onChange?()
            removeCheckoutIfUnused(record)
        } catch { presentFailure(error, fallbackStatus: "未能卸载；现有文件与恢复资料保留。") }
    }
    public func setAutomaticUpdates(_ record: ManagedInstallationRecord, enabled: Bool) async {
        guard !isBusy, mayManage(record) else { return }
        let activityID = beginActivity(title: "保存更新设置", detail: "正在更新 \(record.assetName) 的自动更新设置", stage: .preparing)
        defer { endActivity(activityID) }
        do {
            try await services.setAutomaticUpdates(record, enabled)
            await refresh()
            showSuccess(enabled ? "已开启自动更新。" : "已固定当前版本。")
        } catch { presentFailure(error, fallbackStatus: "自动更新设置未保存。") }
    }
    public func checkAutomaticUpdates(plugins: PluginManagementModel) async {
        guard !isBusy, !isCheckingUpdates, !metadataSync.isSyncing else { return }
        await runExternalUpdateCheck(plugins: plugins, reportSuccess: false)
    }

    /// Manual external check. Same formal path as the background round; produces a
    /// short-lived honest completion summary. Background rounds never show one.
    public func checkExternalUpdatesManually(plugins: PluginManagementModel) async {
        guard !isBusy, !isCheckingUpdates, !metadataSync.isSyncing else { return }
        await runExternalUpdateCheck(plugins: plugins, reportSuccess: true)
    }

    private func runExternalUpdateCheck(plugins: PluginManagementModel, reportSuccess: Bool) async {
        isCheckingUpdates = true
        automaticUpdateSequence += 1
        let activityID = automaticUpdateSequence
        automaticUpdateActivity = .init(id: "external-automatic-updates", title: "外部来源自动更新", detail: "正在检查外部 Skill", stage: .checking)
        defer {
            if automaticUpdateSequence == activityID {
                automaticUpdateActivity = nil
                isCheckingUpdates = false
            }
        }
        var checkedCount = 0
        var updatedCount = 0
        var failedCount = 0
        var skippedCount = 0
        var missingPluginCount = 0
        await refresh()
        await syncMarketplaceCheckouts(plugins: plugins)
        var seenCentralEntities = Set<String>()
        for record in records where record.automaticUpdates && mayManage(record) {
            if let key = record.centralEntityKey, !seenCentralEntities.insert(key).inserted { continue }
            guard integrity[record.id] == .intact else {
                skippedCount += 1
                if integrity[record.id] == .modified { status = "本机有修改，未覆盖。" }
                continue
            }
            guard let id = record.externalPluginID, let plugin = plugins.searchablePlugins.first(where: { $0.id == id }) else {
                missingPluginCount += 1
                continue
            }
            do {
                let provider = try await plugins.services.provider(id)
                guard case .externalPlugin(_, let externalID, let name, _, let version, let digest) = record.origin else { continue }
                if automaticUpdateSequence == activityID {
                    automaticUpdateActivity?.detail = "正在检查 \(record.assetName)"
                    automaticUpdateActivity?.stage = .checking
                }
                let checked = await performUpdateCheck(record: record, externalID: externalID, name: name, version: version,
                    digest: digest, provider: provider, manifest: plugin.manifest, reportsSuccess: false)
                guard checked else {
                    failedCount += 1
                    continue
                }
                checkedCount += 1
                guard updates[record.id] == true, !isBusy, mayManage(record) else { continue }
                if automaticUpdateSequence == activityID {
                    automaticUpdateActivity?.detail = "正在获取 \(record.assetName) 的更新包"
                    automaticUpdateActivity?.stage = .downloading
                }
                let preview = try await services.fetchPreview(id, .init(externalId: externalID, slug: record.slug, name: name, title: record.assetName), provider)
                defer { preview.cleanup() }
                guard !Task.isCancelled, mayManage(record), records.first(where: { $0.id == record.id })?.automaticUpdates == true else { continue }
                let authorization = try Self.authorization(record)
                if let updated = await install(preview: preview, pluginID: id, authorization: authorization, existing: record, reportsSuccess: false) {
                    updatedCount += 1
                    await metadataSync.syncUpdateIfSelected(record: updated, preview: preview, manifest: plugin.manifest)
                } else {
                    failedCount += 1
                }
            } catch {
                failedCount += 1
                if failure == nil { presentFailure(error, fallbackStatus: "后台更新尚未完成；已安装版本保留。") }
            }
        }
        guard reportSuccess else { return }
        var parts: [String] = []
        if updatedCount > 0 {
            parts.append("已更新 \(updatedCount) 项")
        } else if checkedCount > 0, failedCount == 0 {
            parts.append("已是最新版本")
        }
        if skippedCount > 0 { parts.append("\(skippedCount) 项因本机状态未检查") }
        if missingPluginCount > 0 { parts.append("\(missingPluginCount) 项缺少来源插件") }
        if failedCount > 0 { parts.append("\(failedCount) 项检查或更新失败") }
        if failure != nil || waitingStatus != nil { return }
        showSuccess(parts.isEmpty ? "没有可检查的外部来源安装。" : "检查完成：" + parts.joined(separator: "，") + "。")
    }
    public func runAutomaticUpdates(plugins: PluginManagementModel) async {
        while !Task.isCancelled {
            await checkAutomaticUpdates(plugins: plugins)
            do {
                try await BackgroundCheckWaits.wait(
                    intervalSeconds: { checkSettings?.externalSourceSeconds ?? Self.defaultExternalCheckSeconds },
                    sleep: { seconds in try await checkSleep(seconds) }
                )
            } catch { return }
        }
    }

    /// Wait between automatic rounds, in seconds. The shared settings object is
    /// re-read on every step so runtime edits apply without a restart.
    public var automaticCheckIntervalSeconds: Int {
        checkSettings?.externalSourceSeconds ?? Self.defaultExternalCheckSeconds
    }

    public static let defaultExternalCheckSeconds = 60
    /// Refreshes `~/.agent-hub/external` for imported marketplace skills.
    /// Agent directories stay on their own automatic-update rule.
    private func syncMarketplaceCheckouts(plugins: PluginManagementModel) async {
        guard let checkouts else { return }
        checkoutActivitySequence += 1
        let activityID = checkoutActivitySequence
        checkoutActivity = .init(id: "external-marketplace-checkouts", title: "外部 Skill 检出", detail: "正在检查 ~/.agent-hub 检出", stage: .checking)
        defer {
            if checkoutActivitySequence == activityID { checkoutActivity = nil }
        }
        var seen = Set<String>()
        for record in records where mayManage(record) {
            guard case .externalPlugin(let pluginID, let externalID, let name, _, let version, let digest) = record.origin else { continue }
            guard seen.insert(pluginID + "\n" + externalID).inserted else { continue }
            guard let plugin = plugins.searchablePlugins.first(where: { $0.id == pluginID }) else { continue }
            let key = pluginID + "\n" + externalID
            if checkoutActivitySequence == activityID {
                checkoutActivity?.detail = "正在检查 \(record.assetName) 的本机检出"
            }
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
                if checkoutActivitySequence == activityID {
                    checkoutActivity?.detail = "正在校验并同步 \(record.assetName)"
                    checkoutActivity?.stage = .syncing
                }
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

    private func beginActivity(title: String, detail: String, stage: BackgroundActivityStage,
                               clearsFailure: Bool = true) -> Int {
        activitySequence += 1
        let id = activitySequence
        isBusy = true
        activity = .init(id: "external-installation", title: title, detail: detail, stage: stage)
        successSequence += 1
        successStatus = nil
        if clearsFailure { failure = nil; waitingStatus = nil }
        return id
    }

    private func updateActivity(_ id: Int, detail: String, stage: BackgroundActivityStage) {
        guard activitySequence == id else { return }
        activity?.detail = detail
        activity?.stage = stage
    }

    private func endActivity(_ id: Int) {
        guard activitySequence == id else { return }
        isBusy = false
        activity = nil
    }

    private func showSuccess(_ message: String) {
        successSequence += 1
        successStatus = .init(id: successSequence, message: message)
        waitingStatus = nil
        status = message
    }

    private func presentFailure(_ error: Error, fallbackStatus: String) {
        if Self.isBusyError(error) {
            let waiting = "另一个安装任务正在执行，本次未自动重试；请稍后刷新或重试。"
            if failure?.code == "INSTALLATION_BUSY" { failure = nil }
            waitingStatus = waiting
            status = waiting
        } else {
            waitingStatus = nil
            failure = externalFailure(error)
            status = fallbackStatus
        }
    }

    private static func isBusyError(_ error: Error) -> Bool {
        error as? ManagedInstallationError == .busy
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
