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

    private let session: SessionModel
    private let store: LocalSkillCheckoutStore
    private var generation = 0
    private var tail: Task<Void, Never>?

    public init(session: SessionModel, home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)) {
        self.session = session
        self.store = LocalSkillCheckoutStore(home: home)
    }

    public func markdownURL(accountID: String, slug: String) -> URL? {
        store.markdownURL(accountID: accountID, slug: slug)
    }

    public func ownedMarkdownURL(accountID: String, assetID: String, slug: String) -> URL? {
        guard let record = store.record(accountID: accountID, assetID: assetID), record.slug == slug else { return nil }
        return record.markdownURL
    }

    public func checkoutRevision(accountID: String, assetID: String) -> String? {
        store.record(accountID: accountID, assetID: assetID)?.revisionID
    }

    public func cancel() {
        generation += 1
    }

    public func syncAll() async {
        await enqueue { await self.performSyncAll() }
    }

    public func materializeHead(of asset: Asset) async {
        await enqueue { await self.performMaterializeHead(asset) }
    }

    public func materialize(asset: Asset, revision: Revision) async {
        await enqueue { self.performMaterialize(asset: asset, revision: revision) }
    }

    /// Applies an already fetched account list. `prune` removes checkouts whose assets are absent from a complete list.
    public func syncListed(accountID: String, assets: [Asset], revisions: [String: Revision], prune: Bool) async {
        await enqueue { self.performSyncListed(accountID: accountID, assets: assets, revisions: revisions, prune: prune) }
    }

    private func enqueue(_ operation: @escaping @MainActor () async -> Void) async {
        let previous = tail
        let next = Task { @MainActor in
            await previous?.value
            await operation()
        }
        tail = next
        await next.value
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
                if let record = store.record(accountID: accountID, assetID: asset.id.raw),
                   record.revisionID == head, record.slug == asset.slug {
                    continue
                }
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
            performSyncListed(accountID: accountID, assets: assets, revisions: revisions, prune: complete)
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
        if let record = store.record(accountID: accountID, assetID: asset.id.raw),
           record.revisionID == head, record.slug == asset.slug {
            revisionByAssetID[asset.id.raw] = head
            messages.removeValue(forKey: asset.id.raw)
            return
        }
        do {
            let revision = try await api.revision(assetId: asset.id.raw, revisionId: head)
            guard current(generation, epoch: epoch, accountID: accountID) else { return }
            performMaterialize(accountID: accountID, asset: asset, revision: revision)
        } catch {
            guard current(generation, epoch: epoch, accountID: accountID) else { return }
            guard !HubFailureMap.isCancellation(error) else { return }
            messages[asset.id.raw] = HubFailureMap.present(error).message
        }
    }

    private func performMaterialize(asset: Asset, revision: Revision) {
        guard session.authenticated, let accountID = session.accountID else { return }
        performMaterialize(accountID: accountID, asset: asset, revision: revision)
    }

    private func performSyncListed(accountID: String, assets: [Asset], revisions: [String: Revision], prune: Bool) {
        guard Id.isValid(accountID) else {
            syncMessage = Self.message(.invalidLocation)
            return
        }
        var seen = Set<String>()
        for asset in assets where asset.kind == .known(.skill) {
            seen.insert(asset.id.raw)
            guard let head = asset.headRevisionId?.raw else {
                store.remove(accountID: accountID, assetIDs: [asset.id.raw])
                revisionByAssetID.removeValue(forKey: asset.id.raw)
                messages[asset.id.raw] = "尚无版本，没有本地 SKILL.md。"
                continue
            }
            if let record = store.record(accountID: accountID, assetID: asset.id.raw),
               record.revisionID == head, record.slug == asset.slug {
                revisionByAssetID[asset.id.raw] = head
                messages.removeValue(forKey: asset.id.raw)
                continue
            }
            guard let revision = revisions[asset.id.raw] else { continue }
            performMaterialize(accountID: accountID, asset: asset, revision: revision)
        }
        if prune {
            store.prune(accountID: accountID, keeping: seen)
            for assetID in revisionByAssetID.keys.filter({ !seen.contains($0) }) {
                revisionByAssetID.removeValue(forKey: assetID)
                messages.removeValue(forKey: assetID)
            }
        }
    }

    private func performMaterialize(accountID: String, asset: Asset, revision: Revision) {
        guard revision.assetId.raw == asset.id.raw else {
            messages[asset.id.raw] = "版本不属于这份 Skill，未写入。"
            return
        }
        write(accountID: accountID, asset: asset, revision: revision)
    }

    private func write(accountID: String, asset: Asset, revision: Revision) {
        guard case let .skill(content) = revision.content else {
            messages[asset.id.raw] = "这个版本不是 Skill，未写入。"
            return
        }
        let files = content.files.map {
            LocalSkillCheckoutFile(relativePath: $0.relativePath, text: $0.text, executable: $0.executable)
        }
        do {
            _ = try store.apply(
                accountID: accountID,
                assetID: asset.id.raw,
                slug: asset.slug,
                revisionID: revision.id.raw,
                files: files
            )
            revisionByAssetID[asset.id.raw] = revision.id.raw
            messages.removeValue(forKey: asset.id.raw)
        } catch let error as LocalSkillCheckoutError {
            messages[asset.id.raw] = Self.message(error)
            if let record = store.record(accountID: accountID, assetID: asset.id.raw) {
                revisionByAssetID[asset.id.raw] = record.revisionID
            }
        } catch {
            messages[asset.id.raw] = "写入本地检出失败。"
        }
    }

    private func current(_ generation: Int, epoch: UInt64, accountID: String) -> Bool {
        self.generation == generation && session.sessionEpoch == epoch && session.accountID == accountID && session.authenticated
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
        case .io:
            "写入本地检出失败。"
        }
    }
}
