import AgentHubContract
import AgentHubCore
import Foundation
import Observation

/// An account-scoped cloud overlay; never feeds the local inventory or writes user assets.
@MainActor @Observable
public final class BindingManagementModel {
    public private(set) var items: [BindingManagementItem] = []
    public private(set) var total = 0
    public private(set) var nextCursor: String?
    public private(set) var isLoading = false
    public private(set) var isMutating = false
    public private(set) var failure: PresentedFailure?
    public private(set) var status = ""
    public private(set) var serverNeedsUpgrade = false
    public var search = ""
    public var scope: String? = nil
    public var product: String? = nil
    public var includeDeleted = false
    private let session: SessionModel
    private let checkouts: LocalCheckoutStore
    private let reads = ReadTaskSlot()
    private var revision = 0
    private var query = BindingListQuery()
    private var snapshotCursor: String?

    public init(session: SessionModel, checkouts: LocalCheckoutStore? = nil) {
        self.session = session; self.checkouts = checkouts ?? .applicationSupport()
    }

    public func cancelReads() {
        revision += 1; reads.cancel(); isLoading = false
    }

    public func invalidateAccountScope() {
        cancelReads(); items = []; total = 0; nextCursor = nil; snapshotCursor = nil
        failure = nil; status = ""; serverNeedsUpgrade = false
    }

    public func refresh(assetID: String? = nil) async {
        cancelReads()
        query = BindingListQuery(scope: scope, assetId: assetID, product: product,
                                 q: search.isEmpty ? nil : search, includeDeleted: includeDeleted,
                                 deviceId: session.thisDeviceID)
        items = []; total = 0; nextCursor = nil; snapshotCursor = nil
        await readPage(append: false, mayRestart: true)
    }

    public func loadMore() async {
        guard !isLoading, nextCursor != nil else { return }
        await readPage(append: true, mayRestart: true)
    }

    private func readPage(append: Bool, mayRestart: Bool) async {
        guard let api = session.api else { return }
        let epoch = session.sessionEpoch, requestRevision = revision
        let pageQuery = append ? query.page(cursor: nextCursor, snapshotCursor: snapshotCursor) : query
        let read = reads.start { try await api.listBindings(pageQuery) }
        isLoading = true; failure = nil; serverNeedsUpgrade = false
        defer { reads.finish(read.id); if revision == requestRevision, reads.isCurrent(read.id) { isLoading = false } }
        do {
            let page = try await read.value()
            guard session.sessionEpoch == epoch, revision == requestRevision, reads.isCurrent(read.id) else { return }
            items = append ? items + page.items : page.items
            total = page.total; nextCursor = page.nextCursor?.raw; snapshotCursor = page.snapshotCursor.raw
        } catch {
            guard session.sessionEpoch == epoch, revision == requestRevision, reads.isCurrent(read.id) else { return }
            if BindingListFailure.isStale(error), mayRestart {
                items = []; total = 0; nextCursor = nil; snapshotCursor = nil
                await readPage(append: false, mayRestart: false)
                return
            }
            if HubFailureMap.isCancellation(error) { return }
            if case let HubClientError.http(server) = error, (server.status == 404 && server.message.lowercased().contains("route")) || server.status == 405 || server.status == 501 {
                serverNeedsUpgrade = true
                failure = PresentedFailure(code: "SERVER_UPGRADE_REQUIRED", message: "服务端尚未提供云端绑定列表，需要升级服务端。本机清单仍可使用。", status: server.status)
            } else { failure = HubFailureMap.present(error) }
        }
    }

    public func setEnabled(_ item: BindingManagementItem, enabled: Bool) async {
        guard BindingRules.allowsEnabledChange(item.binding, enabled: enabled, tombstoned: item.tombstonedAt != nil) else { return }
        await mutate(item) { api in
            _ = try await api.patchBinding(id: item.binding.id.raw,
                request: PatchBindingRequest(baseGeneration: item.binding.generation.raw, enabled: enabled), idempotencyKey: nil)
        }
    }

    public func setRevision(_ item: BindingManagementItem, pinnedRevisionID: String?) async {
        guard BindingRules.canEditTargets(item.binding), item.tombstonedAt == nil else { return }
        if item.binding.revisionSelector.kind.raw == (pinnedRevisionID == nil ? "followLatest" : "pinned"),
           item.binding.revisionSelector.revisionId?.raw == pinnedRevisionID { return }
        await mutate(item) { api in
            if let pinnedRevisionID {
                let revision = try await api.revision(assetId: item.binding.assetId.raw, revisionId: pinnedRevisionID)
                guard BindingRules.pinnedBelongsToAsset(revisionAssetID: revision.assetId.raw, bindingAssetID: item.binding.assetId.raw) else {
                    throw HubClientError.invalidRequest("版本不属于该资产。")
                }
            }
            _ = try await api.patchBinding(id: item.binding.id.raw,
                request: PatchBindingRequest(baseGeneration: item.binding.generation.raw,
                    revisionSelector: RevisionSelectorBody(kind: pinnedRevisionID == nil ? "followLatest" : "pinned", revisionId: pinnedRevisionID)), idempotencyKey: nil)
        }
    }

    public static func canEditTargets(_ item: BindingManagementItem) -> Bool {
        BindingRules.canEditTargets(item.binding)
    }

    public func removeTarget(_ item: BindingManagementItem, index: Int) async {
        switch BindingRules.targetRemoval(binding: item.binding, index: index, tombstoned: item.tombstonedAt != nil) {
        case .refused:
            return
        case .deleteBinding:
            await remove(item)
        case .patch(let remaining):
            await mutate(item) { api in
                _ = try await api.patchBinding(id: item.binding.id.raw,
                    request: PatchBindingRequest(baseGeneration: item.binding.generation.raw, targets: remaining), idempotencyKey: nil)
            }
        }
    }

    public func remove(_ item: BindingManagementItem) async {
        guard item.tombstonedAt == nil else { return }
        await mutate(item, reconcileDelete: true) { api in
            // Re-read immediately before deletion; the displayed generation remains the condition.
            let current = try await api.binding(id: item.binding.id.raw)
            guard current.generation == item.binding.generation else { throw HubClientError.invalidRequest("绑定已变化，请刷新后重新确认全部目标。") }
            _ = try await api.deleteBinding(id: item.binding.id.raw, baseGeneration: item.binding.generation.raw)
        }
    }

    public func setSubscription(_ item: BindingManagementItem, enabled: Bool) async {
        guard let deviceID = session.thisDeviceID, item.tombstonedAt == nil,
              item.subscription?.tombstonedAt == nil else { return }
        if item.subscription?.enabled == enabled { return }
        if item.subscription == nil, case .unknown = item.binding.scope { return }
        await mutate(item, reconcileSubscription: enabled) { api in
            let instances: [String]
            if let existing = item.subscription {
                instances = existing.localInstanceIds.map(\.raw)
            } else {
                let checkout: LocalCheckout?
                if case .known(.project) = item.binding.scope, let projectID = item.binding.projectId?.raw {
                    checkout = try self.checkouts.checkout(projectID: projectID)
                } else {
                    checkout = nil
                }
                do {
                    instances = try BindingRules.subscriptionInstances(
                        binding: item.binding, deviceID: deviceID, checkout: checkout, existingInstanceIDs: nil
                    )
                } catch BindingRuleFailure.missingProject, BindingRuleFailure.missingCheckout {
                    throw HubClientError.invalidRequest("先为这个项目选择本机目录。")
                } catch {
                    throw HubClientError.invalidRequest("未知范围不能新建订阅。")
                }
            }
            _ = try await api.putSubscription(deviceId: deviceID, bindingId: item.binding.id.raw,
                request: SubscriptionBody(baseGeneration: item.subscription?.generation.raw ?? "0",
                    localInstanceIds: instances, enabled: enabled, tombstone: false), idempotencyKey: nil)
        }
    }

    private func mutate(_ item: BindingManagementItem, reconcileDelete: Bool = false,
                        reconcileSubscription: Bool? = nil,
                        operation: @MainActor (any HubAPI) async throws -> Void) async {
        guard !isMutating, let api = session.api else { return }
        let epoch = session.sessionEpoch
        isMutating = true; failure = nil; status = ""
        defer { isMutating = false }
        do {
            try await operation(api)
            guard session.sessionEpoch == epoch else { return }
            status = "云端关系已更新，本机文件未改变。"
            await refresh(assetID: query.assetId)
        } catch {
            guard session.sessionEpoch == epoch else { return }
            let presented = HubFailureMap.present(error)
            // A timed-out PUT/DELETE may have committed. Resolve through GET; never replay a mutation automatically.
            if presented.code == "TRANSPORT" || presented.code == "CANCELLED" || presented.code == "DECODING" {
                do {
                    let page = try await api.listBindings(BindingListQuery(assetId: item.binding.assetId.raw,
                        includeDeleted: true, deviceId: session.thisDeviceID))
                    guard session.sessionEpoch == epoch else { return }
                    if let actual = page.items.first(where: { $0.binding.id == item.binding.id }),
                       (reconcileDelete && actual.tombstonedAt != nil) ||
                       (reconcileSubscription != nil && actual.subscription?.enabled == reconcileSubscription && actual.subscription?.tombstonedAt == nil) {
                        status = "已读取并确认云端结果，本机文件未改变。"
                        await refresh(assetID: query.assetId); return
                    }
                } catch { /* Preserve the mutation failure; the user can explicitly refresh. */ }
            }
            failure = presented
        }
    }
}
