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

    func intentFor(asset: Asset, product: LocalAgentProduct, projectDirectory: URL?,
                   automaticUpdates: Bool, context: InstallationContext) async throws -> InstallationIntent {
        guard let revisionID = asset.headRevisionId?.raw else { throw HubClientError.invalidRequest("先保存并发布这份资产的版本，再安装。") }
        let values = try await workflowStore.intents(service: context.identity.serviceURL,
            accountID: context.identity.accountID, deviceID: context.identity.deviceID)
        try validate(context)
        let projectPath = projectDirectory?.standardizedFileURL.path
        if var existing = values.first(where: { $0.assetID == asset.id.raw && $0.product == product && $0.projectPath == projectPath }) {
            existing.localInstanceID = existing.localInstanceID.lowercased()
            // A newer observed Head does not change a pending create's frozen request.
            if existing.automaticUpdates != automaticUpdates {
                existing.automaticUpdates = automaticUpdates
                existing.pinnedRevisionID = revisionID
                if existing.bindingID == nil { existing.createKey = session.runtime.idempotencyKey() }
            }
            return existing
        }
        let rememberedProject = projectPath.flatMap { path in values.first { $0.projectPath == path } }
        let uuid = session.runtime.makeUUID().uuidString
        var intent = InstallationIntent(id: uuid, service: context.identity.serviceURL,
            accountID: context.identity.accountID, deviceID: context.identity.deviceID,
            assetID: asset.id.raw, assetName: asset.title, slug: asset.slug, product: product,
            projectPath: projectPath, automaticUpdates: automaticUpdates, pinnedRevisionID: revisionID,
            projectID: rememberedProject?.projectID, localInstanceID: projectPath == nil ? context.identity.deviceID : (rememberedProject?.localInstanceID ?? session.runtime.makeUUID().uuidString).lowercased(),
            deviceProjectID: projectPath == nil ? nil : (rememberedProject?.deviceProjectID ?? session.runtime.makeUUID().uuidString),
            mappingGeneration: rememberedProject?.mappingGeneration ?? "0", profileID: session.runtime.makeUUID().uuidString,
            bindingID: nil, createKey: session.runtime.idempotencyKey(), installationID: nil,
            subscriptionUncertain: false, pendingReceipt: nil)
        intent.homePath = homeDirectory.path
        try await workflowStore.save(intent); try validate(context)
        return intent
    }

    func prepareRelations(intent: inout InstallationIntent, context: InstallationContext) async throws {
        var desired = try await context.api.desiredState(deviceId: context.identity.deviceID)
        try validate(context)
        if intent.projectPath != nil {
            if intent.projectID == nil {
                // An opaque marker lets a timed-out project create be recovered without uploading its path.
                let marker = "agent-hub-installation:\(intent.localInstanceID)"
                var cursor: String?
                repeat {
                    let page = try await context.api.listProjects(cursor: cursor)
                    try validate(context)
                    if let existing = page.items.first(where: { $0.repositoryHint == marker }) { intent.projectID = existing.id.raw; break }
                    cursor = page.nextCursor?.raw
                } while cursor != nil
                if intent.projectID == nil {
                    let project = try await context.api.createProject(CreateProjectRequest(
                        name: URL(fileURLWithPath: intent.projectPath!).lastPathComponent, repositoryHint: marker), idempotencyKey: intent.id)
                    try validate(context); intent.projectID = project.id.raw
                }
                try await workflowStore.save(intent); try validate(context)
            }
            if let mapping = desired.deviceProjects.first(where: { $0.projectId.raw == intent.projectID && $0.localInstanceId.raw == intent.localInstanceID }) {
                intent.mappingGeneration = mapping.generation.raw; intent.deviceProjectID = mapping.id.raw
            } else {
                let mapping = try await context.api.putDeviceProject(id: intent.deviceProjectID!,
                    request: PutDeviceProjectRequest(deviceId: context.identity.deviceID, projectId: intent.projectID!,
                        localInstanceId: intent.localInstanceID, baseGeneration: intent.mappingGeneration), idempotencyKey: intent.id)
                try validate(context); intent.mappingGeneration = mapping.generation.raw
            }
        }
        if let profile = desired.agentProfiles.first(where: { $0.product.raw == intent.product.rawValue && $0.surface == "cli" }) {
            intent.profileID = profile.id.raw
        } else {
            _ = try await context.api.putAgentProfile(deviceId: context.identity.deviceID, profileId: intent.profileID,
                request: PutAgentProfileRequest(baseGeneration: "0", product: intent.product.rawValue, surface: "cli",
                    version: "unknown", adapterVersion: "2026-11-22", support: "native",
                    evidence: [ProfileEvidenceBody(kind: "source", ref: "agent-hub:skill-native-adapter", note: "原生 Skill 安装适配；本机 Agent 运行未验证")],
                    runtimeVerified: false, capabilitiesDigest: nil), idempotencyKey: intent.id)
            try validate(context)
        }
        if intent.bindingID == nil {
            // Only this Mac's exact single-target relation can be reused. Another Mac's intent is independent.
            let matching = desired.bindings.first { binding in
                binding.assetId.raw == intent.assetID && binding.scope.raw == intent.scope && binding.projectId?.raw == intent.projectID &&
                binding.targets.count == 1 && binding.targets.first?.product.raw == intent.product.rawValue &&
                binding.targets.first?.nativeEntry == Self.nativeSkillEntry &&
                desired.subscriptions.contains { $0.bindingId == binding.id && $0.enabled && $0.tombstonedAt == nil && $0.localInstanceIds.map(\.raw) == [intent.localInstanceID] }
            }
            if let matching { intent.bindingID = matching.id.raw }
            else {
                let binding = try await context.api.createBinding(BindingCreateRequest(assetId: intent.assetID,
                    scope: intent.scope, projectId: intent.projectID,
                    targets: [BindingTargetBody(product: intent.product.rawValue, surface: intent.scope, nativeEntry: Self.nativeSkillEntry)],
                    revisionSelector: RevisionSelectorBody(kind: intent.automaticUpdates ? "followLatest" : "pinned", revisionId: intent.automaticUpdates ? nil : intent.pinnedRevisionID),
                    enabled: true, generation: "0", requiredSemantics: nil), idempotencyKey: intent.createKey)
                try validate(context); intent.bindingID = binding.id.raw
            }
            try await workflowStore.save(intent); try validate(context)
        }
        desired = try await context.api.desiredState(deviceId: context.identity.deviceID)
        try validate(context)
        if let binding = desired.bindings.first(where: { $0.id.raw == intent.bindingID }) {
            try validateNativeInstallationBinding(binding, intent: intent)
            let expectedKind = intent.automaticUpdates ? "followLatest" : "pinned"
            let expectedRevision = intent.automaticUpdates ? nil : intent.pinnedRevisionID
            if !binding.enabled || binding.revisionSelector.kind.raw != expectedKind || binding.revisionSelector.revisionId?.raw != expectedRevision {
                _ = try await context.api.patchBinding(id: binding.id.raw,
                    request: PatchBindingRequest(baseGeneration: binding.generation.raw,
                        revisionSelector: RevisionSelectorBody(kind: expectedKind, revisionId: expectedRevision), enabled: true), idempotencyKey: nil)
                try validate(context)
            }
        }
        let subscription = desired.subscriptions.first { $0.bindingId.raw == intent.bindingID }
        guard subscription?.tombstonedAt == nil else { throw HubClientError.invalidRequest("这份安装的更新关系已终止，未修改本机文件。") }
        if subscription?.enabled != true || subscription?.localInstanceIds.contains(where: { $0.raw.lowercased() == intent.localInstanceID.lowercased() }) != true {
            var localInstances = subscription?.localInstanceIds.map(\.raw) ?? []
            if !localInstances.contains(where: { $0.lowercased() == intent.localInstanceID.lowercased() }) { localInstances.append(intent.localInstanceID) }
            intent.subscriptionUncertain = true
            try await workflowStore.save(intent); try validate(context)
            _ = try await context.api.putSubscription(deviceId: context.identity.deviceID, bindingId: intent.bindingID!,
                request: SubscriptionBody(baseGeneration: subscription?.generation.raw ?? "0", localInstanceIds: localInstances, enabled: true, tombstone: false), idempotencyKey: intent.id)
            try validate(context)
        }
        intent.subscriptionUncertain = false
        try await workflowStore.save(intent); try validate(context)
    }

    func perform(intent: inout InstallationIntent, asset: Asset, context: InstallationContext,
                 replacePolicy: ManagedSkillReplacePolicy = .preserveUnmanaged) async throws {
        try validate(context)
        if intent.pendingReceipt != nil {
            try await deliverReceipt(intent: &intent, context: context)
            if let installationID = intent.installationID {
                await refreshRecords(); try validate(context)
                guard localStates[installationID] == .present else { throw ManagedInstallationError.modifiedTarget }
                phase = .installed; return
            }
        }
        let authorization = try ManagedInstallationAuthorization(home: intent.homePath.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? homeDirectory,
            product: intent.product, projectDirectory: intent.projectPath.map { URL(fileURLWithPath: $0, isDirectory: true) },
            configurationRoot: intent.configurationPath.map { URL(fileURLWithPath: $0, isDirectory: true) })
        try await requireServerCapability(api: context.api, product: intent.product, scope: intent.scope, logicalRoot: authorization.logicalRoot)
        try validate(context)
        // A durable Core record is the ownership evidence when the app stopped before saving workflow metadata.
        if intent.installationID == nil {
            let previous = try await managedStore.records(identity: context.identity)
            try validate(context)
            if let record = previous.first(where: { $0.assetID == intent.assetID && $0.product == intent.product &&
                $0.rootURL == authorization.rootURL && $0.slug == intent.slug }) {
                intent.installationID = record.id
                if record.receiptPending { intent.pendingReceipt = pendingReceipt(record: record) }
            }
        }
        // Reject an external or already-shared target before creating any distribution relationship.
        let early = try await installer.preflight(authorization: authorization, slug: intent.slug,
            identity: context.identity, existingInstallationID: intent.installationID, access: installationWriteAccess,
            replacePolicy: replacePolicy)
        try validate(context)
        if let recoveredID = early.recoveredInstallationID {
            let recovered = try await managedStore.records(identity: context.identity)
            try validate(context)
            guard let record = recovered.first(where: { $0.id == recoveredID }), record.assetID == intent.assetID else {
                throw ManagedInstallationError.unownedTarget
            }
            intent.installationID = record.id; intent.bindingID = record.bindingID
            intent.pendingReceipt = pendingReceipt(record: record)
        }
        if intent.pendingReceipt != nil {
            try await workflowStore.save(intent); try validate(context)
            await refreshRecords(); try validate(context)
            guard let installationID = intent.installationID, localStates[installationID] == .present else { throw ManagedInstallationError.modifiedTarget }
            onInstallationChanged?(); phase = .installed; status = "已恢复安装；正在确认结果"
            do { try await deliverReceipt(intent: &intent, context: context); status = "已恢复安装" }
            catch { try validate(context); status = "已恢复安装；联网后确认结果" }
            return
        }
        try await prepareRelations(intent: &intent, context: context)
        phase = .compiling; status = "正在准备已验证的 Skill 安装包"
        guard let desiredRevision = intent.automaticUpdates ? asset.headRevisionId?.raw : intent.pinnedRevisionID else {
            throw HubClientError.invalidRequest("资产没有可安装的正式版本。")
        }
        let compilation = try await context.api.compileRevision(assetId: intent.assetID, revisionId: desiredRevision,
            idempotencyKey: intent.id + ":compile:" + desiredRevision)
        try validate(context)
        let job = try await waitForCompilation(compilation.id.raw, context: context)
        try validate(context)
        guard case .known(.succeeded) = job.status else { throw HubClientError.invalidRequest("安装包编译失败；已有文件未改变。") }
        let preflight = try await installer.preflight(authorization: authorization, slug: intent.slug,
            identity: context.identity, existingInstallationID: intent.installationID, access: installationWriteAccess,
            replacePolicy: replacePolicy)
        try validate(context)
        let plan: DeploymentPlan
        do {
            plan = try await context.api.createDeploymentPlan(CreateDeploymentPlanBody(
                deviceId: context.identity.deviceID, localInstanceId: intent.localInstanceID,
                targetGroupId: "install-\(intent.id)", logicalPath: LogicalPathBody(root: preflight.logicalRoot, relativePath: preflight.relativePath),
                expectedExistingState: preflight.expectedState, localMappingGeneration: intent.mappingGeneration,
                rootIdentityDigest: preflight.rootIdentityDigest, discoveredReaders: [intent.product.rawValue]), idempotencyKey: nil)
        } catch {
            try validate(context)
            if HubFailureMap.present(error).code == "TARGET_PATH_CONFLICT" {
                do { try await reviewLegacySubscriptionConflict(intent: intent, context: context, logicalRoot: preflight.logicalRoot) }
                catch { try validate(context) }
            }
            throw error
        }
        try validate(context)
        guard plan.deviceId.raw == context.identity.deviceID,
              plan.ownerSet.contains(where: { $0.ownerId.raw == intent.bindingID && $0.resolvedRevisionId.raw == desiredRevision }), plan.operations.count == 1,
              let operation = plan.operations.first else { throw HubClientError.invalidRequest("服务端安装计划与本机目标不符，未写入文件。") }
        let expectation = try FrozenArtifactExpectation(plan: plan, operationID: operation.id.raw)
        phase = .downloading; status = "正在下载并校验安装包"
        let ticket = try await context.api.artifactDownloadTicket(artifactId: expectation.artifactID.raw)
        try validate(context)
        let payload = try await ArtifactDownloader(transport: artifactTransport, now: session.runtime.now)
            .download(expectation: expectation, ticket: ticket)
        try validate(context)
        let began = try await context.api.beginDeployment(planId: plan.id.raw, request: Self.beginBody(plan), idempotencyKey: intent.id + ":" + plan.id.raw)
        try validate(context)
        guard began.planId == plan.id, let startBefore = Self.parseDate(began.startBefore.raw) else {
            throw HubClientError.invalidRequest("服务端开始凭据与计划不符，未写入文件。")
        }
        phase = .installing; status = "正在安装到 \(intent.product.displayName)"
        let record = try await installer.apply(ManagedInstallationRequest(identity: context.identity,
            assetID: intent.assetID, assetName: asset.title, slug: intent.slug, bindingID: intent.bindingID,
            revisionID: plan.ownerSet.first(where: { $0.ownerId.raw == intent.bindingID })!.resolvedRevisionId.raw,
            automaticUpdates: intent.automaticUpdates, authorization: authorization, payload: payload,
            plan: plan, begin: .accepted(attemptId: began.attemptId.raw, startBefore: startBefore),
            existingInstallationID: intent.installationID, access: installationWriteAccess, replacePolicy: replacePolicy))
        try validate(context)
        intent.installationID = record.id
        intent.pendingReceipt = InstallationPendingReceipt(id: session.runtime.makeUUID().uuidString, planID: plan.id.raw,
            operationID: operation.id.raw, attemptID: began.attemptId.raw, groupID: plan.targetGroupId,
            ownerSetDigest: plan.ownerSetDigest.raw, outputDigest: record.outputDigest,
            appliedAt: ISO8601DateFormatter().string(from: session.runtime.now()), fileHashes: record.fileHashes,
            logicalRoot: preflight.logicalRoot, slug: intent.slug)
        try await workflowStore.save(intent); try validate(context)
        await refreshRecords(); try validate(context)
        onInstallationChanged?()
        guard localStates[record.id] == .present else { throw ManagedInstallationError.modifiedTarget }
        phase = .installed; status = "已安装到 \(intent.product.displayName)"
        do { try await deliverReceipt(intent: &intent, context: context) }
        catch { try validate(context); status = "已安装；联网后确认更新状态"; recordStatuses[record.id] = status }
    }

    func requireServerCapability(api: any HubAPI, product: LocalAgentProduct, scope: String, logicalRoot: String) async throws {
        let readiness = try await api.installationReadiness()
        guard readiness.protocolVersion == 1, readiness.exactRevisionCompile, readiness.nativeSkillEntry == Self.nativeSkillEntry,
              readiness.nativeSkillTargets.contains(where: { $0.product.raw == product.rawValue && $0.scope.raw == scope &&
                  $0.logicalRoot.raw == logicalRoot && $0.deploymentEnabled }) else {
            throw HubClientError.invalidRequest("当前服务器尚未支持这个原生安装目标，请升级服务端后重试。")
        }
    }

    func pendingReceipt(record: ManagedInstallationRecord) -> InstallationPendingReceipt {
        InstallationPendingReceipt(id: session.runtime.makeUUID().uuidString,
            planID: record.planID, operationID: record.operationID, attemptID: record.attemptID,
            groupID: record.targetGroupID, ownerSetDigest: record.ownerSetDigest, outputDigest: record.outputDigest,
            appliedAt: ISO8601DateFormatter().string(from: record.updatedAt), fileHashes: record.fileHashes,
            logicalRoot: record.logicalRoot, slug: record.slug)
    }

    func waitForCompilation(_ jobID: String, context: InstallationContext) async throws -> Job {
        for _ in 0..<90 {
            let job = try await context.api.job(id: jobID)
            try validate(context)
            guard job.id.raw == jobID else { throw HubClientError.decoding("编译任务身份不匹配") }
            if job.status.raw == "succeeded" || job.status.raw == "failed" { return job }
            try await session.runtime.sleep(.seconds(1))
            try validate(context)
        }
        throw HubClientError.conflict(HubServerError(status: 409, code: "PENDING_COMPILATION", message: "安装包正在编译，稍后重试。", details: nil))
    }

    func deliverReceipt(intent: inout InstallationIntent, context: InstallationContext) async throws {
        guard let receipt = intent.pendingReceipt else { return }
        let body = SubmitDeploymentReceiptBody(id: receipt.id, planId: receipt.planID, operationId: receipt.operationID,
            attemptId: receipt.attemptID, phase: "filesApplied", groupId: receipt.groupID,
            ownerSetDigest: receipt.ownerSetDigest, outputDigest: receipt.outputDigest,
            fileHashes: receipt.fileHashes.sorted(by: { $0.key < $1.key }).map {
                ReceiptFileHashBody(logicalPath: LogicalPathBody(root: receipt.logicalRoot, relativePath: receipt.slug + "/" + $0.key), digest: $0.value)
            }, managementState: "bound", discoveryState: "expectedVisible", discoverySource: "native-skill-directory",
            runtimeState: "notVerified", error: nil, appliedAt: receipt.appliedAt, ownershipBaseline: nil, transactionPreimage: nil)
        _ = try await context.api.submitDeploymentReceipt(planId: receipt.planID, request: body, idempotencyKey: receipt.id)
        try validate(context)
        if let installationID = intent.installationID {
            try await managedStore.markReceiptDelivered(id: installationID, identity: context.identity, planID: receipt.planID)
            try validate(context)
            if let index = records.firstIndex(where: { $0.id == installationID && $0.identity == context.identity && $0.planID == receipt.planID }) {
                records[index].receiptPending = false
            }
        }
        intent.pendingReceipt = nil
        try await workflowStore.save(intent); try validate(context)
    }

    static func beginBody(_ plan: DeploymentPlan) -> BeginDeploymentBody {
        func refs(_ values: [GenerationRef]) -> [GenerationRefBody] {
            values.map { GenerationRefBody(id: $0.id.raw, generation: $0.generation.raw) }
        }
        return BeginDeploymentBody(planDigest: plan.planDigest.raw, ownerSetDigest: plan.ownerSetDigest.raw,
            generations: GenerationSnapshotBody(bindings: refs(plan.generations.bindings), subscriptions: refs(plan.generations.subscriptions),
                deviceProjects: refs(plan.generations.deviceProjects), agentProfiles: refs(plan.generations.agentProfiles)),
            localMappingGeneration: plan.localMappingGeneration.raw, rootIdentityDigest: plan.rootIdentityDigest.raw,
            ownershipBaseline: nil, transactionPreimage: nil)
    }
    static func parseDate(_ value: String) -> Date? {
        let parser = ISO8601DateFormatter(); parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return parser.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }
}
