import AgentHubContract
import Foundation

/// The local selection and committed directory groups needed to resume a hosted batch.
/// Destination paths are deliberately absent: destinations are recomputed from the current local authorization.
public struct HostedInstallationBatchDocument: Codable, Equatable, Sendable {
    public var products: [String]
    public var completed: [HostedAgentInstallItem]
    public var replacePolicy: String

    public init(products: [String], completed: [HostedAgentInstallItem] = [], replacePolicy: String = "preserveUnmanaged") {
        self.products = products
        self.completed = completed
        self.replacePolicy = replacePolicy
    }
}

public struct InvocationRepairDocument: Codable, Equatable, Sendable {
    public var schema: Int
    public var service: String
    public var accountID: String
    public var deviceID: String
    public var assetID: String
    public var baseHeadID: String
    public var product: String
    public var projectPath: String?
    public var automaticUpdates: Bool
    public var archiveDigest: String
    public var findings: [String]
    public var batch: HostedInstallationBatchDocument?

    public init(schema: Int = 1, service: String, accountID: String, deviceID: String, assetID: String, baseHeadID: String,
                product: String, projectPath: String?, automaticUpdates: Bool, archiveDigest: String, findings: [String],
                batch: HostedInstallationBatchDocument? = nil) {
        self.schema = schema
        self.service = service
        self.accountID = accountID
        self.deviceID = deviceID
        self.assetID = assetID
        self.baseHeadID = baseHeadID
        self.product = product
        self.projectPath = projectPath
        self.automaticUpdates = automaticUpdates
        self.archiveDigest = archiveDigest
        self.findings = findings
        self.batch = batch
    }
}

public struct LegacySubscriptionDocument: Codable, Equatable, Sendable {
    public var schema: Int
    public var service: String
    public var accountID: String
    public var deviceID: String
    public var assetID: String
    public var product: String
    public var localInstanceID: String
    public var logicalRoot: String
    public var slug: String
    public var scope: String
    public var bindingID: String?
    public var projectPath: String?
    public var projectID: String?
    public var fingerprint: String
    public var automaticUpdates: Bool
    public var candidates: [InstallationLegacySubscriptionConflict]
    public var batch: HostedInstallationBatchDocument?

    public init(schema: Int = 1, service: String, accountID: String, deviceID: String, assetID: String, product: String,
                localInstanceID: String, logicalRoot: String, slug: String, scope: String, bindingID: String?, projectPath: String?,
                projectID: String?, fingerprint: String, automaticUpdates: Bool, candidates: [InstallationLegacySubscriptionConflict],
                batch: HostedInstallationBatchDocument? = nil) {
        self.schema = schema
        self.service = service
        self.accountID = accountID
        self.deviceID = deviceID
        self.assetID = assetID
        self.product = product
        self.localInstanceID = localInstanceID
        self.logicalRoot = logicalRoot
        self.slug = slug
        self.scope = scope
        self.bindingID = bindingID
        self.projectPath = projectPath
        self.projectID = projectID
        self.fingerprint = fingerprint
        self.automaticUpdates = automaticUpdates
        self.candidates = candidates
        self.batch = batch
    }

    public func conflictContext() -> LegacySkillSubscriptionConflict.Context {
        LegacySkillSubscriptionConflict.Context(deviceID: deviceID, localInstanceID: localInstanceID, assetID: assetID,
            currentBindingID: bindingID, scope: scope, projectID: projectID, logicalRoot: logicalRoot, assetSlug: slug)
    }
}

public struct InvocationInspection: Sendable, Equatable {
    public var selectedRevisionID: String
    public var review: InvocationRepairReview?
    public var archiveDigest: String?
    public var findings: [String]
}

public struct LegacySubscriptionReviewOutcome: Sendable {
    public var review: LegacySkillSubscriptionConflict.Review
    public var conflicts: [InstallationLegacySubscriptionConflict]
    public var canUnsubscribe: Bool
    public var logicalRoot: String
}

public struct HostedRepairArchiveUnavailable: Error, Equatable, Sendable {}

public enum HostedRepairWorkflow {
    public nonisolated static func repairArchive(_ content: SkillContent) throws -> Data {
        let files = try content.files.map { file -> UstarArchive.File in
            guard let text = file.text else { throw HubClientError.invalidRequest("源包包含无法逐字恢复的文件，请从完整源包重新导入后保存。") }
            let bytes = Data(text.utf8)
            guard bytes.count == file.byteLength, HubDigest.sha256Hex(bytes) == file.digest.raw else {
                throw HubClientError.invalidRequest("源文件摘要不一致，已停止修正；请重新读取完整源包。")
            }
            return UstarArchive.File(path: file.relativePath, bytes: bytes, executable: file.executable)
        }
        return try UstarArchive.encode(files: files)
    }

    public nonisolated static func hasInvocationDiagnostic(_ error: Error) -> Bool {
        semanticDiagnostics(error).contains { $0.semantic == "invocation:userOnly" && $0.requiredSemantics.invocation.raw == "userOnly" }
    }

    public nonisolated static func semanticDiagnostics(_ error: Error) -> [SemanticGapDiagnostic] {
        let server: HubServerError
        switch error as? HubClientError {
        case let .conflict(value), let .http(value): server = value
        default: return []
        }
        guard server.code == "CROSS_READER_SEMANTIC_GAP", case let .object(details)? = server.details,
              case let .array(values)? = details["diagnostics"] else { return [] }
        return values.compactMap { value in
            guard let data = try? JSONEncoder().encode(value) else { return nil }
            return try? JSONDecoder().decode(SemanticGapDiagnostic.self, from: data)
        }
    }

    public nonisolated static func semanticGapMessage(_ error: Error) -> String {
        let products = ["claude": "Claude Code", "codex": "Codex", "grok": "Grok", "antigravity": "Antigravity"]
        let requirements = ["invocation:userOnly": "仅用户调用", "toolAuthorization": "工具授权", "subAgent": "子 Agent", "dynamicPreprocess": "动态预处理", "reader": "读取规则"]
        let reasons = Set(semanticDiagnostics(error).map { diagnostic in
            "\(products[diagnostic.reader] ?? "未知 Agent")：\(requirements[diagnostic.semantic] ?? "所需语义")"
        }).sorted()
        return "尚无充分证据确认目标 Agent 能保留资产要求（" + (reasons.isEmpty ? "调用或执行约束" : reasons.joined(separator: "；")) + "）。本机文件未改变。请检查资产要求与原生标记；其他约束仍须通过校验。"
    }

    public nonisolated static func repairHeadConflict() -> HubClientError {
        .conflict(HubServerError(status: 409, code: "CONFLICT", message: "审阅后资产 Head 已变化，未覆盖新版本。请重新检查安装。", details: nil))
    }

    /// Returns a review only when the frozen revision can be republished without changing package bytes.
    public nonisolated static func offer(revision: Revision, expectedRevisionID: String, assetID: String, service: String, accountID: String) throws -> (InvocationRepairReview, String, [String])? {
        guard revision.id.raw == expectedRevisionID, revision.assetId.raw == assetID else {
            throw HubClientError.decoding("待安装版本身份不一致")
        }
        guard case let .skill(content) = revision.content,
              SkillInvocationSemantics.correctedContentIfMismatched(content) != nil else { return nil }
        let archive: Data
        do { archive = try repairArchive(content) } catch { throw HostedRepairArchiveUnavailable() }
        let review = InvocationRepairReview(service: LocalInstallationStore.normalizeServiceURL(service), accountID: accountID,
            assetID: assetID, baseHeadID: expectedRevisionID)
        return (review, HubDigest.sha256Hex(archive), ["调用方式标记与 SKILL.md 不一致：云端要求仅用户调用，文件声明可由模型调用。源文件和旧版本保留。"])
    }

    /// Reads the same frozen selection as installation. It does not register a device, save an intent, or create a binding.
    @MainActor
    public static func reviewBeforeInstallation(asset: Asset, product: LocalAgentProduct, projectPath: String?, automaticUpdates: Bool,
                                                client: any HostedInstallationClient, service: String, accountID: String,
                                                resolveDeviceID: () async throws -> String?, workflowStore: InstallationWorkflowStore,
                                                onSelected: (String) -> Void, check: () async throws -> Void) async throws -> InvocationInspection? {
        guard var selected = asset.headRevisionId?.raw else { return nil }
        let normalized = LocalInstallationStore.normalizeServiceURL(service)
        let deviceID = try await resolveDeviceID()
        if let deviceID, !automaticUpdates {
            let intents = try await workflowStore.intents(service: normalized, accountID: accountID, deviceID: deviceID)
            try await check()
            if let pinned = intents.first(where: { $0.assetID == asset.id.raw && $0.product == product && $0.projectPath == projectPath && !$0.automaticUpdates }) {
                selected = pinned.pinnedRevisionID
            }
        }
        onSelected(selected)
        let revision = try await client.revision(assetId: asset.id.raw, revisionId: selected)
        try await check()
        let offered: (InvocationRepairReview, String, [String])?
        do {
            offered = try await Task.detached { try offer(revision: revision, expectedRevisionID: selected, assetID: asset.id.raw, service: normalized, accountID: accountID) }.value
        } catch is HostedRepairArchiveUnavailable {
            try await check()
            return InvocationInspection(selectedRevisionID: selected, review: nil, archiveDigest: nil, findings: [])
        }
        guard let offered else { return InvocationInspection(selectedRevisionID: selected, review: nil, archiveDigest: nil, findings: []) }
        try await check()
        return InvocationInspection(selectedRevisionID: selected, review: offered.0, archiveDigest: offered.1, findings: offered.2)
    }

    /// Publishes one corrected immutable revision. A later call resumes the same upload and key.
    @MainActor
    public static func publish(review: InvocationRepairReview, product: LocalAgentProduct, projectPath: String?,
                               client: any HostedInstallationClient, store: InvocationRepairStore, workflowStore: InstallationWorkflowStore,
                               deviceID: String?, makeUUID: () -> UUID, sleep: (Duration) async throws -> Void,
                               check: () async throws -> Void) async throws -> Asset {
        let original = try await client.revision(assetId: review.assetID, revisionId: review.baseHeadID)
        try await check()
        guard case let .skill(content) = original.content, let proposal = SkillInvocationSemantics.correctedContentIfMismatched(content) else {
            throw HubClientError.invalidRequest("当前版本没有可安全修正的调用方式标记，请重新检查。")
        }
        let archive = try await Task.detached { try repairArchive(content) }.value
        try await check()
        let digest = HubDigest.sha256Hex(archive)
        var publication = try await store.publication(for: review)
        try await check()
        if publication == nil {
            publication = InvocationRepairPublication(service: review.service, accountID: review.accountID, assetID: review.assetID,
                baseHeadID: review.baseHeadID, archiveDigest: digest, finalizeKey: makeUUID().uuidString)
        }
        var pending = publication!
        guard pending.archiveDigest == digest else { throw HubClientError.invalidRequest("源包已变化，请重新检查修正。") }
        if let uploadID = pending.uploadID, pending.jobID == nil, pending.putConfirmed {
            let upload = try await client.uploadSession(id: uploadID)
            try await check()
            guard upload.id.raw == uploadID, upload.baseRevisionId?.raw == review.baseHeadID, upload.contentDigest.raw == digest else {
                throw HubClientError.decoding("上传状态与这次修正不一致")
            }
            if upload.state.raw == "expired" || upload.state.raw == "failed" { pending.terminalFailure = true }
        }
        if pending.terminalFailure {
            pending.uploadID = nil
            pending.jobID = nil
            pending.terminalFailure = false
            pending.putConfirmed = false
            pending.finalizeKey = makeUUID().uuidString
        }
        if pending.uploadID != nil && !pending.putConfirmed && pending.jobID == nil {
            pending.uploadID = nil
            pending.finalizeKey = makeUUID().uuidString
        }
        try await store.save(pending)
        try await check()
        if pending.revisionID == nil {
            if pending.jobID == nil {
                if pending.uploadID == nil {
                    let current = try await client.asset(id: review.assetID)
                    try await check()
                    guard current.headRevisionId?.raw == review.baseHeadID else { throw repairHeadConflict() }
                    let upload = try await client.createUpload(CreateUploadRequest(assetId: review.assetID, baseRevisionId: review.baseHeadID,
                        contentDigest: digest, byteLength: archive.count, fileCount: content.files.count, content: proposal), idempotencyKey: pending.finalizeKey)
                    try await check()
                    pending.uploadID = upload.upload.id.raw
                    try await store.save(pending)
                    try await check()
                    try await client.putUploadBytes(archive, to: upload.put.url)
                    try await check()
                    pending.putConfirmed = true
                    try await store.save(pending)
                    try await check()
                }
                let job = try await client.finalizeUpload(id: pending.uploadID!, idempotencyKey: pending.finalizeKey)
                try await check()
                pending.jobID = job.id.raw
                try await store.save(pending)
                try await check()
            }
            var completed = false
            for _ in 0..<120 {
                let job = try await client.job(id: pending.jobID!)
                try await check()
                guard job.id.raw == pending.jobID else { throw HubClientError.decoding("发布任务身份不一致") }
                if job.status.raw == "failed" {
                    pending.terminalFailure = true
                    try await store.save(pending)
                    try await check()
                    throw HubClientError.conflict(HubServerError(status: 409, code: "REPAIR_PUBLICATION_FAILED",
                        message: "修正版本未发布。Head 可能已变化，或源包校验失败；旧版本保留，请重新检查后重试。", details: nil))
                }
                if job.status.raw == "succeeded" { completed = true; break }
                try await sleep(.seconds(1))
                try await check()
            }
            guard completed else { throw HubClientError.transport("修正版本仍在校验，重试将继续同一次发布。") }
            var cursor: String?
            repeat {
                let page = try await client.listRevisions(assetId: review.assetID, query: PageQuery(cursor: cursor, limit: 100))
                try await check()
                pending.revisionID = page.items.first { revision in
                    guard revision.baseRevisionId?.raw == review.baseHeadID, revision.sourceObjectKey != nil,
                          case let .skill(value) = revision.content,
                          let encoded = try? JSONEncoder().encode(value),
                          let json = try? JSONDecoder().decode(JSONValue.self, from: encoded) else { return false }
                    return json == proposal
                }?.id.raw
                cursor = page.nextCursor?.raw
            } while pending.revisionID == nil && cursor != nil
            guard pending.revisionID != nil else {
                throw HubClientError.decoding("发布完成但尚无法确认修正版本；重试将继续核实，不会重复发布。")
            }
            try await store.save(pending)
            try await check()
        }
        let updated = try await client.asset(id: review.assetID)
        try await check()
        guard updated.headRevisionId?.raw == pending.revisionID else { throw repairHeadConflict() }
        if let deviceID {
            let intents = try await workflowStore.intents(service: review.service, accountID: review.accountID, deviceID: deviceID)
            try await check()
            if var intent = intents.first(where: { $0.assetID == review.assetID && $0.product == product && $0.projectPath == projectPath }) {
                intent.pinnedRevisionID = pending.revisionID!
                try await workflowStore.save(intent)
                try await check()
            }
        }
        return updated
    }

    @MainActor
    public static func reviewLegacy(intent: InstallationIntent, logicalRoot: String, client: any HostedInstallationClient,
                                    validate: () async throws -> Void, check: () async throws -> Void) async throws -> LegacySubscriptionReviewOutcome {
        let desired = try await client.desiredState(deviceId: intent.deviceID)
        try await check()
        try HostedInstallationEngine.validateNativeInstallationBinding(
            desired.bindings.first { $0.id.raw.lowercased() == intent.bindingID?.lowercased() }, intent: intent)
        let assets = try await conflictAssets(desired: desired, localInstanceID: intent.localInstanceID, scope: intent.scope,
            projectID: intent.projectID, client: client, validate: validate)
        try await check()
        let selection = LegacySkillSubscriptionConflict.Context(deviceID: intent.deviceID, localInstanceID: intent.localInstanceID,
            assetID: intent.assetID, currentBindingID: intent.bindingID, scope: intent.scope, projectID: intent.projectID,
            logicalRoot: logicalRoot, assetSlug: intent.slug)
        let review = try LegacySkillSubscriptionConflict.review(desired: desired, context: selection, assets: assets)
        return LegacySubscriptionReviewOutcome(review: review,
            conflicts: review.candidates.map { InstallationLegacySubscriptionConflict(bindingID: $0.bindingID, products: $0.products) },
            canUnsubscribe: review.canUnsubscribe, logicalRoot: logicalRoot)
    }

    /// Re-reads before every mutation. Completed removals are skipped; any other change stops.
    @MainActor
    public static func applyResolution(deviceID: String, localInstanceID: String, scope: String, projectID: String?,
                                       review: LegacySkillSubscriptionConflict.Review, client: any HostedInstallationClient,
                                       validate: () async throws -> Void, check: () async throws -> Void) async throws {
        var acknowledged = Set<String>()
        while true {
            let desired = try await client.desiredState(deviceId: deviceID)
            try await check()
            let assets = try await conflictAssets(desired: desired, localInstanceID: localInstanceID, scope: scope,
                projectID: projectID, client: client, validate: validate)
            try await check()
            let mutations = try LegacySkillSubscriptionConflict.mutations(review: review, desired: desired, assets: assets)
            guard let mutation = mutations.first else { return }
            guard acknowledged.insert(mutation.subscriptionID).inserted else {
                throw HubClientError.decoding("服务器尚未确认旧设置的变更，请稍后重新检查。")
            }
            let response = try await client.putSubscription(deviceId: mutation.deviceID, bindingId: mutation.bindingID,
                request: mutation.request, idempotencyKey: "legacy-resolution:" + review.fingerprint + ":" + mutation.subscriptionID)
            try await check()
            guard response.deviceId.raw.lowercased() == mutation.deviceID.lowercased(),
                  response.bindingId.raw.lowercased() == mutation.bindingID.lowercased(),
                  response.localInstanceIds.map({ $0.raw.lowercased() }).sorted() == mutation.request.localInstanceIds.map({ $0.lowercased() }).sorted(),
                  response.enabled == mutation.request.enabled, response.tombstonedAt == nil else {
                throw HubClientError.decoding("旧分发设置的保存结果不一致，请重新检查。")
            }
        }
    }

    /// The saved fingerprint must match the first re-read. Later mutations use that same review.
    @MainActor
    public static func resolveConfirmed(document: LegacySubscriptionDocument, client: any HostedInstallationClient,
                                        validate: () async throws -> Void, check: () async throws -> Void) async throws {
        guard document.schema == 1 else { throw HubClientError.invalidRequest("审阅文件版本无法识别，请重新检查安装。") }
        let desired = try await client.desiredState(deviceId: document.deviceID)
        try await check()
        let assets = try await conflictAssets(desired: desired, localInstanceID: document.localInstanceID, scope: document.scope,
            projectID: document.projectID, client: client, validate: validate)
        try await check()
        let review = try LegacySkillSubscriptionConflict.review(desired: desired, context: document.conflictContext(), assets: assets)
        guard review.fingerprint == document.fingerprint else { throw LegacySkillSubscriptionConflict.ReviewError.changedSinceReview }
        try await applyResolution(deviceID: document.deviceID, localInstanceID: document.localInstanceID, scope: document.scope,
            projectID: document.projectID, review: review, client: client, validate: validate, check: check)
    }

    @MainActor
    public static func conflictAssets(desired: DesiredState, localInstanceID: String, scope: String, projectID: String?,
                                      client: any HostedInstallationClient, validate: () async throws -> Void) async throws -> [Asset] {
        let active = Set(desired.subscriptions.filter { $0.enabled && $0.tombstonedAt == nil &&
            $0.localInstanceIds.contains { $0.raw.lowercased() == localInstanceID.lowercased() }
        }.map { $0.bindingId.raw })
        let ids = Set(desired.bindings.filter { active.contains($0.id.raw) && $0.enabled && $0.scope.raw == scope && $0.projectId?.raw == projectID }
            .map { $0.assetId.raw })
        var assets: [Asset] = []
        for id in ids.sorted() {
            do {
                let asset = try await client.asset(id: id)
                try await validate()
                if asset.id.raw == id { assets.append(asset) }
            } catch {
                try await validate()
            }
        }
        return assets
    }

    public static func writeDocument<T: Encodable>(_ value: T, directory: URL, name: String) throws -> URL {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try HostedLedger.createExclusive(directory: directory, name: name, data: try encoder.encode(value))
        return directory.appendingPathComponent(name)
    }

    public static func readDocument<T: Decodable>(_ type: T.Type, url: URL) throws -> T {
        let directory = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        let root = try ManagedDirectory(url: directory, create: false)
        guard let data = try root.read(name, limit: HostedLedger.byteLimit) else { throw ManagedInstallationError.missingTarget }
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw ManagedInstallationError.corruptState }
    }
}
