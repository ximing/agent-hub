import AgentHubContract
import AgentHubCore
import Foundation

struct InvocationRepairReview: Sendable {
    let service: String
    let accountID: String
    let assetID: String
    let baseHeadID: String
}

struct InvocationRepairPublication: Codable, Sendable {
    let service: String
    let accountID: String
    let assetID: String
    let baseHeadID: String
    let archiveDigest: String
    var finalizeKey: String
    var uploadID: String?
    var jobID: String?
    var revisionID: String?
    var terminalFailure = false
    var putConfirmed = false
}

/// Stores only mutation identity and progress. No package bytes, signed URLs or credentials.
actor InvocationRepairStore {
    private static let lock = NSLock()
    let directory: URL
    init(directory: URL) { self.directory = directory }
    private var file: URL { directory.appendingPathComponent("skill-invocation-repairs.json") }
    func publication(for review: InvocationRepairReview) throws -> InvocationRepairPublication? {
        try Self.lock.withLock { try load().first { $0.service == review.service && $0.accountID == review.accountID && $0.assetID == review.assetID && $0.baseHeadID == review.baseHeadID } }
    }
    func save(_ value: InvocationRepairPublication) throws {
        try Self.lock.withLock {
            var values = try load()
            values.removeAll { $0.service == value.service && $0.accountID == value.accountID && $0.assetID == value.assetID && $0.baseHeadID == value.baseHeadID }
            values.append(value)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(values).write(to: file, options: .atomic)
        }
    }
    private func load() throws -> [InvocationRepairPublication] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try JSONDecoder().decode([InvocationRepairPublication].self, from: Data(contentsOf: file))
    }
}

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
        guard var selected = asset.headRevisionId?.raw else { return false }
        let normalized = LocalInstallationStore.normalizeServiceURL(service)
        let repository = session.installationRepository ?? LocalInstallationRepository(store: LocalInstallationStore(directory: stateDirectory))
        var deviceID = session.thisDeviceID ?? resolvedDeviceID
        if deviceID == nil {
            deviceID = try await repository.deviceID(serviceURL: normalized, accountID: accountID, access: session.installationAccess)
            try check()
        }
        if let deviceID, !automaticUpdates {
            let intents = try await workflowStore.intents(service: normalized, accountID: accountID, deviceID: deviceID)
            try check()
            if let pinned = intents.first(where: { $0.assetID == asset.id.raw && $0.product == product &&
                $0.projectPath == projectDirectory?.standardizedFileURL.path && !$0.automaticUpdates }) {
                selected = pinned.pinnedRevisionID
            }
        }
        attemptedInstallationRevisionID = selected
        let revision = try await api.revision(assetId: asset.id.raw, revisionId: selected)
        try check()
        guard revision.id.raw == selected, revision.assetId.raw == asset.id.raw else {
            throw HubClientError.decoding("待安装版本身份不一致")
        }
        guard case let .skill(content) = revision.content,
              SkillInvocationSemantics.correctedContentIfMismatched(content) != nil else { return false }
        // An unavailable source cannot be advertised as a byte-preserving repair.
        do { _ = try await Task.detached { try Self.repairArchive(content) }.value }
        catch { try check(); return false }
        try check()
        invocationRepairReview = InvocationRepairReview(service: normalized, accountID: accountID,
            assetID: asset.id.raw, baseHeadID: selected)
        canRepairInvocation = true
        phase = .idle; failure = nil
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
            guard case let .skill(content) = revision.content,
                  SkillInvocationSemantics.correctedContentIfMismatched(content) != nil else { return }
            // All bytes must be available and verified before offering a byte-preserving repair.
            _ = try await Task.detached { try Self.repairArchive(content) }.value
            try validateRepair(api: api, epoch: epoch, generation: generation, accountID: account)
            guard installationAttemptID == attempt, !isBusy else { return }
            invocationRepairReview = InvocationRepairReview(service: LocalInstallationStore.normalizeServiceURL(service), accountID: account, assetID: assetID, baseHeadID: head)
            canRepairInvocation = true
        } catch { /* The original installation failure remains the visible result. */ }
    }

    static func hasInvocationDiagnostic(_ error: Error) -> Bool {
        semanticDiagnostics(error).contains { $0.semantic == "invocation:userOnly" && $0.requiredSemantics.invocation.raw == "userOnly" }
    }

    static func semanticDiagnostics(_ error: Error) -> [SemanticGapDiagnostic] {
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

    static func semanticGapMessage(_ error: Error) -> String {
        let products = ["claude":"Claude Code", "codex":"Codex", "grok":"Grok", "antigravity":"Antigravity"]
        let requirements = ["invocation:userOnly":"仅用户调用", "toolAuthorization":"工具授权", "subAgent":"子 Agent", "dynamicPreprocess":"动态预处理", "reader":"读取规则"]
        let reasons = Set(semanticDiagnostics(error).map { diagnostic in
            "\(products[diagnostic.reader] ?? "未知 Agent")：\(requirements[diagnostic.semantic] ?? "所需语义")"
        }).sorted()
        return "尚无充分证据确认目标 Agent 能保留资产要求（" + (reasons.isEmpty ? "调用或执行约束" : reasons.joined(separator:"；")) + "）。本机文件未改变。请检查资产要求与原生标记；其他约束仍须通过校验。"
    }

    nonisolated static func repairArchive(_ content: SkillContent) throws -> Data {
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
        phase = .preparing; failure = nil; status = "正在保存调用方式修正，源文件保持原样"
        func check() throws { try validateRepair(api: api, epoch: epoch, generation: generation, accountID: review.accountID) }
        do {
            let original = try await api.revision(assetId: review.assetID, revisionId: review.baseHeadID); try check()
            guard case let .skill(content) = original.content,
                  let proposal = SkillInvocationSemantics.correctedContentIfMismatched(content) else {
                throw HubClientError.invalidRequest("当前版本没有可安全修正的调用方式标记，请重新检查。")
            }
            let archive = try await Task.detached { try Self.repairArchive(content) }.value; try check()
            let digest = HubDigest.sha256Hex(archive)
            var publication = try await invocationRepairStore.publication(for: review); try check()
            if publication == nil {
                publication = InvocationRepairPublication(service: review.service, accountID: review.accountID,
                    assetID: review.assetID, baseHeadID: review.baseHeadID, archiveDigest: digest,
                    finalizeKey: session.runtime.makeUUID().uuidString)
            }
            var pending = publication!
            guard pending.archiveDigest == digest else { throw HubClientError.invalidRequest("源包已变化，请重新检查修正。") }
            if let uploadID = pending.uploadID, pending.jobID == nil, pending.putConfirmed {
                let upload = try await api.uploadSession(id:uploadID); try check()
                guard upload.id.raw == uploadID, upload.baseRevisionId?.raw == review.baseHeadID,
                      upload.contentDigest.raw == digest else { throw HubClientError.decoding("上传状态与这次修正不一致") }
                // Expiry/failure is authoritative server state. A validating or published
                // session may represent an unknown finalize result and must be replayed.
                if upload.state.raw == "expired" || upload.state.raw == "failed" { pending.terminalFailure = true }
            }
            if pending.terminalFailure {
                pending.uploadID = nil; pending.jobID = nil; pending.terminalFailure = false; pending.putConfirmed = false
                pending.finalizeKey = session.runtime.makeUUID().uuidString
            }
            if pending.uploadID != nil && !pending.putConfirmed && pending.jobID == nil {
                // A PUT was never confirmed and finalize was never admitted. A fresh
                // open upload is safe; the abandoned staging session cannot publish.
                pending.uploadID = nil; pending.finalizeKey = session.runtime.makeUUID().uuidString
            }
            try await invocationRepairStore.save(pending); try check()
            if pending.revisionID == nil {
                if pending.jobID == nil {
                    if pending.uploadID == nil {
                        let current = try await api.asset(id: review.assetID); try check()
                        guard current.headRevisionId?.raw == review.baseHeadID else { throw Self.repairHeadConflict() }
                        let upload = try await api.createUpload(CreateUploadRequest(assetId: review.assetID,
                            baseRevisionId: review.baseHeadID, contentDigest: digest, byteLength: archive.count,
                            fileCount: content.files.count, content: proposal), idempotencyKey: pending.finalizeKey)
                        try check()
                        pending.uploadID = upload.upload.id.raw
                        try await invocationRepairStore.save(pending); try check()
                        try await api.putUploadBytes(archive, to: upload.put.url); try check()
                        pending.putConfirmed = true
                        try await invocationRepairStore.save(pending); try check()
                    }
                    let job = try await api.finalizeUpload(id: pending.uploadID!, idempotencyKey: pending.finalizeKey); try check()
                    pending.jobID = job.id.raw
                    try await invocationRepairStore.save(pending); try check()
                }
                var completed = false
                for _ in 0..<120 {
                    let job = try await api.job(id: pending.jobID!); try check()
                    guard job.id.raw == pending.jobID else { throw HubClientError.decoding("发布任务身份不一致") }
                    if job.status.raw == "failed" {
                        pending.terminalFailure = true
                        try await invocationRepairStore.save(pending); try check()
                        throw HubClientError.conflict(HubServerError(status: 409, code: "REPAIR_PUBLICATION_FAILED",
                            message: "修正版本未发布。Head 可能已变化，或源包校验失败；旧版本保留，请重新检查后重试。", details: nil))
                    }
                    if job.status.raw == "succeeded" { completed = true; break }
                    try await session.runtime.sleep(.seconds(1)); try check()
                }
                guard completed else { throw HubClientError.transport("修正版本仍在校验，重试将继续同一次发布。") }
                // Find this immutable CAS publication even when a later author advanced Head.
                var cursor: String?
                repeat {
                    let page = try await api.listRevisions(assetId: review.assetID, query: PageQuery(cursor: cursor, limit: 100)); try check()
                    pending.revisionID = page.items.first { revision in
                        guard revision.baseRevisionId?.raw == review.baseHeadID, revision.sourceObjectKey != nil,
                              case let .skill(value) = revision.content,
                              let encoded = try? JSONEncoder().encode(value),
                              let json = try? JSONDecoder().decode(JSONValue.self, from: encoded) else { return false }
                        return json == proposal
                    }?.id.raw
                    cursor = page.nextCursor?.raw
                } while pending.revisionID == nil && cursor != nil
                guard pending.revisionID != nil else { throw HubClientError.decoding("发布完成但尚无法确认修正版本；重试将继续核实，不会重复发布。") }
                try await invocationRepairStore.save(pending); try check()
            }
            let updated = try await api.asset(id: review.assetID); try check()
            guard updated.headRevisionId?.raw == pending.revisionID else { throw Self.repairHeadConflict() }
            // Explicit repair also changes this selected pinned intent, never other devices.
            if let deviceID = session.thisDeviceID ?? resolvedDeviceID {
                let intents = try await workflowStore.intents(service: review.service, accountID: review.accountID, deviceID: deviceID); try check()
                if var intent = intents.first(where: { $0.assetID == review.assetID && $0.product == product && $0.projectPath == projectDirectory?.standardizedFileURL.path }) {
                    intent.pinnedRevisionID = pending.revisionID!
                    try await workflowStore.save(intent); try check()
                }
            }
            canRepairInvocation = false; invocationRepairReview = nil; phase = .idle
            await install(asset: updated, product: product, projectDirectory: projectDirectory, automaticUpdates: automaticUpdates, replacePolicy: replacePolicy)
            await resumePendingAgentInstalls(asset: updated)
        } catch {
            guard session.sessionEpoch == epoch, operationGeneration == generation else { return }
            presentInstallationFailure(error)
        }
    }

    static func repairHeadConflict() -> HubClientError {
        .conflict(HubServerError(status: 409, code: "CONFLICT", message: "审阅后资产 Head 已变化，未覆盖新版本。请重新检查安装。", details: nil))
    }
}
