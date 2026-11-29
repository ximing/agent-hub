import AgentHubContract
import AgentHubCore
import Foundation
import Observation

public enum InstallationLocalState: String, Sendable { case present, modified, missing, unreadable, unknown }

public enum InstallationPhase: String, Sendable {
    case idle, preparing, compiling, downloading, installing, installed, waitingForNetwork, conflict, failed
}

/// Product workflow: selecting an asset and a native target is the entire user input.
/// Only a committed Core installation record can enter `records` or report installed.
@MainActor @Observable
public final class InstallationModel {
    static let nativeSkillEntry = "native-skill-directory"
    public internal(set) var records: [ManagedInstallationRecord] = []
    public internal(set) var phase: InstallationPhase = .idle
    public internal(set) var status = ""
    public internal(set) var failure: PresentedFailure?
    public internal(set) var semanticGapDiagnostics: [SemanticGapDiagnostic] = []
    public internal(set) var legacySubscriptionConflicts: [InstallationLegacySubscriptionConflict] = []
    public internal(set) var canResolveLegacySubscriptions = false
    var legacySubscriptionReview: InstallationSubscriptionConflictReview?
    public internal(set) var canRepairInvocation = false
    var invocationRepairReview: InvocationRepairReview?
    var attemptedInstallationRevisionID: String?
    var installationAttemptID = UUID()
    var pendingAgentInstall: PendingAgentInstallBatch?
    /// The agent waiting for invocation repair or legacy-subscription confirmation.
    public var installConfirmationProduct: LocalAgentProduct? { pendingAgentInstall?.pausedProduct }
    let invocationRepairStore: InvocationRepairStore
    public internal(set) var localStates: [String: InstallationLocalState] = [:]
    public var installedCount: Int { records.filter { localStates[$0.id] == .present }.count }
    public internal(set) var recordStatuses: [String: String] = [:]
    public var onInstallationChanged: (@MainActor () -> Void)?
    public var isBusy: Bool { isChecking || [.preparing, .compiling, .downloading, .installing].contains(phase) }

    let session: SessionModel
    let stateDirectory: URL
    let homeDirectory: URL
    let workflowStore: InstallationWorkflowStore
    let managedStore: ManagedInstallationStore
    let installer: ManagedAssetInstaller
    let artifactTransport: any BoundedHTTPTransport
    private var recordReadID = 0
    private var isChecking = false
    @ObservationIgnored var installationWriteAccess = LocalInstallationAccess()
    var resolvedDeviceID: String?
    private var generation = 0
    var operationGeneration: Int { generation }

    public init(session: SessionModel, stateDirectory: URL? = nil,
                homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
                artifactTransport: (any BoundedHTTPTransport)? = nil) {
        let directory = stateDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AgentHub/managed-installations", isDirectory: true)
        self.session = session; self.stateDirectory = directory; self.homeDirectory = homeDirectory
        workflowStore = InstallationWorkflowStore(directory: directory)
        invocationRepairStore = InvocationRepairStore(directory: directory)
        managedStore = ManagedInstallationStore(directory: directory)
        installer = ManagedAssetInstaller(stateDirectory: directory)
        self.artifactTransport = artifactTransport ?? NetworkSessionFactory.makeBoundedTransport(purpose: .artifact)
    }

    public func canManage(record: ManagedInstallationRecord) -> Bool {
        session.authenticated && record.identity.accountID == session.accountID &&
        record.identity.serviceURL == session.rememberedServiceURL.map(LocalInstallationStore.normalizeServiceURL) &&
        record.identity.deviceID == (session.thisDeviceID ?? resolvedDeviceID)
    }

    public func cancelReadsOrOperations() {
        installationWriteAccess.invalidate(); installationWriteAccess = LocalInstallationAccess()
        generation += 1
        clearLegacySubscriptionConflict()
        canRepairInvocation = false; invocationRepairReview = nil; semanticGapDiagnostics = []
        pendingAgentInstall = nil
        isChecking = false
        if isBusy { phase = .idle; status = "操作已取消；已提交的安装结果将在重新读取后确认。" }
    }
    public func invalidateAccountScope() {
        cancelReadsOrOperations(); records = []; recordStatuses = [:]; localStates = [:]
        phase = .idle; status = ""; failure = nil; resolvedDeviceID = nil
    }

    public func refreshRecords() async {
        recordReadID += 1
        let readID = recordReadID
        let epoch = session.sessionEpoch, revision = generation
        do {
            let values = try await managedStore.records().filter { $0.externalPluginID == nil }
            guard session.sessionEpoch == epoch, generation == revision, recordReadID == readID else { return }
            records = values
            await verifyLocalRecords(values, epoch: epoch, revision: revision, readID: readID)
        } catch {
            guard session.sessionEpoch == epoch, generation == revision, recordReadID == readID else { return }
            localStates = Dictionary(uniqueKeysWithValues: records.map { ($0.id, .unknown) })
            failure = PresentedFailure(code: "LOCAL_RECORD_UNAVAILABLE", message: "无法读取此 Mac 的安装记录。请保留恢复资料并重试。", status: nil)
        }
    }

    public func install(asset: Asset, product: LocalAgentProduct, projectDirectory: URL? = nil,
                        automaticUpdates: Bool = true) async {
        guard !isBusy else { return }
        guard case .known(.skill) = asset.kind else {
            phase = .failed
            failure = PresentedFailure(code: "UNSUPPORTED", message: "当前正式安装支持 Skill。这个类型尚没有已验证的原生安装能力。", status: nil)
            return
        }
        guard let api = session.api, let accountID = session.accountID,
              let service = session.rememberedServiceURL else {
            phase = .failed; failure = PresentedFailure(code: "MISSING_CREDENTIAL", message: "请先登录后安装。", status: nil); return
        }
        let epoch = session.sessionEpoch, revision = generation
        installationAttemptID = UUID()
        let attempt = installationAttemptID
        clearLegacySubscriptionConflict()
        phase = .preparing; status = "正在准备安装"; failure = nil
        canRepairInvocation = false; invocationRepairReview = nil; semanticGapDiagnostics = []
        do {
            let authorization = try ManagedInstallationAuthorization(home: homeDirectory, product: product, projectDirectory: projectDirectory)
            try await requireServerCapability(api: api, product: product, scope: projectDirectory == nil ? "user" : "project", logicalRoot: authorization.logicalRoot)
            guard session.sessionEpoch == epoch, generation == revision, session.api === api else { throw CancellationError() }
            let currentAsset = try await api.asset(id: asset.id.raw)
            try validateRepair(api: api, epoch: epoch, generation: revision, accountID: accountID)
            guard installationAttemptID == attempt else { throw CancellationError() }
            if try await reviewInvocationBeforeInstallation(asset: currentAsset, product: product,
                projectDirectory: projectDirectory, automaticUpdates: automaticUpdates, api: api,
                service: service, accountID: accountID, epoch: epoch, generation: revision, attempt: attempt) { return }
            let context = try await installationContext(api: api, service: service, accountID: accountID, epoch: epoch, generation: revision)
            try validate(context)
            var intent = try await intentFor(asset: currentAsset, product: product, projectDirectory: projectDirectory,
                automaticUpdates: automaticUpdates, context: context)
            try validate(context)
            attemptedInstallationRevisionID = intent.automaticUpdates ? currentAsset.headRevisionId?.raw : intent.pinnedRevisionID
            try await perform(intent: &intent, asset: currentAsset, context: context)
        } catch {
            guard session.sessionEpoch == epoch, generation == revision else { return }
            presentInstallationFailure(error)
            await reviewInvocationFailure(error, assetID: asset.id.raw, api: api, epoch: epoch, generation: revision, attempt: attempt)
        }
    }

    public func checkForUpdates() async {
        guard !isBusy, session.phase == .ready, let api = session.api,
              let accountID = session.accountID, let service = session.rememberedServiceURL else { return }
        let epoch = session.sessionEpoch, revision = generation
        isChecking = true
        defer { if generation == revision { isChecking = false } }
        await refreshRecords()
        guard session.sessionEpoch == epoch, generation == revision else { return }
        guard let deviceID = session.thisDeviceID ?? resolvedDeviceID else { return }
        let identity = ManagedInstallationIdentity(serviceURL: service, accountID: accountID, deviceID: deviceID)
        do {
            let needsRecovery = try await managedStore.hasPendingRecovery(identity: identity)
            guard session.sessionEpoch == epoch, generation == revision else { return }
            guard needsRecovery || records.contains(where: { $0.identity == identity }) else { return }
            let context = try await installationContext(api: api, service: service, accountID: accountID, epoch: epoch, generation: revision)
            try validate(context)
            var pending = try await workflowStore.intents(service: context.identity.serviceURL, accountID: accountID, deviceID: context.identity.deviceID)
            try validate(context)
            if needsRecovery {
                // Only finish a previously admitted atomic commit. Core abandons pre-commit stages.
                for intent in pending {
                    let authority = try ManagedInstallationAuthorization(home: intent.homePath.map { URL(fileURLWithPath: $0) } ?? homeDirectory,
                        product: intent.product, projectDirectory: intent.projectPath.map { URL(fileURLWithPath: $0) },
                        configurationRoot: intent.configurationPath.map { URL(fileURLWithPath: $0) })
                    _ = try await installer.recover(identity: context.identity, authorization: authority, access: installationWriteAccess)
                    try validate(context)
                }
                await refreshRecords(); try validate(context)
            }
            // Core commits its record before returning. Recover the receipt even if the app
            // stopped between that commit and the workflow metadata save.
            for record in records where record.identity == context.identity && record.receiptPending {
                if let index = pending.firstIndex(where: { $0.bindingID == record.bindingID && $0.assetID == record.assetID && $0.product == record.product && $0.projectPath == record.projectDirectory?.path }),
                   pending[index].pendingReceipt == nil {
                    pending[index].installationID = record.id
                    pending[index].pendingReceipt = InstallationPendingReceipt(id: session.runtime.makeUUID().uuidString,
                        planID: record.planID, operationID: record.operationID, attemptID: record.attemptID,
                        groupID: record.targetGroupID, ownerSetDigest: record.ownerSetDigest,
                        outputDigest: record.outputDigest, appliedAt: ISO8601DateFormatter().string(from: session.runtime.now()),
                        fileHashes: record.fileHashes, logicalRoot: record.logicalRoot, slug: record.slug)
                    try await workflowStore.save(pending[index]); try validate(context)
                }
            }
            for var intent in pending where intent.pendingReceipt != nil {
                do { try await deliverReceipt(intent: &intent, context: context) }
                catch { try validate(context); recordStatuses[intent.installationID ?? intent.id] = "安装已保存，等待确认结果" }
            }
            for record in records where record.automaticUpdates && record.identity == context.identity {
                try validate(context)
                guard localStates[record.id] == .present else { continue }
                do {
                    let asset = try await api.asset(id: record.assetID)
                    try validate(context)
                    guard let head = asset.headRevisionId?.raw, head != record.revisionID else { continue }
                    phase = .preparing; status = "正在更新 \(record.assetName)"
                    var intent = try await intentFor(asset: asset, product: record.product,
                        projectDirectory: record.projectDirectory, automaticUpdates: true, context: context)
                    intent.installationID = record.id
                    intent.homePath = record.homeDirectory.path
                    intent.configurationPath = record.configurationRoot.path
                    try await perform(intent: &intent, asset: asset, context: context)
                    try validate(context)
                    recordStatuses[record.id] = "已更新"
                } catch {
                    try validate(context)
                    let presented = installationFailure(error)
                    recordStatuses[record.id] = presented.code == "EXTERNAL_WRITE_CONFLICT" || presented.code == "CONFLICT"
                        ? "本机有修改，未覆盖" : "等待更新：\(installationMessage(error))"
                    phase = .idle
                }
            }
        } catch {
            guard session.sessionEpoch == epoch, generation == revision else { return }
            if !HubFailureMap.isCancellation(error) { status = "自动更新等待连接恢复" }
        }
    }

    public func runAutomaticUpdates() async {
        await refreshRecords()
        while !Task.isCancelled {
            await checkForUpdates()
            do { try await session.runtime.sleep(.seconds(30)) } catch { return }
        }
    }

    public func setAutomaticUpdates(recordID: String, enabled: Bool) async {
        guard !isBusy, let record = records.first(where: { $0.id == recordID }), canManage(record: record),
              let api = session.api, let accountID = session.accountID, let service = session.rememberedServiceURL else { return }
        let epoch = session.sessionEpoch, revision = generation
        phase = .preparing; failure = nil
        do {
            let context = try await installationContext(api: api, service: service, accountID: accountID, epoch: epoch, generation: revision)
            try validate(context)
            guard let bindingID = record.bindingID else { throw HubClientError.invalidRequest("安装记录缺少更新关系，请重新选择安装目标。") }
            let binding = try await api.binding(id: bindingID)
            try validate(context)
            let selector = RevisionSelectorBody(kind: enabled ? "followLatest" : "pinned", revisionId: enabled ? nil : record.revisionID)
            if binding.revisionSelector.kind.raw != selector.kind || binding.revisionSelector.revisionId?.raw != selector.revisionId {
                _ = try await api.patchBinding(id: bindingID, request: PatchBindingRequest(baseGeneration: binding.generation.raw,
                    revisionSelector: selector), idempotencyKey: nil)
                try validate(context)
            }
            try await managedStore.setAutomaticUpdates(id: recordID, identity: context.identity, enabled: enabled)
            try validate(context)
            let values = try await workflowStore.intents(service: context.identity.serviceURL, accountID: accountID, deviceID: context.identity.deviceID)
            try validate(context)
            if var intent = values.first(where: { $0.installationID == recordID }) {
                intent.automaticUpdates = enabled; intent.pinnedRevisionID = record.revisionID
                try await workflowStore.save(intent); try validate(context)
            }
            phase = .idle; await refreshRecords()
        } catch {
            guard session.sessionEpoch == epoch, generation == revision else { return }
            presentInstallationFailure(error)
        }
    }

    func verifyLocalRecords(_ values: [ManagedInstallationRecord], epoch: UInt64, revision: Int, readID: Int) async {
        var states: [String: InstallationLocalState] = [:]
        for record in values {
            let state = await installer.status(record: record)
            switch state {
            case .intact: states[record.id] = .present
            case .modified: states[record.id] = .modified
            case .missing: states[record.id] = .missing
            case .unreadable: states[record.id] = .unreadable
            }
            guard session.sessionEpoch == epoch, generation == revision, recordReadID == readID else { return }
        }
        localStates = states
        for (id, state) in states where state != .present {
            recordStatuses[id] = state == .modified ? "本机有修改，未覆盖" : state == .missing ? "文件已缺失" : "暂时无法读取本机文件"
        }
    }

    func presentInstallationFailure(_ error: Error) {
        if HubFailureMap.isCancellation(error) { phase = .idle; return }
        let presented = installationFailure(error)
        semanticGapDiagnostics = Self.semanticDiagnostics(error)
        if ["EXTERNAL_WRITE_CONFLICT", "TARGET_EXISTS", "CONFLICT", "LOCAL_MODIFICATION"].contains(presented.code) { phase = .conflict }
        else if presented.code == "TRANSPORT" { phase = .waitingForNetwork }
        else { phase = .failed }
        failure = PresentedFailure(code: presented.code, message: installationMessage(error), status: presented.status)
        status = failure?.message ?? "安装未完成"
    }

    func installationFailure(_ error: Error) -> PresentedFailure {
        guard let local = error as? ManagedInstallationError else { return HubFailureMap.present(error) }
        let code: String
        switch local {
        case .modifiedTarget: code = "EXTERNAL_WRITE_CONFLICT"
        case .unownedTarget: code = "TARGET_EXISTS"
        case .ownershipMismatch: code = "OWNERSHIP_MISMATCH"
        case .missingTarget: code = "LOCAL_FILE_MISSING"
        case .busy: code = "BUSY"
        case .recoveryRequired: code = "RECOVERY_REQUIRED"
        default: code = "PRECONDITION_FAILED"
        }
        return PresentedFailure(code: code, message: local.localizedDescription, status: nil)
    }

    func installationMessage(_ error: Error) -> String {
        if let local = error as? ManagedInstallationError {
            if local == .unownedTarget { return "该入口已有文件或共享安装，未接管或覆盖。可在“已安装”查看位置和读取关系。" }
            return local.localizedDescription
        }
        let presented = HubFailureMap.present(error)
        if presented.code == "TRANSPORT" { return "连接暂不可用；已安装版本保留，联网后重试。" }
        if (presented.status == 404 && presented.message.lowercased().contains("route")) || presented.status == 405 || presented.status == 501 { return "服务器尚不支持完整安装，请升级服务端后重试。" }
        if presented.code == "TARGET_PATH_CONFLICT" { return "这台 Mac 的云端分发设置要求不同的版本或调用限制。本机文件未改变，请确认是否停用当前范围的旧设置后继续安装。" }
        if presented.code == "CROSS_READER_SEMANTIC_GAP" { return Self.semanticGapMessage(error) }
        if presented.code == "PENDING_COMPILATION" { return "安装包尚在编译；已有版本保留，稍后自动重试。" }
        return presented.message
    }
}
