import AgentHubContract
import AgentHubCore
import ArgumentParser
import Foundation

struct BindingPageReport: Encodable {
    var items: [BindingItemReport]
    var nextCursor: String?
    var snapshotCursor: String
    var total: Int
    var restarted: Bool
}

struct BindingItemReport: Encodable {
    var id: String
    var assetId: String
    var scope: String
    var projectId: String?
    var enabled: Bool
    var generation: String
    var tombstoned: Bool
    var selector: String
    var revisionId: String?
    var targetCount: Int
    var subscribed: Bool
    var installed: Bool
}

struct SubscriptionReport: Encodable {
    var bindingId: String
    var subscribed: Bool
    var enabled: Bool
    var installed: Bool
    var filesChanged: Bool
    var localInstanceIds: [String]
}

struct SubscribePartial: Encodable {
    var bindingCreated: Bool
    var bindingId: String
    var subscribed: Bool
    var installed: Bool
    var filesChanged: Bool
    var retry: String
}

struct BindingsListCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "读取一页绑定。游标过期时整页重读一次，不混合两页。")
    @OptionGroup var globals: GlobalOptions
    @Option(name: .customLong("asset-id")) var assetId: String?
    @Option(name: .customLong("device-id")) var deviceId: String?
    @Option(name: .customLong("project-id")) var projectId: String?
    @Option var scope: String?
    @Option var product: String?
    @Option var q: String?
    @Option var cursor: String?
    @Option(name: .customLong("snapshot-cursor")) var snapshotCursor: String?
    @Option var limit: String?
    @Flag(name: .customLong("include-deleted"), help: "包含 tombstone。") var includeDeleted = false
    var values: [String: String] {
        var result = ["asset-id": assetId, "device-id": deviceId, "project-id": projectId, "scope": scope,
                      "product": product, "q": q, "cursor": cursor, "snapshot-cursor": snapshotCursor, "limit": limit]
            .compactMapValues { $0 }
        if includeDeleted { result["include-deleted"] = "true" }
        return result
    }

    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        var query = try bindingListQuery(invocation)
        let client = try await cliHubClient(invocation, session: session)
        let page: BindingManagementPage
        var restarted = false
        do {
            page = try await client.listBindings(query)
        } catch let error as HubClientError {
            guard BindingListFailure.isStale(error), query.cursor != nil else { throw mapClientError(error, deploy: false) }
            query = query.page(cursor: nil, snapshotCursor: nil)
            restarted = true
            do { page = try await client.listBindings(query) } catch let error as HubClientError { throw mapClientError(error, deploy: false) }
        }
        return try finishBindingPage(invocation, page, restarted: restarted)
    }
}

struct BindingsGetCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "get", abstract: "读取一个绑定。订阅状态在 list。这不是卸载。")
    @OptionGroup var globals: GlobalOptions
    @Option var id: String?
    var values: [String: String] { ["id": id].compactMapValues { $0 } }

    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let id = try requireIdentifier(try flag(invocation, "id"), name: "id")
        let client = try await cliHubClient(invocation, session: session)
        let binding: Binding
        do { binding = try await client.binding(id: id) } catch let error as HubClientError { throw mapClientError(error, deploy: false) }
        let text = """
        id: \(binding.id.raw)
        generation: \(binding.generation.raw)
        scope: \(binding.scope.raw)
        订阅状态在 bindings list。读取绑定不会卸载文件。
        """
        return try finish(invocation, value: binding, text: text)
    }
}

struct BindingsUpdateCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "update", abstract: "更新启用状态或版本选择。未知绑定只能关闭。不会改文件。")
    @OptionGroup var globals: GlobalOptions
    @Option var id: String?
    @Option var generation: String?
    @Option var enabled: String?
    @Option var selector: String?
    @Option(name: .customLong("revision-id")) var revisionId: String?
    var values: [String: String] {
        ["id": id, "generation": generation, "enabled": enabled, "selector": selector, "revision-id": revisionId].compactMapValues { $0 }
    }

    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let id = try requireIdentifier(try flag(invocation, "id"), name: "id")
        let generation = try requireDecimal(try flag(invocation, "generation"), name: "generation")
        let enabled = try parseOptionalBool(optionalFlag(invocation, "enabled"), name: "enabled")
        let selector = optionalFlag(invocation, "selector")
        let revisionID = try optionalFlag(invocation, "revision-id").map { try requireIdentifier($0, name: "revision-id") }
        if enabled == nil && selector == nil && revisionID == nil { throw CLIFailure.usage("bindings update needs --enabled or --selector") }
        if let selector { guard selector == "pinned" || selector == "followLatest" else { throw CLIFailure.usage("selector must be pinned or followLatest") } }
        if selector == "pinned" && revisionID == nil { throw CLIFailure.usage("pinned selector requires --revision-id") }
        if selector == "followLatest" && revisionID != nil { throw CLIFailure.usage("followLatest selector does not take --revision-id") }
        if selector == nil && revisionID != nil { throw CLIFailure.usage("--revision-id requires --selector pinned") }
        let client = try await cliHubClient(invocation, session: session)
        let item = try await findBindingItem(client, id: id, deviceID: nil)
        if item.tombstonedAt != nil { throw CLIFailure.usage("绑定已删除，不能修改。文件没有卸载。") }
        if item.binding.generation.raw != generation { throw generationConflict("绑定已变化，没有修改。") }
        if selector != nil && !BindingRules.canEditTargets(item.binding) {
            throw CLIFailure.usage("未知绑定不能修改目标或版本。可以关闭或删除。")
        }
        if let enabled, !BindingRules.allowsEnabledChange(item.binding, enabled: enabled, tombstoned: false) {
            throw CLIFailure.usage(enabled ? "未知绑定不能重新启用。" : "启用状态没有变化。")
        }
        if selector == "pinned", let revisionID {
            let revision: Revision
            do { revision = try await client.revision(assetId: item.binding.assetId.raw, revisionId: revisionID) }
            catch let error as HubClientError { throw mapClientError(error, deploy: false) }
            guard BindingRules.pinnedBelongsToAsset(revisionAssetID: revision.assetId.raw, bindingAssetID: item.binding.assetId.raw) else {
                throw CLIFailure.usage("版本不属于该资产。")
            }
        }
        let request = PatchBindingRequest(
            baseGeneration: generation,
            revisionSelector: selector.map { RevisionSelectorBody(kind: $0, revisionId: selector == "pinned" ? revisionID : nil) },
            enabled: enabled
        )
        let binding: Binding
        do { binding = try await client.patchBinding(id: id, request: request, idempotencyKey: invocation.idempotencyKey) }
        catch let error as HubClientError { throw mapClientError(error, deploy: false) }
        return try finish(invocation, value: binding, text: "\(binding.id.raw)\tgeneration \(binding.generation.raw)\n本机文件没有改变。")
    }
}

struct BindingsRemoveTargetCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "remove-target", abstract: "移除一个目标。最后一个目标会删除绑定。不会卸载文件。")
    @OptionGroup var globals: GlobalOptions
    @Option var id: String?
    @Option var index: String?
    var values: [String: String] { ["id": id, "index": index].compactMapValues { $0 } }

    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let id = try requireIdentifier(try flag(invocation, "id"), name: "id")
        guard let index = Int(try flag(invocation, "index")), index >= 0 else { throw CLIFailure.usage("--index must be a non-negative integer") }
        let client = try await cliHubClient(invocation, session: session)
        let item = try await findBindingItem(client, id: id, deviceID: nil)
        switch BindingRules.targetRemoval(binding: item.binding, index: index, tombstoned: item.tombstonedAt != nil) {
        case .refused:
            throw CLIFailure.usage(item.tombstonedAt != nil ? "绑定已删除，不能修改目标。文件没有卸载。" : "未知绑定或序号不能移除目标。可以关闭或删除整个绑定。")
        case .deleteBinding:
            return try await deleteBindingNow(invocation, client: client, item: item, text: "已删除最后一个目标，绑定已删除。本机文件没有卸载。")
        case .patch(let remaining):
            let binding: Binding
            do {
                binding = try await client.patchBinding(
                    id: id,
                    request: PatchBindingRequest(baseGeneration: item.binding.generation.raw, targets: remaining),
                    idempotencyKey: invocation.idempotencyKey
                )
            } catch let error as HubClientError { throw mapClientError(error, deploy: false) }
            return try finish(invocation, value: binding, text: "\(binding.id.raw)\ttargets \(binding.targets.count)\n其他目标仍在。本机文件没有卸载。")
        }
    }
}

struct BindingsSubscribeCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "subscribe", abstract: "订阅已有绑定。不会创建绑定，也不会安装文件。")
    @OptionGroup var globals: GlobalOptions
    @Option var id: String?
    var values: [String: String] { ["id": id].compactMapValues { $0 } }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await changeSubscription(invocation, session: session, enabled: true)
    }
}

struct BindingsUnsubscribeCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "unsubscribe", abstract: "关闭已有订阅。不会卸载文件。")
    @OptionGroup var globals: GlobalOptions
    @Option var id: String?
    var values: [String: String] { ["id": id].compactMapValues { $0 } }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await changeSubscription(invocation, session: session, enabled: false)
    }
}

func subscribeCreatedBinding(_ invocation: Invocation, client: HubAPIClient, binding: Binding) async throws -> CLIResult {
    do {
        return try await putSubscription(invocation, client: client, binding: binding, existing: nil, enabled: true)
    } catch let failure as CLIFailure {
        throw subscribePartial(failure, binding: binding)
    } catch {
        throw subscribePartial(mapTransportFailure(error) ?? .usage("订阅没有写入。"), binding: binding)
    }
}

func removeBindingIfGenerationMatches(_ invocation: Invocation, client: HubAPIClient, id: String, generation: String) async throws -> CLIResult {
    let generation = try requireDecimal(generation, name: "generation")
    let item = try await findBindingItem(client, id: id, deviceID: nil)
    if item.tombstonedAt != nil { throw CLIFailure.usage("绑定已删除，文件没有卸载。") }
    guard item.binding.generation.raw == generation else { throw generationConflict("绑定已变化，没有删除。") }
    return try await deleteBindingNow(invocation, client: client, item: item, text: "\(item.binding.id.raw)\t已按 generation \(generation) 删除。本机文件没有卸载。")
}

private func changeSubscription(_ invocation: Invocation, session: URLSession, enabled: Bool) async throws -> CLIResult {
    let id = try requireIdentifier(try flag(invocation, "id"), name: "id")
    let client = try await cliHubClient(invocation, session: session)
    let deviceID = try await requireLedgerDevice(invocation, client: client)
    let item = try await findBindingItem(client, id: id, deviceID: deviceID)
    if item.tombstonedAt != nil || item.subscription?.tombstonedAt != nil {
        throw CLIFailure.usage("绑定或订阅已删除，不会新建。文件没有改变。")
    }
    return try await putSubscription(invocation, client: client, binding: item.binding, existing: item.subscription, enabled: enabled, deviceID: deviceID)
}

private func putSubscription(
    _ invocation: Invocation, client: HubAPIClient, binding: Binding, existing: DeviceSubscription?, enabled: Bool, deviceID: String? = nil
) async throws -> CLIResult {
    let resolvedDeviceID: String
    if let deviceID {
        resolvedDeviceID = deviceID
    } else {
        resolvedDeviceID = try await requireLedgerDevice(invocation, client: client)
    }
    if let existing, existing.tombstonedAt != nil {
        throw CLIFailure.usage("订阅已删除，不会新建。文件没有改变。")
    }
    let instances: [String]
    let generation: String
    if let existing {
        instances = existing.localInstanceIds.map(\.raw)
        generation = existing.generation.raw
    } else {
        let store = try projectMappingStore(invocation)
        let checkout: LocalCheckout?
        do {
            if case .known(.project) = binding.scope, let projectID = binding.projectId?.raw {
                checkout = try store.checkout(projectID: projectID)
            } else {
                checkout = nil
            }
        } catch { throw checkoutReadFailure(error) }
        do {
            instances = try BindingRules.subscriptionInstances(binding: binding, deviceID: resolvedDeviceID, checkout: checkout, existingInstanceIDs: nil)
        } catch BindingRuleFailure.missingProject, BindingRuleFailure.missingCheckout {
            throw CLIFailure.usage("先为这个项目选择本机目录。")
        } catch BindingRuleFailure.unknownScope {
            throw CLIFailure.usage("未知范围不能新建订阅。")
        } catch { throw CLIFailure.usage("无法订阅这个绑定。") }
        generation = "0"
    }
    let subscription: DeviceSubscription
    do {
        subscription = try await client.putSubscription(
            deviceId: resolvedDeviceID, bindingId: binding.id.raw,
            request: SubscriptionBody(baseGeneration: generation, localInstanceIds: instances, enabled: enabled, tombstone: false),
            idempotencyKey: invocation.idempotencyKey
        )
    } catch let error as HubClientError { throw mapClientError(error, deploy: false) }
    let report = SubscriptionReport(
        bindingId: binding.id.raw, subscribed: subscription.enabled && subscription.tombstonedAt == nil, enabled: subscription.enabled,
        installed: false, filesChanged: false, localInstanceIds: subscription.localInstanceIds.map(\.raw)
    )
    let text = enabled
        ? "订阅已写入。本机文件没有安装，也没有卸载。"
        : "订阅已关闭。本机文件没有卸载。"
    return try finish(invocation, value: report, text: text)
}

private func deleteBindingNow(_ invocation: Invocation, client: HubAPIClient, item: BindingManagementItem, text: String) async throws -> CLIResult {
    let binding: Binding
    do {
        binding = try await client.deleteBinding(id: item.binding.id.raw, baseGeneration: item.binding.generation.raw, idempotencyKey: invocation.idempotencyKey)
    } catch let error as HubClientError { throw mapClientError(error, deploy: false) }
    return try finish(invocation, value: binding, text: text)
}

private func findBindingItem(_ client: HubAPIClient, id: String, deviceID: String?) async throws -> BindingManagementItem {
    let binding: Binding
    do { binding = try await client.binding(id: id) } catch let error as HubClientError { throw mapClientError(error, deploy: false) }
    var cursor: String?
    var snapshot: String?
    var seen: Set<String> = []
    for _ in 0..<40 {
        let query = BindingListQuery(assetId: binding.assetId.raw, includeDeleted: true, deviceId: deviceID, cursor: cursor, snapshotCursor: snapshot)
        let page: BindingManagementPage
        do { page = try await client.listBindings(query) } catch let error as HubClientError { throw mapClientError(error, deploy: false) }
        if let item = page.items.first(where: { $0.binding.id.raw == id }) {
            guard item.binding.generation.raw == binding.generation.raw else { throw generationConflict("绑定已变化，请重新读取。") }
            return item
        }
        guard let next = page.nextCursor?.raw, !next.isEmpty, seen.insert(next).inserted else { break }
        cursor = next
        snapshot = page.snapshotCursor.raw
    }
    throw CLIFailure.usage("binding was not found")
}

private func finishBindingPage(_ invocation: Invocation, _ page: BindingManagementPage, restarted: Bool) throws -> CLIResult {
    let items = page.items.map { item in
        BindingItemReport(
            id: item.binding.id.raw, assetId: item.binding.assetId.raw, scope: item.binding.scope.raw,
            projectId: item.binding.projectId?.raw, enabled: item.binding.enabled, generation: item.binding.generation.raw,
            tombstoned: item.tombstonedAt != nil, selector: item.binding.revisionSelector.kind.raw,
            revisionId: item.binding.revisionSelector.revisionId?.raw, targetCount: item.binding.targets.count,
            subscribed: item.subscription?.enabled == true && item.subscription?.tombstonedAt == nil, installed: false
        )
    }
    let report = BindingPageReport(items: items, nextCursor: page.nextCursor?.raw, snapshotCursor: page.snapshotCursor.raw, total: page.total, restarted: restarted)
    var lines = items.map { "\($0.id)\t\($0.scope)\tgeneration \($0.generation)\ttombstoned=\($0.tombstoned)\tsubscribed=\($0.subscribed)" }
    if let next = page.nextCursor?.raw { lines.append("nextCursor: \(next)") }
    lines.append("snapshotCursor: \(page.snapshotCursor.raw)")
    if restarted { lines.append("restarted: true") }
    return try finish(invocation, value: report, text: lines.joined(separator: "\n"))
}

private func bindingListQuery(_ invocation: Invocation) throws -> BindingListQuery {
    let assetID = try optionalFlag(invocation, "asset-id").map { try requireIdentifier($0, name: "asset-id") }
    let deviceID = try optionalFlag(invocation, "device-id").map { try requireIdentifier($0, name: "device-id") }
    let projectID = try optionalFlag(invocation, "project-id").map { try requireIdentifier($0, name: "project-id") }
    let scope = try optionalFlag(invocation, "scope").map { try requireScope($0, name: "scope") }
    let product = try optionalFlag(invocation, "product").map { try requireProduct($0) }
    let cursor = try optionalFlag(invocation, "cursor").map { try requireDecimal($0, name: "cursor") }
    let snapshot = try optionalFlag(invocation, "snapshot-cursor").map { try requireDecimal($0, name: "snapshot-cursor") }
    if (cursor == nil) != (snapshot == nil) && cursor != nil {
        throw CLIFailure.usage("--cursor requires --snapshot-cursor")
    }
    if cursor == nil, snapshot != nil { throw CLIFailure.usage("--snapshot-cursor requires --cursor") }
    let limit = try optionalFlag(invocation, "limit").map { raw -> Int in
        guard let value = Int(raw), (1...100).contains(value) else { throw CLIFailure.usage("--limit must be from 1 to 100") }
        return value
    }
    return BindingListQuery(
        scope: scope, assetId: assetID, projectId: projectID, product: product, q: optionalFlag(invocation, "q"),
        includeDeleted: invocation.flags["include-deleted"] == "true", deviceId: deviceID, cursor: cursor, limit: limit, snapshotCursor: snapshot
    )
}

private func generationConflict(_ message: String) -> CLIFailure {
    CLIFailure(exitCode: 4, errorCode: "CONFLICT", message: message, details: .null)
}

private func subscribePartial(_ failure: CLIFailure, binding: Binding) -> CLIFailure {
    let retry = "bindings subscribe --id \(binding.id.raw)"
    let details = (try? jsonValue(SubscribePartial(
        bindingCreated: true, bindingId: binding.id.raw, subscribed: false, installed: false, filesChanged: false, retry: retry
    ))) ?? .null
    return CLIFailure(exitCode: failure.exitCode, errorCode: failure.errorCode, message: "\(failure.message) 绑定已创建，订阅未写入。", details: details)
}
