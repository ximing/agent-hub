import AgentHubContract
import AgentHubCore
import Foundation

struct InstallationContext {
    let api: any HubAPI
    let identity: ManagedInstallationIdentity
    let epoch: UInt64
    let generation: Int
}

extension InstallationModel {
    func validate(_ context: InstallationContext) throws {
        try Task.checkCancellation()
        guard session.sessionEpoch == context.epoch, operationGeneration == context.generation,
              session.accountID == context.identity.accountID, session.api === context.api,
              session.rememberedServiceURL.map(LocalInstallationStore.normalizeServiceURL) == context.identity.serviceURL else {
            throw CancellationError()
        }
    }

    func installationContext(api: any HubAPI, service: String, accountID: String,
                             epoch: UInt64, generation: Int) async throws -> InstallationContext {
        let normalized = LocalInstallationStore.normalizeServiceURL(service)
        let repository = session.installationRepository ?? LocalInstallationRepository(store: LocalInstallationStore(directory: stateDirectory))
        var deviceID = session.thisDeviceID
        if deviceID == nil {
            deviceID = try await repository.deviceID(serviceURL: normalized, accountID: accountID, access: session.installationAccess)
            try Task.checkCancellation()
            guard session.sessionEpoch == epoch, operationGeneration == generation, session.api === api else { throw CancellationError() }
        }
        if deviceID == nil {
            let device = try await api.createDevice(CreateDeviceRequest(name: "Mac"), idempotencyKey: session.runtime.idempotencyKey())
            try Task.checkCancellation()
            guard session.sessionEpoch == epoch, operationGeneration == generation, session.api === api, session.accountID == accountID else { throw CancellationError() }
            try await repository.record(serviceURL: normalized, accountID: accountID, deviceID: device.id.raw, access: session.installationAccess)
            try Task.checkCancellation()
            guard session.sessionEpoch == epoch, operationGeneration == generation, session.api === api else { throw CancellationError() }
            deviceID = device.id.raw
        }
        try Task.checkCancellation()
        guard session.sessionEpoch == epoch, operationGeneration == generation, session.api === api, session.accountID == accountID else { throw CancellationError() }
        resolvedDeviceID = deviceID
        return InstallationContext(api: api,
            identity: ManagedInstallationIdentity(serviceURL: normalized, accountID: accountID, deviceID: deviceID!),
            epoch: epoch, generation: generation)
    }

    func hostedServices() -> HostedInstallationServices {
        let now = session.runtime.now
        let makeUUID = session.runtime.makeUUID
        let sleep = session.runtime.sleep
        return HostedInstallationServices(stateDirectory: stateDirectory, installer: installer, managedStore: managedStore,
            workflowStore: workflowStore, transport: artifactTransport, access: { self.installationWriteAccess }, now: now,
            makeUUID: makeUUID, sleep: sleep, idempotencyKey: { makeUUID().uuidString })
    }

    func hostedHooks(context: InstallationContext) -> HostedInstallationHooks {
        HostedInstallationHooks(
            check: { try self.validate(context) },
            progress: { phase, message in
                if let parsed = InstallationPhase(rawValue: phase) { self.phase = parsed }
                if let message { self.status = message }
            },
            refresh: { await self.refreshRecords() },
            isPresent: { self.localStates[$0] == .present },
            changed: {
                if self.pendingAgentInstall != nil { self.batchInstallationChanged = true }
                else { self.onInstallationChanged?() }
            },
            noteStatus: { id, message in self.recordStatuses[id] = message },
            reviewLegacy: { intent, logicalRoot in
                try await self.reviewLegacySubscriptionConflict(intent: intent, context: context, logicalRoot: logicalRoot)
            },
            receiptCleared: { id, planID in
                if let index = self.records.firstIndex(where: { $0.id == id && $0.identity == context.identity && $0.planID == planID }) {
                    self.records[index].receiptPending = false
                }
            })
    }

    func intentFor(asset: Asset, product: LocalAgentProduct, projectDirectory: URL?,
                   automaticUpdates: Bool, context: InstallationContext) async throws -> InstallationIntent {
        try await HostedInstallationEngine.intentFor(asset: asset, product: product, projectDirectory: projectDirectory,
            automaticUpdates: automaticUpdates, identity: context.identity, homeDirectory: homeDirectory, services: hostedServices(),
            check: { try self.validate(context) })
    }

    func prepareRelations(intent: inout InstallationIntent, context: InstallationContext) async throws {
        try await HostedInstallationEngine.prepareRelations(intent: &intent, client: InstallationHubClient(context.api),
            services: hostedServices(), check: { try self.validate(context) })
    }

    func perform(intent: inout InstallationIntent, asset: Asset, context: InstallationContext,
                 replacePolicy: ManagedSkillReplacePolicy = .preserveUnmanaged,
                 relationPolicy: RelationMaintenance = .establish) async throws {
        _ = try await HostedInstallationEngine.perform(intent: &intent, asset: asset, client: InstallationHubClient(context.api),
            identity: context.identity, homeDirectory: homeDirectory, replacePolicy: replacePolicy, services: hostedServices(),
            hooks: hostedHooks(context: context), relationPolicy: relationPolicy)
    }

    func requireServerCapability(api: any HubAPI, product: LocalAgentProduct, scope: String, logicalRoot: String) async throws {
        try await HostedInstallationEngine.requireServerCapability(client: InstallationHubClient(api), product: product, scope: scope, logicalRoot: logicalRoot)
    }

    func pendingReceipt(record: ManagedInstallationRecord) -> InstallationPendingReceipt {
        HostedInstallationEngine.pendingReceipt(record: record, services: hostedServices())
    }

    func deliverReceipt(intent: inout InstallationIntent, context: InstallationContext) async throws {
        try await HostedInstallationEngine.deliverReceipt(intent: &intent, identity: context.identity, client: InstallationHubClient(context.api),
            services: hostedServices(), hooks: hostedHooks(context: context))
    }
}
