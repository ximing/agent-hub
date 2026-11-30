import AgentHubContract
import AgentHubCore
import Foundation

public struct InstallationLegacySubscriptionConflict: Identifiable, Equatable, Sendable {
    public let bindingID: String
    public let products: [String]
    public var id: String { bindingID }
}

struct InstallationSubscriptionConflictReview {
    let intent: InstallationIntent
    let context: InstallationContext
    let attempt: UUID
    let review: LegacySkillSubscriptionConflict.Review
}

extension InstallationModel {
    func clearLegacySubscriptionConflict() {
        legacySubscriptionConflicts = []; canResolveLegacySubscriptions = false
        legacySubscriptionReview = nil
    }

    func validateNativeInstallationBinding(_ binding: Binding?, intent: InstallationIntent) throws {
        guard let binding, binding.id.raw.lowercased() == intent.bindingID?.lowercased(),
              binding.assetId.raw.lowercased() == intent.assetID.lowercased(), binding.scope.raw == intent.scope,
              binding.projectId?.raw.lowercased() == intent.projectID?.lowercased(), binding.targets.count == 1,
              binding.targets.first?.product.raw == intent.product.rawValue,
              binding.targets.first?.surface.raw == intent.scope,
              binding.targets.first?.nativeEntry == Self.nativeSkillEntry else {
            throw HubClientError.conflict(HubServerError(status:409,code:"CONFLICT",
                message:"安装分发目标已变化，请重新检查；未修改其他目标的设置。",details:nil))
        }
    }

    func reviewLegacySubscriptionConflict(intent: InstallationIntent, context: InstallationContext, logicalRoot: String) async throws {
        try validate(context)
        let attempt = installationAttemptID
        let desired = try await context.api.desiredState(deviceId: context.identity.deviceID)
        try validate(context)
        guard installationAttemptID == attempt else { throw CancellationError() }
        try validateNativeInstallationBinding(desired.bindings.first { $0.id.raw.lowercased() == intent.bindingID?.lowercased() }, intent: intent)
        let assets = try await conflictAssets(desired: desired, intent: intent, context: context)
        try validate(context)
        guard installationAttemptID == attempt else { throw CancellationError() }
        let selection = LegacySkillSubscriptionConflict.Context(deviceID: context.identity.deviceID,
            localInstanceID: intent.localInstanceID, assetID: intent.assetID, currentBindingID: intent.bindingID,
            scope: intent.scope, projectID: intent.projectID, logicalRoot: logicalRoot, assetSlug: intent.slug)
        let review = try LegacySkillSubscriptionConflict.review(desired: desired, context: selection, assets: assets)
        legacySubscriptionConflicts = review.candidates.map {
            InstallationLegacySubscriptionConflict(bindingID: $0.bindingID, products: $0.products)
        }
        canResolveLegacySubscriptions = review.canUnsubscribe
        legacySubscriptionReview = InstallationSubscriptionConflictReview(intent: intent, context: context, attempt: attempt, review: review)
    }

    /// Fetch bounded cloud metadata for active settings at this selected context.
    /// Local paths, scan results and package bytes never enter these requests.
    func conflictAssets(desired: DesiredState, intent: InstallationIntent, context: InstallationContext) async throws -> [Asset] {
        let active = Set(desired.subscriptions.filter { $0.enabled && $0.tombstonedAt == nil &&
            $0.localInstanceIds.contains { $0.raw.lowercased() == intent.localInstanceID.lowercased() }
        }.map { $0.bindingId.raw })
        let ids = Set(desired.bindings.filter { active.contains($0.id.raw) && $0.enabled &&
            $0.scope.raw == intent.scope && $0.projectId?.raw == intent.projectID
        }.map { $0.assetId.raw })
        var assets: [Asset] = []
        for id in ids.sorted() {
            do {
                let asset = try await context.api.asset(id: id)
                try validate(context)
                if asset.id.raw == id { assets.append(asset) }
            } catch {
                try validate(context)
                // A missing/unknown asset is a blocker in the Core review, never
                // permission to silently exclude a possible conflicting setting.
            }
        }
        return assets
    }

    /// Called only after explicit confirmation. Global bindings, other devices,
    /// other memberships and every local file remain outside this mutation.
    public func resolveLegacySubscriptionsAndInstall(asset: Asset, product: LocalAgentProduct,
        projectDirectory: URL? = nil, automaticUpdates: Bool = true,
        replacePolicy: ManagedSkillReplacePolicy = .preserveUnmanaged) async {
        guard !isBusy, canResolveLegacySubscriptions, let captured = legacySubscriptionReview else { return }
        let intent = captured.intent, context = captured.context
        guard intent.assetID == asset.id.raw, intent.product == product,
              intent.projectPath == projectDirectory?.standardizedFileURL.path,
              intent.automaticUpdates == automaticUpdates else {
            clearLegacySubscriptionConflict()
            presentInstallationFailure(HubClientError.invalidRequest("安装目标已变化，请重新检查这台 Mac 的旧设置。"))
            return
        }
        do {
            try validate(context)
            guard installationAttemptID == captured.attempt else { throw CancellationError() }
            phase = .preparing; failure = nil; status = "正在更新这台 Mac 的旧分发设置"
            var acknowledged = Set<String>()
            while true {
                let desired = try await context.api.desiredState(deviceId: context.identity.deviceID)
                try validate(context)
                guard installationAttemptID == captured.attempt else { throw CancellationError() }
                let assets = try await conflictAssets(desired: desired, intent: intent, context: context)
                try validate(context)
                guard installationAttemptID == captured.attempt else { throw CancellationError() }
                let mutations = try LegacySkillSubscriptionConflict.mutations(review: captured.review, desired: desired, assets: assets)
                guard let mutation = mutations.first else { break }
                guard acknowledged.insert(mutation.subscriptionID).inserted else {
                    throw HubClientError.decoding("服务器尚未确认旧设置的变更，请稍后重新检查。")
                }
                let response = try await context.api.putSubscription(deviceId: mutation.deviceID, bindingId: mutation.bindingID,
                    request: mutation.request, idempotencyKey: "legacy-resolution:" + captured.review.fingerprint + ":" + mutation.subscriptionID)
                try validate(context)
                guard installationAttemptID == captured.attempt else { throw CancellationError() }
                guard response.deviceId.raw.lowercased() == mutation.deviceID.lowercased(), response.bindingId.raw.lowercased() == mutation.bindingID.lowercased(),
                      response.localInstanceIds.map({ $0.raw.lowercased() }).sorted() == mutation.request.localInstanceIds.map({ $0.lowercased() }).sorted(),
                      response.enabled == mutation.request.enabled, response.tombstonedAt == nil else {
                    throw HubClientError.decoding("旧分发设置的保存结果不一致，请重新检查。")
                }
                // Re-read before each next mutation. A lost response or restart
                // is reconciled from server state; completed removals are skipped.
            }
            clearLegacySubscriptionConflict(); phase = .idle
            await install(asset: asset, product: product, projectDirectory: projectDirectory, automaticUpdates: automaticUpdates, replacePolicy: replacePolicy)
            await resumePendingAgentInstalls(asset: asset)
        } catch {
            guard session.sessionEpoch == context.epoch, operationGeneration == context.generation,
                  installationAttemptID == captured.attempt else { return }
            if error is LegacySkillSubscriptionConflict.ReviewError {
                clearLegacySubscriptionConflict()
                phase = .conflict
                failure = PresentedFailure(code:"CONFLICT",message:"旧分发设置已变化，未继续修改。请重新点击安装检查后再确认。",status:409)
                status = failure!.message
            } else { presentInstallationFailure(error) }
        }
    }
}
