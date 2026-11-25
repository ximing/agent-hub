import AgentHubContract
import Foundation

/// Reviews distribution intent only. Nothing here reads or removes an installed package,
/// changes a binding, or grants ownership of an existing file.
public enum LegacySkillSubscriptionConflict {
    public struct Context: Equatable, Sendable, Codable {
        public let deviceID: String
        public let localInstanceID: String
        public let assetID: String
        public let currentBindingID: String?
        public let scope: String
        public let projectID: String?
        public let logicalRoot: String
        /// When supplied, other assets must be identified before ruling out a same-slot conflict.
        public let assetSlug: String?

        public init(deviceID: String, localInstanceID: String, assetID: String,
                    currentBindingID: String? = nil, scope: String, projectID: String?,
                    logicalRoot: String, assetSlug: String? = nil) {
            self.deviceID = deviceID.lowercased(); self.localInstanceID = localInstanceID.lowercased()
            self.assetID = assetID.lowercased(); self.currentBindingID = currentBindingID?.lowercased()
            self.scope = scope; self.projectID = projectID?.lowercased()
            self.logicalRoot = logicalRoot; self.assetSlug = assetSlug
        }
    }

    public struct Candidate: Equatable, Sendable {
        public let binding: Binding
        public let subscription: DeviceSubscription
        public var bindingID: String { binding.id.raw }
        public var subscriptionID: String { subscription.id.raw }
        public var products: [String] { Array(Set(binding.targets.map { $0.product.raw })).sorted() }
        public var revision: RevisionSelector { binding.revisionSelector }
        public var generation: String { subscription.generation.raw }
        public var localInstanceIDs: [String] { subscription.localInstanceIds.map(\.raw) }
    }

    public enum BlockerReason: String, Equatable, Sendable {
        case unknownConfiguration, mixedTargets, nativeSharedTarget, missingAssetMetadata, differentAssetSameSlug
    }

    public struct Blocker: Equatable, Sendable {
        public let bindingID: String
        public let subscriptionID: String
        public let reason: BlockerReason
        public var message: String {
            switch reason {
            case .unknownConfiguration: "分发设置含未知配置，需要重新检查，不能自动解除。"
            case .mixedTargets: "分发设置混合了旧入口和其他入口，不能自动解除。"
            case .nativeSharedTarget: "共享位置已有正式原生分发设置，不能作为旧设置自动解除。"
            case .missingAssetMetadata: "缺少相关资产信息，无法排除同一位置冲突。"
            case .differentAssetSameSlug: "同一位置关联另一份资产，不能按名称解除其分发设置。"
            }
        }
    }

    public struct Review: Equatable, Sendable {
        public let context: Context
        public let candidates: [Candidate]
        public let blockers: [Blocker]
        public let fingerprint: String
        public var canUnsubscribe: Bool { !candidates.isEmpty && blockers.isEmpty }
        fileprivate let mappings: [DeviceProject]
        fileprivate let currentBinding: Binding?
        fileprivate let currentSubscription: DeviceSubscription?
    }

    public struct Mutation: Equatable, Sendable {
        public let deviceID: String
        public let bindingID: String
        public let subscriptionID: String
        public let request: SubscriptionBody
    }

    public enum ReviewError: Error, Equatable, Sendable {
        case invalidContext, ambiguousState, notEligible, changedSinceReview
    }

    /// Only known legacy `skill` targets of this exact asset can be offered. The current
    /// binding is excluded, and unrelated names or matching digests never establish identity.
    public static func review(desired: DesiredState, context: Context, assets: [Asset] = []) throws -> Review {
        try validate(context, desired: desired)
        let bindings = try unique(desired.bindings, id: { $0.id.raw })
        _ = try unique(desired.subscriptions, id: { $0.id.raw })
        let metadata = try unique(assets, id: { $0.id.raw })
        let mappings = try projectMappings(desired, context: context)
        let anchor = try currentAnchor(desired, bindings: bindings, context: context)
        var candidates: [Candidate] = [], blockers: [Blocker] = []
        for subscription in desired.subscriptions where active(subscription, context: context) {
            let bindingID = subscription.bindingId.raw.lowercased()
            guard bindingID != context.currentBindingID else { continue }
            guard let binding = bindings[bindingID] else { throw ReviewError.ambiguousState }
            guard binding.enabled else { continue }
            // A known different scope/project cannot address this selected installation.
            if case .known = binding.scope {
                guard binding.scope.raw == context.scope,
                      binding.projectId?.raw.lowercased() == context.projectID else { continue }
            } else if binding.assetId.raw.lowercased() != context.assetID && context.assetSlug == nil {
                continue
            }
            let disposition = targetDisposition(binding)
            guard disposition != .independent else { continue }
            let sameAsset = binding.assetId.raw.lowercased() == context.assetID
            if !sameAsset {
                guard let slug = context.assetSlug else { continue }
                guard let asset = metadata[binding.assetId.raw.lowercased()] else {
                    blockers.append(blocker(binding, subscription, .missingAssetMetadata)); continue
                }
                guard asset.slug == slug else { continue }
                // A command/rule with a coinciding name has no shared Skill package slot.
                if case let .known(kind) = asset.kind, kind != .skill { continue }
            } else if let asset = metadata[context.assetID] {
                guard case .known(.skill) = asset.kind,
                      context.assetSlug == nil || asset.slug == context.assetSlug else {
                    blockers.append(blocker(binding, subscription, .unknownConfiguration)); continue
                }
            }
            guard case .known = binding.scope else {
                blockers.append(blocker(binding, subscription, .unknownConfiguration)); continue
            }
            if !sameAsset {
                blockers.append(blocker(binding, subscription,
                    disposition == .unknown ? .unknownConfiguration : .differentAssetSameSlug)); continue
            }
            switch disposition {
            case .legacy:
                guard case .known = binding.revisionSelector.kind,
                      binding.requiredSemantics.map({ if case .known = $0.invocation { true } else { false } }) ?? true else {
                    blockers.append(blocker(binding, subscription, .unknownConfiguration)); continue
                }
                candidates.append(Candidate(binding: binding, subscription: subscription))
            case .mixed: blockers.append(blocker(binding, subscription, .mixedTargets))
            case .nativeShared: blockers.append(blocker(binding, subscription, .nativeSharedTarget))
            case .unknown: blockers.append(blocker(binding, subscription, .unknownConfiguration))
            case .independent: break
            }
        }
        candidates.sort { $0.subscriptionID < $1.subscriptionID }
        blockers.sort { $0.subscriptionID < $1.subscriptionID }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let frozen = Fingerprint(context: context, bindings: candidates.map(\.binding),
            subscriptions: candidates.map(\.subscription), mappings: mappings,
            currentBinding: anchor.0, currentSubscription: anchor.1,
            blockers: blockers.map { [$0.bindingID, $0.subscriptionID, $0.reason.rawValue] })
        return Review(context: context, candidates: candidates, blockers: blockers,
            fingerprint: HubDigest.sha256Hex(try encoder.encode(frozen)), mappings: mappings,
            currentBinding: anchor.0, currentSubscription: anchor.1)
    }

    /// Re-read desired state immediately before PUT. Never silently rebase an active
    /// subscription or binding after confirmation. Completed removals are safe to skip.
    public static func mutations(review original: Review, desired: DesiredState, assets: [Asset] = []) throws -> [Mutation] {
        guard original.canUnsubscribe else { throw ReviewError.notEligible }
        let fresh = try review(desired: desired, context: original.context, assets: assets)
        guard fresh.blockers.isEmpty, fresh.mappings == original.mappings,
              fresh.currentBinding == original.currentBinding,
              fresh.currentSubscription == original.currentSubscription else { throw ReviewError.changedSinceReview }
        let reviewed = Dictionary(uniqueKeysWithValues: original.candidates.map { ($0.subscriptionID.lowercased(), $0) })
        let remaining = Dictionary(uniqueKeysWithValues: fresh.candidates.map { ($0.subscriptionID.lowercased(), $0) })
        for candidate in fresh.candidates {
            guard reviewed[candidate.subscriptionID.lowercased()] == candidate else { throw ReviewError.changedSinceReview }
        }
        let subscriptions = try unique(desired.subscriptions, id: { $0.id.raw })
        for candidate in original.candidates where remaining[candidate.subscriptionID.lowercased()] == nil {
            guard let value = subscriptions[candidate.subscriptionID.lowercased()] else { continue }
            guard value.deviceId.raw.lowercased() == original.context.deviceID,
                  value.bindingId.raw.lowercased() == candidate.bindingID.lowercased() else { throw ReviewError.changedSinceReview }
            // A disabled/tombstoned/removed membership already achieves this exact action.
            guard !active(value, context: original.context) else { throw ReviewError.changedSinceReview }
        }
        return fresh.candidates.map { candidate in
            let kept = candidate.localInstanceIDs.filter { $0.lowercased() != original.context.localInstanceID }
            return Mutation(deviceID: original.context.deviceID, bindingID: candidate.bindingID,
                subscriptionID: candidate.subscriptionID,
                request: SubscriptionBody(baseGeneration: candidate.generation, localInstanceIds: kept,
                    enabled: !kept.isEmpty, tombstone: false))
        }
    }

    private enum Disposition { case legacy, mixed, nativeShared, independent, unknown }
    private static func targetDisposition(_ binding: Binding) -> Disposition {
        guard binding.targets.allSatisfy({ target in
            if case .known = target.product, case .known = target.surface { return target.surface.raw == binding.scope.raw }
            return false
        }) else { return .unknown }
        let legacy = binding.targets.filter { $0.nativeEntry == "skill" }
        let native = binding.targets.filter { $0.nativeEntry == "native-skill-directory" }
        guard legacy.count + native.count == binding.targets.count else { return .unknown }
        if legacy.count == binding.targets.count { return .legacy }
        if !legacy.isEmpty { return .mixed }
        // Antigravity's project entry also reads the shared project package. Its user
        // entry and Claude's direct native entry have separate roots.
        return native.contains { $0.product.raw == "codex" || $0.product.raw == "grok" ||
            ($0.product.raw == "antigravity" && binding.scope.raw == "project") } ? .nativeShared : .independent
    }
    private static func active(_ value: DeviceSubscription, context: Context) -> Bool {
        value.deviceId.raw.lowercased() == context.deviceID && value.enabled && value.tombstonedAt == nil &&
            value.localInstanceIds.contains { $0.raw.lowercased() == context.localInstanceID }
    }
    private static func blocker(_ binding: Binding, _ subscription: DeviceSubscription, _ reason: BlockerReason) -> Blocker {
        Blocker(bindingID: binding.id.raw, subscriptionID: subscription.id.raw, reason: reason)
    }
    private static func validate(_ context: Context, desired: DesiredState) throws {
        guard [context.deviceID, context.localInstanceID, context.assetID].allSatisfy(Id.isValid),
              context.currentBindingID.map(Id.isValid) ?? true, context.projectID.map(Id.isValid) ?? true,
              desired.deviceId.raw.lowercased() == context.deviceID,
              (context.scope == "user" && context.projectID == nil && context.logicalRoot == "agentsUserSkills") ||
              (context.scope == "project" && context.projectID != nil && context.logicalRoot == "agentsProjectSkills") else {
            throw ReviewError.invalidContext
        }
        if let slug = context.assetSlug {
            guard slug.range(of: #"^[a-z0-9]+(?:-[a-z0-9]+)*$"#, options: .regularExpression) != nil else { throw ReviewError.invalidContext }
        }
    }
    private static func projectMappings(_ desired: DesiredState, context: Context) throws -> [DeviceProject] {
        guard context.scope == "project" else { return [] }
        let values = desired.deviceProjects.filter { $0.deviceId.raw.lowercased() == context.deviceID &&
            $0.localInstanceId.raw.lowercased() == context.localInstanceID }
        guard values.count == 1, values[0].projectId.raw.lowercased() == context.projectID else { throw ReviewError.invalidContext }
        return values
    }
    private static func currentAnchor(_ desired: DesiredState, bindings: [String: Binding], context: Context) throws -> (Binding?, DeviceSubscription?) {
        guard let id = context.currentBindingID else { return (nil, nil) }
        guard let binding = bindings[id], binding.assetId.raw.lowercased() == context.assetID,
              binding.enabled, binding.scope.raw == context.scope,
              binding.projectId?.raw.lowercased() == context.projectID,
              binding.targets.allSatisfy({ target in
                  target.nativeEntry == "native-skill-directory" && target.surface.raw == context.scope &&
                      (target.product.raw == "codex" || target.product.raw == "grok" ||
                       (target.product.raw == "antigravity" && context.scope == "project"))
              }), targetDisposition(binding) == .nativeShared else { throw ReviewError.invalidContext }
        let subscriptions = desired.subscriptions.filter { $0.bindingId.raw.lowercased() == id && active($0, context: context) }
        guard subscriptions.count == 1 else { throw ReviewError.invalidContext }
        return (binding, subscriptions[0])
    }
    private static func unique<T>(_ values: [T], id: (T) -> String) throws -> [String: T] {
        var result: [String: T] = [:]
        for value in values {
            let key = id(value).lowercased()
            guard result.updateValue(value, forKey: key) == nil else { throw ReviewError.ambiguousState }
        }
        return result
    }
    private struct Fingerprint: Encodable {
        let context: Context
        let bindings: [Binding]
        let subscriptions: [DeviceSubscription]
        let mappings: [DeviceProject]
        let currentBinding: Binding?
        let currentSubscription: DeviceSubscription?
        let blockers: [[String]]
    }
}
