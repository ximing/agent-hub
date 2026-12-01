import AgentHubContract
import Foundation

@MainActor
public struct HostedInstallationServices {
    public var stateDirectory: URL
    public var installer: ManagedAssetInstaller
    public var managedStore: ManagedInstallationStore
    public var workflowStore: InstallationWorkflowStore
    public var transport: any BoundedHTTPTransport
    public var access: () -> LocalInstallationAccess
    public var now: @Sendable () -> Date
    public var makeUUID: @Sendable () -> UUID
    public var sleep: @Sendable (Duration) async throws -> Void
    public var idempotencyKey: @Sendable () -> String

    public init(stateDirectory: URL, installer: ManagedAssetInstaller, managedStore: ManagedInstallationStore,
                workflowStore: InstallationWorkflowStore, transport: any BoundedHTTPTransport,
                access: @escaping () -> LocalInstallationAccess, now: @escaping @Sendable () -> Date,
                makeUUID: @escaping @Sendable () -> UUID, sleep: @escaping @Sendable (Duration) async throws -> Void,
                idempotencyKey: @escaping @Sendable () -> String) {
        self.stateDirectory = stateDirectory
        self.installer = installer
        self.managedStore = managedStore
        self.workflowStore = workflowStore
        self.transport = transport
        self.access = access
        self.now = now
        self.makeUUID = makeUUID
        self.sleep = sleep
        self.idempotencyKey = idempotencyKey
    }
}

@MainActor
public struct HostedInstallationHooks {
    public var check: () async throws -> Void
    public var progress: (String, String?) -> Void
    public var refresh: () async -> Void
    public var isPresent: (String) -> Bool
    public var changed: () -> Void
    public var noteStatus: (String, String) -> Void
    public var reviewLegacy: (InstallationIntent, String) async throws -> Void
    public var receiptCleared: (String, String) -> Void

    public init(check: @escaping () async throws -> Void, progress: @escaping (String, String?) -> Void, refresh: @escaping () async -> Void,
                isPresent: @escaping (String) -> Bool, changed: @escaping () -> Void, noteStatus: @escaping (String, String) -> Void,
                reviewLegacy: @escaping (InstallationIntent, String) async throws -> Void, receiptCleared: @escaping (String, String) -> Void) {
        self.check = check
        self.progress = progress
        self.refresh = refresh
        self.isPresent = isPresent
        self.changed = changed
        self.noteStatus = noteStatus
        self.reviewLegacy = reviewLegacy
        self.receiptCleared = receiptCleared
    }
}

public struct HostedPerformResult: Sendable, Equatable {
    public var installed: Bool
    public var receiptPending: Bool
    public var installationID: String?
    public var entityPath: String?
    public var status: String

    public init(installed: Bool, receiptPending: Bool, installationID: String?, entityPath: String?, status: String) {
        self.installed = installed
        self.receiptPending = receiptPending
        self.installationID = installationID
        self.entityPath = entityPath
        self.status = status
    }
}

public struct HostedAgentInstallItem: Codable, Sendable, Equatable {
    public var agents: [String]
    public var status: String
    public var installed: Bool
    public var receiptPending: Bool
    public var installationID: String?
    public var entityPath: String?
    public var errorCode: String?
    public var message: String?
    public var reviewPath: String?

    public init(agents: [String], status: String, installed: Bool = false, receiptPending: Bool = false, installationID: String? = nil,
                entityPath: String? = nil, errorCode: String? = nil, message: String? = nil, reviewPath: String? = nil) {
        self.agents = agents
        self.status = status
        self.installed = installed
        self.receiptPending = receiptPending
        self.installationID = installationID
        self.entityPath = entityPath
        self.errorCode = errorCode
        self.message = message
        self.reviewPath = reviewPath
    }
}

/// `.background` is the update and watch path. It does not create or re-enable a missing or disabled binding or subscription.
public enum RelationMaintenance: Sendable, Equatable {
    case establish
    case background
}

public enum HostedInstallationRejection: Error, Equatable, Sendable {
    case emptySelection
    case ambiguousReplace
    case disabledRelation
}

public enum HostedInstallationEngine {
    public static let nativeSkillEntry = "native-skill-directory"
    public static let nativeGateMessage = "当前服务器尚未支持这个原生安装目标，请升级服务端后重试。"

    public static func destinations(products: [LocalAgentProduct], home: URL, projectDirectory: URL?,
                                    replacePolicy: ManagedSkillReplacePolicy) throws -> [InstallationAgentDestination] {
        let groups = try InstallationAgentSelection.destinations(products: products, home: home, projectDirectory: projectDirectory)
        if groups.isEmpty { throw HostedInstallationRejection.emptySelection }
        if replacePolicy == .replaceSelectedDirectory && groups.count != 1 { throw HostedInstallationRejection.ambiguousReplace }
        return groups
    }

    @MainActor
    public static func intentFor(asset: Asset, product: LocalAgentProduct, projectDirectory: URL?, automaticUpdates: Bool,
                                 identity: ManagedInstallationIdentity, homeDirectory: URL, services: HostedInstallationServices,
                                 check: () async throws -> Void) async throws -> InstallationIntent {
        guard let revisionID = asset.headRevisionId?.raw else { throw HubClientError.invalidRequest("先保存并发布这份资产的版本，再安装。") }
        let values = try await services.workflowStore.intents(service: identity.serviceURL, accountID: identity.accountID, deviceID: identity.deviceID)
        try await check()
        let projectPath = projectDirectory?.standardizedFileURL.path
        if var existing = values.first(where: { $0.assetID == asset.id.raw && $0.product == product && $0.projectPath == projectPath }) {
            existing.localInstanceID = existing.localInstanceID.lowercased()
            if existing.automaticUpdates != automaticUpdates {
                existing.automaticUpdates = automaticUpdates
                existing.pinnedRevisionID = revisionID
                if existing.bindingID == nil { existing.createKey = services.idempotencyKey() }
            }
            return existing
        }
        let rememberedProject = projectPath.flatMap { path in values.first { $0.projectPath == path } }
        let uuid = services.makeUUID().uuidString
        var intent = InstallationIntent(id: uuid, service: identity.serviceURL, accountID: identity.accountID, deviceID: identity.deviceID,
            assetID: asset.id.raw, assetName: asset.title, slug: asset.slug, product: product, projectPath: projectPath,
            automaticUpdates: automaticUpdates, pinnedRevisionID: revisionID, projectID: rememberedProject?.projectID,
            localInstanceID: projectPath == nil ? identity.deviceID : (rememberedProject?.localInstanceID ?? services.makeUUID().uuidString).lowercased(),
            deviceProjectID: projectPath == nil ? nil : (rememberedProject?.deviceProjectID ?? services.makeUUID().uuidString),
            mappingGeneration: rememberedProject?.mappingGeneration ?? "0", profileID: services.makeUUID().uuidString, bindingID: nil,
            createKey: services.idempotencyKey(), installationID: nil, subscriptionUncertain: false, pendingReceipt: nil)
        intent.homePath = homeDirectory.path
        try await services.workflowStore.save(intent)
        try await check()
        return intent
    }

    @MainActor
    public static func prepareRelations(intent: inout InstallationIntent, client: any HostedInstallationClient,
                                        services: HostedInstallationServices, check: () async throws -> Void,
                                        relationPolicy: RelationMaintenance = .establish) async throws {
        var desired = try await client.desiredState(deviceId: intent.deviceID)
        try await check()
        if relationPolicy == .background {
            try backgroundRelationIsActive(intent: intent, desired: desired)
        }
        if intent.projectPath != nil {
            if intent.projectID == nil {
                let marker = "agent-hub-installation:\(intent.localInstanceID)"
                var cursor: String?
                repeat {
                    let page = try await client.listProjects(cursor: cursor)
                    try await check()
                    if let existing = page.items.first(where: { $0.repositoryHint == marker }) {
                        intent.projectID = existing.id.raw
                        break
                    }
                    cursor = page.nextCursor?.raw
                } while cursor != nil
                if intent.projectID == nil {
                    let project = try await client.createProject(CreateProjectRequest(
                        name: URL(fileURLWithPath: intent.projectPath!).lastPathComponent, repositoryHint: marker), idempotencyKey: intent.id)
                    try await check()
                    intent.projectID = project.id.raw
                }
                try await services.workflowStore.save(intent)
                try await check()
            }
            if let mapping = desired.deviceProjects.first(where: { $0.projectId.raw == intent.projectID && $0.localInstanceId.raw == intent.localInstanceID }) {
                intent.mappingGeneration = mapping.generation.raw
                intent.deviceProjectID = mapping.id.raw
            } else {
                let mapping = try await client.putDeviceProject(id: intent.deviceProjectID!,
                    request: PutDeviceProjectRequest(deviceId: intent.deviceID, projectId: intent.projectID!,
                        localInstanceId: intent.localInstanceID, baseGeneration: intent.mappingGeneration), idempotencyKey: intent.id)
                try await check()
                intent.mappingGeneration = mapping.generation.raw
            }
        }
        if let profile = desired.agentProfiles.first(where: { $0.product.raw == intent.product.rawValue && $0.surface == "cli" }) {
            intent.profileID = profile.id.raw
        } else {
            _ = try await client.putAgentProfile(deviceId: intent.deviceID, profileId: intent.profileID,
                request: PutAgentProfileRequest(baseGeneration: "0", product: intent.product.rawValue, surface: "cli",
                    version: "unknown", adapterVersion: "2026-11-22", support: "native",
                    evidence: [ProfileEvidenceBody(kind: "source", ref: "agent-hub:skill-native-adapter", note: "原生 Skill 安装适配；本机 Agent 运行未验证")],
                    runtimeVerified: false, capabilitiesDigest: nil), idempotencyKey: intent.id)
            try await check()
        }
        if intent.bindingID == nil {
            let matching = desired.bindings.first { binding in
                binding.assetId.raw == intent.assetID && binding.scope.raw == intent.scope && binding.projectId?.raw == intent.projectID &&
                binding.targets.count == 1 && binding.targets.first?.product.raw == intent.product.rawValue &&
                binding.targets.first?.nativeEntry == nativeSkillEntry &&
                desired.subscriptions.contains { $0.bindingId == binding.id && $0.enabled && $0.tombstonedAt == nil && $0.localInstanceIds.map(\.raw) == [intent.localInstanceID] }
            }
            if let matching { intent.bindingID = matching.id.raw }
            else {
                let binding = try await client.createBinding(BindingCreateRequest(assetId: intent.assetID, scope: intent.scope, projectId: intent.projectID,
                    targets: [BindingTargetBody(product: intent.product.rawValue, surface: intent.scope, nativeEntry: nativeSkillEntry)],
                    revisionSelector: RevisionSelectorBody(kind: intent.automaticUpdates ? "followLatest" : "pinned", revisionId: intent.automaticUpdates ? nil : intent.pinnedRevisionID),
                    enabled: true, generation: "0", requiredSemantics: nil), idempotencyKey: intent.createKey)
                try await check()
                intent.bindingID = binding.id.raw
            }
            try await services.workflowStore.save(intent)
            try await check()
        }
        desired = try await client.desiredState(deviceId: intent.deviceID)
        try await check()
        if relationPolicy == .background {
            try backgroundRelationIsActive(intent: intent, desired: desired)
        }
        if let binding = desired.bindings.first(where: { $0.id.raw == intent.bindingID }) {
            try validateNativeInstallationBinding(binding, intent: intent)
            let expectedKind = intent.automaticUpdates ? "followLatest" : "pinned"
            let expectedRevision = intent.automaticUpdates ? nil : intent.pinnedRevisionID
            if !binding.enabled || binding.revisionSelector.kind.raw != expectedKind || binding.revisionSelector.revisionId?.raw != expectedRevision {
                _ = try await client.patchBinding(id: binding.id.raw, request: PatchBindingRequest(baseGeneration: binding.generation.raw,
                    revisionSelector: RevisionSelectorBody(kind: expectedKind, revisionId: expectedRevision), enabled: true), idempotencyKey: nil)
                try await check()
            }
        }
        let subscription = desired.subscriptions.first { $0.bindingId.raw == intent.bindingID }
        guard subscription?.tombstonedAt == nil else { throw HubClientError.invalidRequest("这份安装的更新关系已终止，未修改本机文件。") }
        if subscription?.enabled != true || subscription?.localInstanceIds.contains(where: { $0.raw.lowercased() == intent.localInstanceID.lowercased() }) != true {
            var localInstances = subscription?.localInstanceIds.map(\.raw) ?? []
            if !localInstances.contains(where: { $0.lowercased() == intent.localInstanceID.lowercased() }) { localInstances.append(intent.localInstanceID) }
            intent.subscriptionUncertain = true
            try await services.workflowStore.save(intent)
            try await check()
            _ = try await client.putSubscription(deviceId: intent.deviceID, bindingId: intent.bindingID!,
                request: SubscriptionBody(baseGeneration: subscription?.generation.raw ?? "0", localInstanceIds: localInstances, enabled: true, tombstone: false),
                idempotencyKey: intent.id)
            try await check()
        }
        intent.subscriptionUncertain = false
        try await services.workflowStore.save(intent)
        try await check()
    }

    @MainActor
    public static func perform(intent: inout InstallationIntent, asset: Asset, client: any HostedInstallationClient,
                               identity: ManagedInstallationIdentity, homeDirectory: URL, replacePolicy: ManagedSkillReplacePolicy,
                               services: HostedInstallationServices, hooks: HostedInstallationHooks,
                               relationPolicy: RelationMaintenance = .establish) async throws -> HostedPerformResult {
        try await hooks.check()
        if intent.pendingReceipt != nil {
            try await deliverReceipt(intent: &intent, identity: identity, client: client, services: services, hooks: hooks)
            if let installationID = intent.installationID {
                await hooks.refresh()
                try await hooks.check()
                guard hooks.isPresent(installationID) else { throw ManagedInstallationError.modifiedTarget }
                hooks.progress("installed", nil)
                return HostedPerformResult(installed: true, receiptPending: false, installationID: installationID, entityPath: nil, status: "")
            }
        }
        let authorization = try ManagedInstallationAuthorization(
            home: intent.homePath.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? homeDirectory,
            product: intent.product, projectDirectory: intent.projectPath.map { URL(fileURLWithPath: $0, isDirectory: true) },
            configurationRoot: intent.configurationPath.map { URL(fileURLWithPath: $0, isDirectory: true) })
        try await requireServerCapability(client: client, product: intent.product, scope: intent.scope, logicalRoot: authorization.logicalRoot)
        try await hooks.check()
        if intent.installationID == nil {
            let previous = try await services.managedStore.records(identity: identity)
            try await hooks.check()
            if let record = previous.first(where: { $0.assetID == intent.assetID && $0.product == intent.product && $0.rootURL == authorization.rootURL && $0.slug == intent.slug }) {
                intent.installationID = record.id
                if record.receiptPending { intent.pendingReceipt = pendingReceipt(record: record, services: services) }
            }
        }
        let early = try await services.installer.preflight(authorization: authorization, slug: intent.slug, identity: identity,
            existingInstallationID: intent.installationID, access: services.access(), replacePolicy: replacePolicy)
        try await hooks.check()
        if let recoveredID = early.recoveredInstallationID {
            let recovered = try await services.managedStore.records(identity: identity)
            try await hooks.check()
            guard let record = recovered.first(where: { $0.id == recoveredID }), record.assetID == intent.assetID else {
                throw ManagedInstallationError.unownedTarget
            }
            intent.installationID = record.id
            intent.bindingID = record.bindingID
            intent.pendingReceipt = pendingReceipt(record: record, services: services)
        }
        if intent.pendingReceipt != nil {
            try await services.workflowStore.save(intent)
            try await hooks.check()
            guard let installationID = intent.installationID else { throw ManagedInstallationError.modifiedTarget }
            await hooks.refresh()
            try await hooks.check()
            guard hooks.isPresent(installationID) else { throw ManagedInstallationError.modifiedTarget }
            hooks.changed()
            hooks.progress("installed", "已恢复安装；正在确认结果")
            do {
                try await deliverReceipt(intent: &intent, identity: identity, client: client, services: services, hooks: hooks)
                hooks.progress("installed", "已恢复安装")
                return HostedPerformResult(installed: true, receiptPending: false, installationID: installationID, entityPath: nil, status: "已恢复安装")
            } catch {
                try await hooks.check()
                hooks.progress("installed", "已恢复安装；联网后确认结果")
                return HostedPerformResult(installed: true, receiptPending: true, installationID: installationID, entityPath: nil, status: "已恢复安装；联网后确认结果")
            }
        }
        try await prepareRelations(intent: &intent, client: client, services: services, check: hooks.check, relationPolicy: relationPolicy)
        hooks.progress("compiling", "正在准备已验证的 Skill 安装包")
        guard let desiredRevision = intent.automaticUpdates ? asset.headRevisionId?.raw : intent.pinnedRevisionID else {
            throw HubClientError.invalidRequest("资产没有可安装的正式版本。")
        }
        let compilation = try await client.compileRevision(assetId: intent.assetID, revisionId: desiredRevision, idempotencyKey: intent.id + ":compile:" + desiredRevision)
        try await hooks.check()
        let job = try await waitForCompilation(compilation.id.raw, client: client, services: services, hooks: hooks)
        try await hooks.check()
        guard case .known(.succeeded) = job.status else { throw HubClientError.invalidRequest("安装包编译失败；已有文件未改变。") }
        let preflight = try await services.installer.preflight(authorization: authorization, slug: intent.slug, identity: identity,
            existingInstallationID: intent.installationID, access: services.access(), replacePolicy: replacePolicy)
        try await hooks.check()
        let plan: DeploymentPlan
        do {
            plan = try await client.createDeploymentPlan(CreateDeploymentPlanBody(deviceId: identity.deviceID, localInstanceId: intent.localInstanceID,
                targetGroupId: "install-\(intent.id)", logicalPath: LogicalPathBody(root: preflight.logicalRoot, relativePath: preflight.relativePath),
                expectedExistingState: preflight.expectedState, localMappingGeneration: intent.mappingGeneration, rootIdentityDigest: preflight.rootIdentityDigest,
                discoveredReaders: [intent.product.rawValue]), idempotencyKey: nil)
        } catch {
            try await hooks.check()
            if serverCode(error) == "TARGET_PATH_CONFLICT" {
                do { try await hooks.reviewLegacy(intent, preflight.logicalRoot) } catch { try await hooks.check() }
            }
            throw error
        }
        try await hooks.check()
        guard plan.deviceId.raw == identity.deviceID,
              plan.ownerSet.contains(where: { $0.ownerId.raw == intent.bindingID && $0.resolvedRevisionId.raw == desiredRevision }),
              plan.operations.count == 1, let operation = plan.operations.first else {
            throw HubClientError.invalidRequest("服务端安装计划与本机目标不符，未写入文件。")
        }
        let expectation = try FrozenArtifactExpectation(plan: plan, operationID: operation.id.raw)
        hooks.progress("downloading", "正在下载并校验安装包")
        let ticket = try await client.artifactDownloadTicket(artifactId: expectation.artifactID.raw)
        try await hooks.check()
        let payload = try await ArtifactDownloader(transport: services.transport, now: services.now).download(expectation: expectation, ticket: ticket)
        try await hooks.check()
        let began = try await client.beginDeployment(planId: plan.id.raw, request: beginBody(plan), idempotencyKey: intent.id + ":" + plan.id.raw)
        try await hooks.check()
        guard began.planId == plan.id, let startBefore = parseDate(began.startBefore.raw) else {
            throw HubClientError.invalidRequest("服务端开始凭据与计划不符，未写入文件。")
        }
        hooks.progress("installing", "正在安装到 \(intent.product.displayName)")
        let record = try await services.installer.apply(ManagedInstallationRequest(identity: identity, assetID: intent.assetID, assetName: asset.title,
            slug: intent.slug, bindingID: intent.bindingID,
            revisionID: plan.ownerSet.first(where: { $0.ownerId.raw == intent.bindingID })!.resolvedRevisionId.raw,
            automaticUpdates: intent.automaticUpdates, authorization: authorization, payload: payload, plan: plan,
            begin: .accepted(attemptId: began.attemptId.raw, startBefore: startBefore), existingInstallationID: intent.installationID,
            access: services.access(), replacePolicy: replacePolicy))
        try await hooks.check()
        intent.installationID = record.id
        intent.pendingReceipt = InstallationPendingReceipt(id: services.makeUUID().uuidString, planID: plan.id.raw, operationID: operation.id.raw,
            attemptID: began.attemptId.raw, groupID: plan.targetGroupId, ownerSetDigest: plan.ownerSetDigest.raw, outputDigest: record.outputDigest,
            appliedAt: ISO8601DateFormatter().string(from: services.now()), fileHashes: record.fileHashes, logicalRoot: preflight.logicalRoot, slug: intent.slug)
        try await services.workflowStore.save(intent)
        try await hooks.check()
        await hooks.refresh()
        try await hooks.check()
        hooks.changed()
        guard hooks.isPresent(record.id) else { throw ManagedInstallationError.modifiedTarget }
        let installed = "已安装到 \(intent.product.displayName)"
        hooks.progress("installed", installed)
        do {
            try await deliverReceipt(intent: &intent, identity: identity, client: client, services: services, hooks: hooks)
            return HostedPerformResult(installed: true, receiptPending: false, installationID: record.id, entityPath: record.entityURL.path, status: installed)
        } catch {
            try await hooks.check()
            let waiting = "已安装；联网后确认更新状态"
            hooks.progress("installed", waiting)
            hooks.noteStatus(record.id, waiting)
            return HostedPerformResult(installed: true, receiptPending: true, installationID: record.id, entityPath: record.entityURL.path, status: waiting)
        }
    }

    @MainActor
    public static func requireServerCapability(client: any HostedInstallationClient, product: LocalAgentProduct, scope: String, logicalRoot: String) async throws {
        let readiness = try await client.installationReadiness()
        guard readiness.protocolVersion == 1, readiness.exactRevisionCompile, readiness.nativeSkillEntry == nativeSkillEntry,
              readiness.nativeSkillTargets.contains(where: { $0.product.raw == product.rawValue && $0.scope.raw == scope &&
                  $0.logicalRoot.raw == logicalRoot && $0.deploymentEnabled }) else {
            throw HubClientError.invalidRequest(nativeGateMessage)
        }
    }

    public static func validateNativeInstallationBinding(_ binding: Binding?, intent: InstallationIntent) throws {
        guard let binding, binding.id.raw.lowercased() == intent.bindingID?.lowercased(),
              binding.assetId.raw.lowercased() == intent.assetID.lowercased(), binding.scope.raw == intent.scope,
              binding.projectId?.raw.lowercased() == intent.projectID?.lowercased(), binding.targets.count == 1,
              binding.targets.first?.product.raw == intent.product.rawValue, binding.targets.first?.surface.raw == intent.scope,
              binding.targets.first?.nativeEntry == nativeSkillEntry else {
            throw HubClientError.conflict(HubServerError(status: 409, code: "CONFLICT", message: "安装分发目标已变化，请重新检查；未修改其他目标的设置。", details: nil))
        }
    }

    @MainActor
    public static func pendingReceipt(record: ManagedInstallationRecord, services: HostedInstallationServices) -> InstallationPendingReceipt {
        InstallationPendingReceipt(id: services.makeUUID().uuidString, planID: record.planID, operationID: record.operationID,
            attemptID: record.attemptID, groupID: record.targetGroupID, ownerSetDigest: record.ownerSetDigest, outputDigest: record.outputDigest,
            appliedAt: ISO8601DateFormatter().string(from: record.updatedAt), fileHashes: record.fileHashes, logicalRoot: record.logicalRoot, slug: record.slug)
    }

    @MainActor
    public static func deliverReceipt(intent: inout InstallationIntent, identity: ManagedInstallationIdentity, client: any HostedInstallationClient,
                                      services: HostedInstallationServices, hooks: HostedInstallationHooks) async throws {
        guard let receipt = intent.pendingReceipt else { return }
        let body = SubmitDeploymentReceiptBody(id: receipt.id, planId: receipt.planID, operationId: receipt.operationID, attemptId: receipt.attemptID,
            phase: "filesApplied", groupId: receipt.groupID, ownerSetDigest: receipt.ownerSetDigest, outputDigest: receipt.outputDigest,
            fileHashes: receipt.fileHashes.sorted { $0.key < $1.key }.map {
                ReceiptFileHashBody(logicalPath: LogicalPathBody(root: receipt.logicalRoot, relativePath: receipt.slug + "/" + $0.key), digest: $0.value)
            }, managementState: "bound", discoveryState: "expectedVisible", discoverySource: "native-skill-directory", runtimeState: "notVerified",
            error: nil, appliedAt: receipt.appliedAt, ownershipBaseline: nil, transactionPreimage: nil)
        _ = try await client.submitDeploymentReceipt(planId: receipt.planID, request: body, idempotencyKey: receipt.id)
        try await hooks.check()
        if let installationID = intent.installationID {
            try await services.managedStore.markReceiptDelivered(id: installationID, identity: identity, planID: receipt.planID)
            try await hooks.check()
            hooks.receiptCleared(installationID, receipt.planID)
        }
        intent.pendingReceipt = nil
        try await services.workflowStore.save(intent)
        try await hooks.check()
    }

    @MainActor
    public static func configureAutomaticUpdates(record: ManagedInstallationRecord, enabled: Bool, client: any HostedInstallationClient,
                                                 services: HostedInstallationServices, check: () async throws -> Void) async throws {
        guard record.origin != .hubCheckout else { throw HubClientError.invalidRequest("云端检出的自动更新只改本机记录。") }
        guard let bindingID = record.bindingID else { throw HubClientError.invalidRequest("安装记录缺少更新关系，请重新选择安装目标。") }
        let binding = try await client.binding(id: bindingID)
        try await check()
        let selector = RevisionSelectorBody(kind: enabled ? "followLatest" : "pinned", revisionId: enabled ? nil : record.revisionID)
        if binding.revisionSelector.kind.raw != selector.kind || binding.revisionSelector.revisionId?.raw != selector.revisionId {
            _ = try await client.patchBinding(id: bindingID, request: PatchBindingRequest(baseGeneration: binding.generation.raw, revisionSelector: selector), idempotencyKey: nil)
            try await check()
        }
        try await services.managedStore.setAutomaticUpdates(id: record.id, identity: record.identity, enabled: enabled)
        try await check()
        let values = try await services.workflowStore.intents(service: record.identity.serviceURL, accountID: record.identity.accountID, deviceID: record.identity.deviceID)
        try await check()
        if var intent = values.first(where: { $0.installationID == record.id }) {
            intent.automaticUpdates = enabled
            intent.pinnedRevisionID = record.revisionID
            try await services.workflowStore.save(intent)
            try await check()
        }
    }

    @MainActor
    public static func waitForCompilation(_ jobID: String, client: any HostedInstallationClient, services: HostedInstallationServices,
                                          hooks: HostedInstallationHooks) async throws -> Job {
        for _ in 0..<90 {
            let job = try await client.job(id: jobID)
            try await hooks.check()
            guard job.id.raw == jobID else { throw HubClientError.decoding("编译任务身份不匹配") }
            if job.status.raw == "succeeded" || job.status.raw == "failed" { return job }
            try await services.sleep(.seconds(1))
            try await hooks.check()
        }
        throw HubClientError.conflict(HubServerError(status: 409, code: "PENDING_COMPILATION", message: "安装包正在编译，稍后重试。", details: nil))
    }

    /// Background update refuses a missing, disabled, tombstoned, or locally removed relation.
    /// It does not turn a binding back on, recreate a subscription, or put this device's instance back.
    static func backgroundRelationIsActive(intent: InstallationIntent, desired: DesiredState) throws {
        guard let bindingID = intent.bindingID,
              let binding = desired.bindings.first(where: { $0.id.raw == bindingID }),
              binding.enabled else {
            throw HostedInstallationRejection.disabledRelation
        }
        guard let subscription = desired.subscriptions.first(where: { $0.bindingId.raw == bindingID }),
              subscription.enabled, subscription.tombstonedAt == nil,
              subscription.localInstanceIds.contains(where: { $0.raw.lowercased() == intent.localInstanceID.lowercased() }) else {
            throw HostedInstallationRejection.disabledRelation
        }
    }

    public static func beginBody(_ plan: DeploymentPlan) -> BeginDeploymentBody {
        func refs(_ values: [GenerationRef]) -> [GenerationRefBody] {
            values.map { GenerationRefBody(id: $0.id.raw, generation: $0.generation.raw) }
        }
        return BeginDeploymentBody(planDigest: plan.planDigest.raw, ownerSetDigest: plan.ownerSetDigest.raw,
            generations: GenerationSnapshotBody(bindings: refs(plan.generations.bindings), subscriptions: refs(plan.generations.subscriptions),
                deviceProjects: refs(plan.generations.deviceProjects), agentProfiles: refs(plan.generations.agentProfiles)),
            localMappingGeneration: plan.localMappingGeneration.raw, rootIdentityDigest: plan.rootIdentityDigest.raw,
            ownershipBaseline: nil, transactionPreimage: nil)
    }

    public static func parseDate(_ value: String) -> Date? {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return parser.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }

    public static func serverCode(_ error: Error) -> String? {
        switch error as? HubClientError {
        case let .conflict(value), let .http(value): return value.code
        default: return nil
        }
    }
}
