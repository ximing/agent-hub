import AgentHubContract
import AgentHubCore
import Foundation

extension InstallationModel {
    /// Read the same frozen selection intent as installation, without registering a
    /// device, saving a new intent, or creating any distribution relationship.
    func reviewInvocationBeforeInstallation(asset: Asset, product: LocalAgentProduct,
        projectDirectory: URL?, automaticUpdates: Bool, api: any HubAPI, service: String,
        accountID: String, epoch: UInt64, generation: Int, attempt: UUID) async throws -> Bool {
        func check() throws {
            try validateRepair(api: api, epoch: epoch, generation: generation, accountID: accountID)
            guard installationAttemptID == attempt else { throw CancellationError() }
        }
        let repository = session.installationRepository ?? LocalInstallationRepository(store: LocalInstallationStore(directory: stateDirectory))
        let inspection = try await HostedRepairWorkflow.reviewBeforeInstallation(asset: asset, product: product,
            projectPath: projectDirectory?.standardizedFileURL.path, automaticUpdates: automaticUpdates,
            client: InstallationHubClient(api), service: service, accountID: accountID, resolveDeviceID: {
                var deviceID = self.session.thisDeviceID ?? self.resolvedDeviceID
                if deviceID == nil {
                    deviceID = try await repository.deviceID(serviceURL: LocalInstallationStore.normalizeServiceURL(service),
                        accountID: accountID, access: self.session.installationAccess)
                    try check()
                }
                return deviceID
            }, workflowStore: workflowStore, onSelected: { self.attemptedInstallationRevisionID = $0 }, check: { try check() })
        guard let review = inspection?.review else { return false }
        invocationRepairReview = review
        canRepairInvocation = true
        phase = .idle
        failure = nil
        status = "历史版本的调用方式标记与 SKILL.md 不一致。确认后保存修正版本并安装；源文件和旧版本保留。"
        return true
    }

    /// An offer only; user confirmation is required before publishing any revision.
    func reviewInvocationFailure(_ error: Error, assetID: String, api: any HubAPI, epoch: UInt64, generation: Int, attempt: UUID) async {
        guard Self.hasInvocationDiagnostic(error), let head = attemptedInstallationRevisionID,
              let account = session.accountID, let service = session.rememberedServiceURL else { return }
        do {
            let revision = try await api.revision(assetId: assetID, revisionId: head)
            try validateRepair(api: api, epoch: epoch, generation: generation, accountID: account)
            guard installationAttemptID == attempt, !isBusy else { return }
            guard try await Task.detached(operation: {
                try HostedRepairWorkflow.offer(revision: revision, expectedRevisionID: head, assetID: assetID,
                    service: LocalInstallationStore.normalizeServiceURL(service), accountID: account)
            }).value != nil else { return }
            try validateRepair(api: api, epoch: epoch, generation: generation, accountID: account)
            guard installationAttemptID == attempt, !isBusy else { return }
            invocationRepairReview = InvocationRepairReview(service: LocalInstallationStore.normalizeServiceURL(service), accountID: account, assetID: assetID, baseHeadID: head)
            canRepairInvocation = true
        } catch { /* The original installation failure remains the visible result. */ }
    }

    static func hasInvocationDiagnostic(_ error: Error) -> Bool { HostedRepairWorkflow.hasInvocationDiagnostic(error) }

    static func semanticDiagnostics(_ error: Error) -> [SemanticGapDiagnostic] { HostedRepairWorkflow.semanticDiagnostics(error) }

    static func semanticGapMessage(_ error: Error) -> String { HostedRepairWorkflow.semanticGapMessage(error) }

    nonisolated static func repairArchive(_ content: SkillContent) throws -> Data { try HostedRepairWorkflow.repairArchive(content) }

    func validateRepair(api: any HubAPI, epoch: UInt64, generation: Int, accountID: String) throws {
        try Task.checkCancellation()
        guard session.sessionEpoch == epoch, operationGeneration == generation,
              session.api === api, session.accountID == accountID else { throw CancellationError() }
    }

    /// Explicitly saves a corrected immutable revision through source upload/worker CAS,
    /// then installs it. An uncertain finalize is always resumed with the same upload/key.
    public func repairInvocationAndInstall(asset: Asset, product: LocalAgentProduct,
        projectDirectory: URL? = nil, automaticUpdates: Bool = true,
        replacePolicy: ManagedSkillReplacePolicy = .preserveUnmanaged) async {
        guard !isBusy, canRepairInvocation, let review = invocationRepairReview,
              review.assetID == asset.id.raw, let api = session.api,
              session.accountID == review.accountID,
              session.rememberedServiceURL.map(LocalInstallationStore.normalizeServiceURL) == review.service else { return }
        let epoch = session.sessionEpoch, generation = operationGeneration
        phase = .preparing
        failure = nil
        status = "正在保存调用方式修正，源文件保持原样"
        func check() throws { try validateRepair(api: api, epoch: epoch, generation: generation, accountID: review.accountID) }
        do {
            let updated = try await HostedRepairWorkflow.publish(review: review, product: product,
                projectPath: projectDirectory?.standardizedFileURL.path, client: InstallationHubClient(api),
                store: invocationRepairStore, workflowStore: workflowStore, deviceID: session.thisDeviceID ?? resolvedDeviceID,
                makeUUID: session.runtime.makeUUID, sleep: session.runtime.sleep, check: { try check() })
            canRepairInvocation = false
            invocationRepairReview = nil
            phase = .idle
            await install(asset: updated, product: product, projectDirectory: projectDirectory, automaticUpdates: automaticUpdates, replacePolicy: replacePolicy)
            await resumePendingAgentInstalls(asset: updated)
        } catch {
            guard session.sessionEpoch == epoch, operationGeneration == generation else { return }
            presentInstallationFailure(error)
        }
    }
}
