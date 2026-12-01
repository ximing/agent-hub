import AgentHubContract
import AgentHubCore
import Foundation
import Observation

/// Materializes account Skill heads into `~/.agent-hub` and refreshes them after the server head changes.
@MainActor
@Observable
public final class LocalSkillCheckoutModel {
    public private(set) var revisionByAssetID: [String: String] = [:]
    public private(set) var messages: [String: String] = [:]
    public private(set) var syncMessage: String?
    public private(set) var isSyncing = false
    public private(set) var activity: BackgroundActivityItem?
    public var queuedOperationCount: Int { queuedOperationIDs.count }

    private let session: SessionModel
    private let store: LocalSkillCheckoutStore
    private let disk: LocalSkillCheckoutDisk
    private var records: [LocalSkillCheckoutCacheKey: LocalSkillCheckoutRecord] = [:]
    private var generation = 0
    private var admission = OperationAdmission()
    private var tail: Task<Void, Never>?
    private var operationSequence = 0
    private var activeOperationID: Int?
    private var queuedOperationIDs: Set<Int> = []

    public init(session: SessionModel, home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)) {
        self.session = session
        let store = LocalSkillCheckoutStore(home: home)
        self.store = store
        self.disk = LocalSkillCheckoutDisk(store: store)
    }

    public func markdownURL(accountID: String, slug: String) -> URL? {
        store.markdownURL(accountID: accountID, slug: slug)
    }

    public func displayedMarkdownURL(accountID: String, assetID: String, slug: String) -> URL? {
        ownedMarkdownURL(accountID: accountID, assetID: assetID, slug: slug)
            ?? markdownURL(accountID: accountID, slug: slug)
    }

    public func ownedMarkdownURL(accountID: String, assetID: String, slug: String) -> URL? {
        let key = LocalSkillCheckoutCacheKey(accountID: accountID, assetID: assetID)
        guard let record = records[key], record.slug == slug else { return nil }
        return record.markdownURL
    }

    public func checkoutRevision(accountID: String, assetID: String) -> String? {
        records[LocalSkillCheckoutCacheKey(accountID: accountID, assetID: assetID)]?.revisionID
    }

    public func cancel() {
        generation += 1
        admission.close()
        admission = OperationAdmission()
        isSyncing = false
        activity = nil
        activeOperationID = nil
        queuedOperationIDs = []
    }

    public func syncAll() async {
        await enqueue(title: "Skill 检出", detail: "正在读取账户 Skill", stage: .checking) { await self.performSyncAll() }
    }

    public func materializeHead(of asset: Asset) async {
        await enqueue(title: "Skill 检出", detail: "正在准备 \(asset.title)", stage: .preparing) { await self.performMaterializeHead(asset) }
    }

    public func materialize(asset: Asset, revision: Revision) async {
        await enqueue(title: "Skill 检出", detail: "正在校验并写入 \(asset.title)", stage: .validating) { await self.performMaterialize(asset: asset, revision: revision) }
    }

    /// Applies an already fetched account list. `prune` removes checkouts whose assets are absent from a complete list.
    public func syncListed(accountID: String, assets: [Asset], revisions: [String: Revision], prune: Bool) async {
        await enqueue(title: "Skill 检出", detail: "正在同步 \(assets.count) 个账户 Skill", stage: .syncing) { await self.performSyncListed(accountID: accountID, assets: assets, revisions: revisions, prune: prune) }
    }

    private func enqueue(title: String, detail: String, stage: BackgroundActivityStage,
                         operation: @escaping @MainActor () async -> Void) async {
        let generation = generation
        let epoch = session.sessionEpoch
        let accountID = session.accountID
        guard !Task.isCancelled else { return }
        operationSequence += 1
        let operationID = operationSequence
        queuedOperationIDs.insert(operationID)
        let previous = tail
        let next = Task { @MainActor in
            defer {
                queuedOperationIDs.remove(operationID)
                if activeOperationID == operationID {
                    activeOperationID = nil
                    activity = nil
                }
            }
            await previous?.value
            guard !Task.isCancelled, self.generation == generation,
                  self.session.sessionEpoch == epoch, self.session.accountID == accountID else { return }
            activeOperationID = operationID
            activity = .init(id: "skill-checkouts", title: title, detail: detail, stage: stage)
            await operation()
        }
        tail = next
        await withTaskCancellationHandler {
            await next.value
        } onCancel: {
            next.cancel()
        }
    }

    private func updateActivity(detail: String, stage: BackgroundActivityStage) {
        guard activity != nil else { return }
        activity?.detail = detail
        activity?.stage = stage
    }

    private func performSyncAll() async {
        let generation = generation
        guard session.authenticated, let api = session.api, let accountID = session.accountID else { return }
        let epoch = session.sessionEpoch
        isSyncing = true
        defer { if self.generation == generation { isSyncing = false } }
        let continueFlag = IsolatedFlag { [weak self] in
            guard let self else { return false }
            return self.current(generation, epoch: epoch, accountID: accountID)
        }
        let admission = self.admission
        let access = session.installationAccess
        do {
            let report = try await CheckoutSyncService.syncAll(
                hub: HubContentHub(api), store: store, accountID: accountID, serviceURL: session.rememberedServiceURL,
                shouldContinue: { await continueFlag.get() },
                writeGate: { admission.allows(access) })
            guard current(generation, epoch: epoch, accountID: accountID) else { return }
            syncMessage = report.complete ? nil : "账户 Skill 还没有列完，未删除已有检出。"
            var seen = Set<String>()
            for item in report.items where item.assetID != "*" {
                seen.insert(item.assetID)
                switch item.status {
                case "written":
                    await refreshRecord(accountID: accountID, assetID: item.assetID)
                    messages.removeValue(forKey: item.assetID)
                case "removed":
                    records.removeValue(forKey: LocalSkillCheckoutCacheKey(accountID: accountID, assetID: item.assetID))
                    revisionByAssetID.removeValue(forKey: item.assetID)
                    messages[item.assetID] = Self.checkoutStatusMessage(item.message) ?? "尚无版本，没有本地 SKILL.md。"
                case "failed", "stopped":
                    if let message = Self.checkoutStatusMessage(item.message) { messages[item.assetID] = message }
                    await refreshRecord(accountID: accountID, assetID: item.assetID)
                default:
                    break
                }
            }
            if report.pruned {
                for key in records.keys where key.accountID == accountID && !seen.contains(key.assetID) {
                    records.removeValue(forKey: key)
                    revisionByAssetID.removeValue(forKey: key.assetID)
                    messages.removeValue(forKey: key.assetID)
                }
            }
        } catch is CancellationError {
            return
        } catch {
            guard current(generation, epoch: epoch, accountID: accountID) else { return }
            guard !HubFailureMap.isCancellation(error) else { return }
            syncMessage = HubFailureMap.present(error).message
        }
    }

    private func performMaterializeHead(_ asset: Asset) async {
        let generation = generation
        guard session.authenticated, let api = session.api, let accountID = session.accountID,
              let head = asset.headRevisionId?.raw else { return }
        let epoch = session.sessionEpoch
        let admission = self.admission
        let access = session.installationAccess
        await refreshRecord(accountID: accountID, assetID: asset.id.raw)
        guard current(generation, epoch: epoch, accountID: accountID) else { return }
        do {
            let revision = try await api.revision(assetId: asset.id.raw, revisionId: head)
            guard current(generation, epoch: epoch, accountID: accountID) else { return }
            await performMaterialize(accountID: accountID, asset: asset, revision: revision, admission: admission, access: access)
        } catch {
            guard current(generation, epoch: epoch, accountID: accountID) else { return }
            guard !HubFailureMap.isCancellation(error) else { return }
            messages[asset.id.raw] = HubFailureMap.present(error).message
        }
    }

    private func performMaterialize(asset: Asset, revision: Revision) async {
        guard session.authenticated, let accountID = session.accountID else { return }
        let admission = self.admission
        let access = session.installationAccess
        await performMaterialize(accountID: accountID, asset: asset, revision: revision,
                                 admission: admission, access: access)
    }

    private func performSyncListed(accountID: String, assets: [Asset], revisions: [String: Revision], prune: Bool) async {
        guard Id.isValid(accountID) else {
            syncMessage = Self.message(.invalidLocation)
            return
        }
        let generation = generation
        let epoch = session.sessionEpoch
        let sessionAccountID = session.accountID
        let admission = self.admission
        let access = session.installationAccess
        var seen = Set<String>()
        for asset in assets where asset.kind == .known(.skill) {
            seen.insert(asset.id.raw)
            guard asset.headRevisionId != nil else {
                guard await disk.remove(accountID: accountID, assetIDs: [asset.id.raw], admission: admission, access: access) else { return }
                guard operationCurrent(generation, epoch: epoch, sessionAccountID: sessionAccountID) else { return }
                records.removeValue(forKey: LocalSkillCheckoutCacheKey(accountID: accountID, assetID: asset.id.raw))
                revisionByAssetID.removeValue(forKey: asset.id.raw)
                messages[asset.id.raw] = "尚无版本，没有本地 SKILL.md。"
                continue
            }
            guard let revision = revisions[asset.id.raw] else { continue }
            await performMaterialize(accountID: accountID, asset: asset, revision: revision, admission: admission, access: access)
            guard operationCurrent(generation, epoch: epoch, sessionAccountID: sessionAccountID) else { return }
        }
        if prune {
            guard await disk.prune(accountID: accountID, keeping: seen, admission: admission, access: access) else { return }
            guard operationCurrent(generation, epoch: epoch, sessionAccountID: sessionAccountID) else { return }
            for key in records.keys.filter({ $0.accountID == accountID && !seen.contains($0.assetID) }) {
                records.removeValue(forKey: key)
            }
            for assetID in revisionByAssetID.keys.filter({ !seen.contains($0) }) {
                revisionByAssetID.removeValue(forKey: assetID)
                messages.removeValue(forKey: assetID)
            }
        }
    }

    private func performMaterialize(accountID: String, asset: Asset, revision: Revision,
                                    admission: OperationAdmission, access: LocalInstallationAccess) async {
        guard revision.assetId.raw == asset.id.raw else {
            messages[asset.id.raw] = "版本不属于这份 Skill，未写入。"
            return
        }
        await write(accountID: accountID, asset: asset, revision: revision, admission: admission, access: access)
    }

    private func write(accountID: String, asset: Asset, revision: Revision,
                       admission: OperationAdmission, access: LocalInstallationAccess) async {
        guard case let .skill(content) = revision.content else {
            messages[asset.id.raw] = "这个版本不是 Skill，未写入。"
            return
        }
        let generation = generation
        let epoch = session.sessionEpoch
        let sessionAccountID = session.accountID
        let key = LocalSkillCheckoutCacheKey(accountID: accountID, assetID: asset.id.raw)
        let files = content.files.map {
            LocalSkillCheckoutFile(relativePath: $0.relativePath, text: $0.text, executable: $0.executable)
        }
        updateActivity(detail: "正在校验并写入 \(asset.title)", stage: .validating)
        do {
            let record = try await disk.apply(
                accountID: accountID,
                assetID: asset.id.raw,
                slug: asset.slug,
                revisionID: revision.id.raw,
                files: files,
                serviceURL: session.rememberedServiceURL,
                admission: admission,
                access: access
            )
            guard operationCurrent(generation, epoch: epoch, sessionAccountID: sessionAccountID) else { return }
            records[key] = record
            revisionByAssetID[asset.id.raw] = revision.id.raw
            messages.removeValue(forKey: asset.id.raw)
        } catch is CancellationError {
            return
        } catch let error as LocalSkillCheckoutError {
            let previous = await disk.record(accountID: accountID, assetID: asset.id.raw)
            guard operationCurrent(generation, epoch: epoch, sessionAccountID: sessionAccountID) else { return }
            messages[asset.id.raw] = Self.message(error)
            records[key] = previous
            revisionByAssetID[asset.id.raw] = previous?.revisionID
        } catch {
            guard operationCurrent(generation, epoch: epoch, sessionAccountID: sessionAccountID) else { return }
            messages[asset.id.raw] = "写入本地检出失败。"
        }
    }

    private func refreshRecord(accountID: String, assetID: String) async {
        let generation = generation
        let epoch = session.sessionEpoch
        let sessionAccountID = session.accountID
        let record = await disk.record(accountID: accountID, assetID: assetID)
        guard operationCurrent(generation, epoch: epoch, sessionAccountID: sessionAccountID) else { return }
        records[LocalSkillCheckoutCacheKey(accountID: accountID, assetID: assetID)] = record
        revisionByAssetID[assetID] = record?.revisionID
    }

    private func operationCurrent(_ generation: Int, epoch: UInt64, sessionAccountID: String?) -> Bool {
        !Task.isCancelled && self.generation == generation && session.sessionEpoch == epoch && session.accountID == sessionAccountID
    }

    private func current(_ generation: Int, epoch: UInt64, accountID: String) -> Bool {
        !Task.isCancelled && self.generation == generation && session.sessionEpoch == epoch && session.accountID == accountID && session.authenticated
    }

    private static func checkoutStatusMessage(_ message: String?) -> String? {
        switch message {
        case "the account or skill identifier cannot be a local path":
            "账户或 Skill 标识不能作为本地路径。"
        case "this revision has no SKILL.md and was not written":
            "这个版本没有 SKILL.md，未写入。"
        case "a file has no inline text, so the previous checkout was kept":
            "有文件没有内联内容，未覆盖上次检出。"
        case "the local directory exists and is not owned by this checkout":
            "本地目录已存在且不属于这次检出，未覆盖。"
        case "the central skill or installed copy was modified and was not overwritten":
            "中央技能已被修改，或已安装的副本与这次检出不同，未覆盖。"
        case "the checkout could not be written", "the head revision could not be read":
            "写入本地检出失败。"
        case "the skill has no revision":
            "尚无版本，没有本地 SKILL.md。"
        case "canceled before this checkout was written", "the skill list is incomplete, so existing checkouts were not removed":
            nil
        default:
            nil
        }
    }

    private static func message(_ error: LocalSkillCheckoutError) -> String {
        switch error {
        case .invalidLocation:
            "账户或 Skill 标识不能作为本地路径。"
        case .missingSkillMarkdown:
            "这个版本没有 SKILL.md，未写入。"
        case .missingInlineText:
            "有文件没有内联内容，未覆盖上次检出。"
        case .occupiedDirectory:
            "本地目录已存在且不属于这次检出，未覆盖。"
        case .externalModification:
            "中央技能已被修改，或已安装的副本与这次检出不同，未覆盖。"
        case .io:
            "写入本地检出失败。"
        }
    }
}

private struct LocalSkillCheckoutCacheKey: Hashable {
    var accountID: String
    var assetID: String
}

/// Keeps all checkout disk access off MainActor and serializes index updates.
private actor LocalSkillCheckoutDisk {
    private let store: LocalSkillCheckoutStore

    init(store: LocalSkillCheckoutStore) {
        self.store = store
    }

    func record(accountID: String, assetID: String) -> LocalSkillCheckoutRecord? {
        store.record(accountID: accountID, assetID: assetID)
    }

    func apply(
        accountID: String,
        assetID: String,
        slug: String,
        revisionID: String,
        files: [LocalSkillCheckoutFile],
        serviceURL: String?,
        admission: OperationAdmission,
        access: LocalInstallationAccess
    ) throws -> LocalSkillCheckoutRecord? {
        guard admission.allows(access) else { throw CancellationError() }
        _ = try store.apply(
            accountID: accountID,
            assetID: assetID,
            slug: slug,
            revisionID: revisionID,
            files: files,
            serviceURL: serviceURL
        )
        return store.record(accountID: accountID, assetID: assetID)
    }

    func remove(accountID: String, assetIDs: Set<String>, admission: OperationAdmission, access: LocalInstallationAccess) -> Bool {
        guard admission.allows(access) else { return false }
        store.remove(accountID: accountID, assetIDs: assetIDs)
        return true
    }

    func prune(accountID: String, keeping: Set<String>, admission: OperationAdmission, access: LocalInstallationAccess) -> Bool {
        guard admission.allows(access) else { return false }
        store.prune(accountID: accountID, keeping: keeping)
        return true
    }
}

/// Closed by cancel or an account change. The write boundary reads it without another await.
final class OperationAdmission: @unchecked Sendable {
    private let lock = NSLock()
    private var open = true

    func close() { lock.withLock { open = false } }

    func allows(_ access: LocalInstallationAccess) -> Bool {
        if Task.isCancelled || !access.isActive { return false }
        return lock.withLock { open }
    }
}
