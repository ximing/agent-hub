import AgentHubContract
import AgentHubCore
import Foundation

struct InstallationSubscriptionConflictReview {
    let intent: InstallationIntent
    let context: InstallationContext
    let attempt: UUID
    let review: LegacySkillSubscriptionConflict.Review
}

extension InstallationModel {
    func clearLegacySubscriptionConflict() {
        legacySubscriptionConflicts = []
        canResolveLegacySubscriptions = false
        legacySubscriptionReview = nil
    }

    func validateNativeInstallationBinding(_ binding: Binding?, intent: InstallationIntent) throws {
        try HostedInstallationEngine.validateNativeInstallationBinding(binding, intent: intent)
    }

    func reviewLegacySubscriptionConflict(intent: InstallationIntent, context: InstallationContext, logicalRoot: String) async throws {
        try validate(context)
        let attempt = installationAttemptID
        let outcome = try await HostedRepairWorkflow.reviewLegacy(intent: intent, logicalRoot: logicalRoot,
            client: InstallationHubClient(context.api), validate: { try self.validate(context) }, check: {
                try self.validate(context)
                guard self.installationAttemptID == attempt else { throw CancellationError() }
            })
        legacySubscriptionConflicts = outcome.conflicts
        canResolveLegacySubscriptions = outcome.canUnsubscribe
        legacySubscriptionReview = InstallationSubscriptionConflictReview(intent: intent, context: context, attempt: attempt, review: outcome.review)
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
            phase = .preparing
            failure = nil
            status = "正在更新这台 Mac 的旧分发设置"
            try await HostedRepairWorkflow.applyResolution(deviceID: context.identity.deviceID, localInstanceID: intent.localInstanceID,
                scope: intent.scope, projectID: intent.projectID, review: captured.review, client: InstallationHubClient(context.api),
                validate: { try self.validate(context) }, check: {
                    try self.validate(context)
                    guard self.installationAttemptID == captured.attempt else { throw CancellationError() }
                })
            clearLegacySubscriptionConflict()
            phase = .idle
            await install(asset: asset, product: product, projectDirectory: projectDirectory, automaticUpdates: automaticUpdates, replacePolicy: replacePolicy)
            await resumePendingAgentInstalls(asset: asset)
        } catch {
            guard session.sessionEpoch == context.epoch, operationGeneration == context.generation,
                  installationAttemptID == captured.attempt else { return }
            if error is LegacySkillSubscriptionConflict.ReviewError {
                clearLegacySubscriptionConflict()
                phase = .conflict
                failure = PresentedFailure(code: "CONFLICT", message: "旧分发设置已变化，未继续修改。请重新点击安装检查后再确认。", status: 409)
                status = failure!.message
            } else { presentInstallationFailure(error) }
        }
    }
}
