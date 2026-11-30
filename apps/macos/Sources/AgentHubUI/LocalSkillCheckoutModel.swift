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
        do {
            var assets: [Asset] = []
            var cursor: String?
            var pages = 0
            repeat {
                let page = try await api.listAssets(AssetListQuery(kind: AssetKind.skill.rawValue, cursor: cursor, limit: 100))
                guard current(generation, epoch: epoch, accountID: accountID) else { return }
                assets.append(contentsOf: page.items.filter { $0.kind == .known(.skill) })
                cursor = page.nextCursor?.raw
                pages += 1
            } while cursor != nil && pages < 50
            guard current(generation, epoch: epoch, accountID: accountID) else { return }
            let complete = cursor == nil
            var revisions: [String: Revision] = [:]
            for asset in assets {
                guard let head = asset.headRevisionId?.raw else { continue }
                updateActivity(detail: "正在读取 \(asset.title) 的 Head 版本", stage: .downloading)
                do {
                    let revision = try await api.revision(assetId: asset.id.raw, revisionId: head)
                    guard current(generation, epoch: epoch, accountID: accountID) else { return }
                    revisions[asset.id.raw] = revision
                } catch {
                    guard current(generation, epoch: epoch, accountID: accountID) else { return }
                    guard !HubFailureMap.isCancellation(error) else { return }
                    messages[asset.id.raw] = HubFailureMap.present(error).message
                }
            }
            guard current(generation, epoch: epoch, accountID: accountID) else { return }
            syncMessage = complete ? nil : "账户 Skill 还没有列完，未删除已有检出。"
            updateActivity(detail: "正在同步 \(assets.count) 个账户 Skill", stage: .syncing)
            await performSyncListed(accountID: accountID, assets: assets, revisions: revisions, prune: complete)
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
        await refreshRecord(accountID: accountID, assetID: asset.id.raw)
        guard current(generation, epoch: epoch, accountID: accountID) else { return }
        do {
            let revision = try await api.revision(assetId: asset.id.raw, revisionId: head)
            guard current(generation, epoch: epoch, accountID: accountID) else { return }
            await performMaterialize(accountID: accountID, asset: asset, revision: revision)
        } catch {
            guard current(generation, epoch: epoch, accountID: accountID) else { return }
            guard !HubFailureMap.isCancellation(error) else { return }
            messages[asset.id.raw] = HubFailureMap.present(error).message
        }
    }

    private func performMaterialize(asset: Asset, revision: Revision) async {
        guard session.authenticated, let accountID = session.accountID else { return }
        await performMaterialize(accountID: accountID, asset: asset, revision: revision)
    }

    private func performSyncListed(accountID: String, assets: [Asset], revisions: [String: Revision], prune: Bool) async {
        guard Id.isValid(accountID) else {
            syncMessage = Self.message(.invalidLocation)
            return
        }
        let generation = generation
        let epoch = session.sessionEpoch
        let sessionAccountID = session.accountID
        var seen = Set<String>()
        for asset in assets where asset.kind == .known(.skill) {
            seen.insert(asset.id.raw)
            guard asset.headRevisionId != nil else {
                await disk.remove(accountID: accountID, assetIDs: [asset.id.raw])
                guard operationCurrent(generation, epoch: epoch, sessionAccountID: sessionAccountID) else { return }
                records.removeValue(forKey: LocalSkillCheckoutCacheKey(accountID: accountID, assetID: asset.id.raw))
                revisionByAssetID.removeValue(forKey: asset.id.raw)
                messages[asset.id.raw] = "尚无版本，没有本地 SKILL.md。"
                continue
            }
            guard let revision = revisions[asset.id.raw] else { continue }
            await performMaterialize(accountID: accountID, asset: asset, revision: revision)
            guard operationCurrent(generation, epoch: epoch, sessionAccountID: sessionAccountID) else { return }
        }
        if prune {
            await disk.prune(accountID: accountID, keeping: seen)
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

    private func performMaterialize(accountID: String, asset: Asset, revision: Revision) async {
        guard revision.assetId.raw == asset.id.raw else {
            messages[asset.id.raw] = "版本不属于这份 Skill，未写入。"
            return
        }
        await write(accountID: accountID, asset: asset, revision: revision)
    }

    private func write(accountID: String, asset: Asset, revision: Revision) async {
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
                serviceURL: session.rememberedServiceURL
            )
            guard operationCurrent(generation, epoch: epoch, sessionAccountID: sessionAccountID) else { return }
            records[key] = record
            revisionByAssetID[asset.id.raw] = revision.id.raw
            messages.removeValue(forKey: asset.id.raw)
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
        serviceURL: String?
    ) throws -> LocalSkillCheckoutRecord? {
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

    func remove(accountID: String, assetIDs: Set<String>) {
        store.remove(accountID: accountID, assetIDs: assetIDs)
    }

    func prune(accountID: String, keeping: Set<String>) {
        store.prune(accountID: accountID, keeping: keeping)
    }
}
