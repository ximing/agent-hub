import AgentHubContract
import Foundation

public enum BindingTargetRemoval: Equatable, Sendable {
    case refused
    case deleteBinding
    case patch([BindingTargetBody])
}

public enum BindingRuleFailure: Error, Equatable, Sendable {
    case tombstoned
    case unknownScope
    case missingProject
    case missingCheckout
    case revisionNotOnAsset
    case notFound
}

/// Shared binding rules. None of these mutate files or claim an uninstall.
public enum BindingRules {
    public static func canEditTargets(_ binding: Binding) -> Bool {
        guard case .known = binding.scope, case .known = binding.revisionSelector.kind else { return false }
        return binding.targets.allSatisfy { target in
            if case .known = target.product, case .known = target.surface { return true }
            return false
        }
    }

    /// Enabling an unknown binding is refused. Disabling and deletion stay available.
    public static func allowsEnabledChange(_ binding: Binding, enabled: Bool, tombstoned: Bool) -> Bool {
        if tombstoned || binding.enabled == enabled { return false }
        if enabled { return canEditTargets(binding) }
        return true
    }

    public static func targetRemoval(binding: Binding, index: Int, tombstoned: Bool) -> BindingTargetRemoval {
        guard !tombstoned, canEditTargets(binding), binding.targets.indices.contains(index) else { return .refused }
        if binding.targets.count == 1 { return .deleteBinding }
        let remaining = binding.targets.enumerated().filter { $0.offset != index }.map { _, target in
            BindingTargetBody(product: target.product.raw, surface: target.surface.raw, nativeEntry: target.nativeEntry)
        }
        return .patch(remaining)
    }

    /// Project scope uses the mapped local instance. User scope uses this device id. Unknown scope cannot invent an instance.
    public static func subscriptionInstances(
        binding: Binding,
        deviceID: String,
        checkout: LocalCheckout?,
        existingInstanceIDs: [String]?
    ) throws -> [String] {
        if let existingInstanceIDs, !existingInstanceIDs.isEmpty { return existingInstanceIDs }
        switch binding.scope {
        case .known(.project):
            guard let projectID = binding.projectId?.raw, !projectID.isEmpty else { throw BindingRuleFailure.missingProject }
            guard let checkout, checkout.projectID == projectID, !checkout.localInstanceID.isEmpty else {
                throw BindingRuleFailure.missingCheckout
            }
            return [checkout.localInstanceID]
        case .known(.user):
            guard !deviceID.isEmpty else { throw BindingRuleFailure.missingProject }
            return [deviceID]
        case .unknown:
            throw BindingRuleFailure.unknownScope
        }
    }

    public static func pinnedBelongsToAsset(revisionAssetID: String, bindingAssetID: String) -> Bool {
        revisionAssetID == bindingAssetID
    }
}

public enum BindingListFailure {
    public static func isStale(_ error: Error) -> Bool {
        guard case let HubClientError.conflict(server) = error else { return false }
        return server.details == .object(["reason": .string("BINDING_LIST_STALE")])
    }
}
