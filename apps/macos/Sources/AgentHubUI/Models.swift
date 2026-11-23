import AgentHubContract
import AgentHubCore
import CryptoKit
import Foundation

public enum HubFocusTarget: Equatable, Sendable {
    case displayName
    case search
    case promptTitle
    case promptBody
    case variableValue
    case revisionList
    case binding
    case deploy
}

public enum SessionPhase: Equatable, Sendable {
    case signedOut
    case loading
    case ready
    case failed
}

@MainActor
@Observable
public final class SessionModel {
    public var displayName = "agent-hub"
    public private(set) var phase: SessionPhase = .signedOut
    public private(set) var authenticated = false
    public private(set) var failure: PresentedFailure?
    public private(set) var accountName: String?
    public private(set) var devices: [Device] = []
    public private(set) var lastLoginDisplayName: String?
    public private(set) var lastLoginFieldNames: [String] = []
    public private(set) var api: (any HubAPI)?

    private let makeClient: @MainActor (String?) -> any HubAPI

    public init(makeClient: @escaping @MainActor (String?) -> any HubAPI) {
        self.makeClient = makeClient
    }

    public var presentsSuccess: Bool {
        phase == .ready && authenticated
    }

    /// Password is a parameter only. It is not stored on the model.
    public func signIn(displayName: String, password: String) async {
        phase = .loading
        failure = nil
        authenticated = false
        api = nil
        accountName = nil
        devices = []
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !password.isEmpty else {
            phase = .failed
            failure = PresentedFailure(
                code: "INVALID_REQUEST",
                message: password.isEmpty ? "环境变量 AGENT_HUB_PASSWORD 未设置。" : "显示名不能为空。",
                status: nil
            )
            return
        }
        let request = LoginRequest(displayName: trimmedName, password: password)
        recordLoginFields(request)
        do {
            let anonymous = makeClient(nil)
            let loggedIn = try await anonymous.login(request)
            let session = makeClient(loggedIn.token)
            let issued = try await session.issueAccessToken(
                IssueAccessTokenBody(deviceId: nil, label: "agent-hub-macos"),
                idempotencyKey: Self.idempotencyKey()
            )
            let pat = makeClient(issued.token)
            let profile = try await pat.me()
            api = pat
            accountName = profile.account.displayName
            devices = profile.devices
            authenticated = true
            phase = .ready
        } catch {
            api = nil
            authenticated = false
            phase = .failed
            failure = HubFailureMap.present(error)
        }
    }

    private func recordLoginFields(_ request: LoginRequest) {
        lastLoginDisplayName = request.displayName
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(request),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            lastLoginFieldNames = []
            return
        }
        lastLoginFieldNames = object.keys.sorted()
    }

    static func idempotencyKey() -> String {
        UUID().uuidString
    }
}

public enum BrowserPhase: Equatable, Sendable {
    case idle
    case loading
    case empty
    case ready
    case failed
}

@MainActor
@Observable
public final class AssetBrowserModel {
    public var kind: AssetKind = .prompt
    public var query = ""
    public var selectedID: String?
    public private(set) var assets: [Asset] = []
    public private(set) var nextCursor: String?
    public private(set) var phase: BrowserPhase = .idle
    public private(set) var failure: PresentedFailure?
    public private(set) var lastQuery: AssetListQuery?

    private let session: SessionModel

    public init(session: SessionModel) {
        self.session = session
    }

    /// Non-empty 200 only. An empty page and any error, including 401, are not success.
    public var presentsSuccess: Bool {
        phase == .ready && !assets.isEmpty && failure == nil
    }

    public func load() async {
        await fetch(cursor: nil, appending: false)
    }

    public func loadMore() async {
        guard let nextCursor else { return }
        await fetch(cursor: nextCursor, appending: true)
    }

    private func fetch(cursor: String?, appending: Bool) async {
        if !appending {
            phase = .loading
            assets = []
            nextCursor = nil
        }
        failure = nil
        guard let api = session.api else {
            assets = []
            phase = .failed
            failure = PresentedFailure(code: "MISSING_CREDENTIAL", message: "未登录。", status: nil)
            return
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let listQuery = AssetListQuery(
            kind: kind.rawValue,
            q: trimmed.isEmpty ? nil : trimmed,
            cursor: cursor
        )
        lastQuery = listQuery
        do {
            let page = try await api.listAssets(listQuery)
            if appending {
                assets.append(contentsOf: page.items)
            } else {
                assets = page.items
            }
            nextCursor = page.nextCursor?.raw
            phase = assets.isEmpty ? .empty : .ready
            if let selectedID, !assets.contains(where: { $0.id.raw == selectedID }) {
                self.selectedID = nil
            }
        } catch {
            if !appending {
                assets = []
            }
            nextCursor = appending ? nextCursor : nil
            phase = .failed
            failure = HubFailureMap.present(error)
        }
    }
}

public struct PromptCreateOutcome: Sendable {
    public var assetID: String?
    public var revision: Revision?
    public var failure: PresentedFailure?

    public init(assetID: String?, revision: Revision?, failure: PresentedFailure?) {
        self.assetID = assetID
        self.revision = revision
        self.failure = failure
    }
}

@MainActor
@Observable
public final class PromptDraftModel {
    public var title = ""
    public var slug = ""
    public var slugTouched = false
    public var summary = ""
    public var body = "Review {{topic}}"
    public var variables: [VariableDraft] = [
        VariableDraft(name: "topic", value: "", required: true, detail: nil, manual: false),
    ]
    public var manualName = ""
    public private(set) var assetID: String?
    public private(set) var revisionSaved = false
    public private(set) var failure: PresentedFailure?
    public private(set) var copyText: String?
    public private(set) var copyCount = 0
    public private(set) var copyBlocked: [String] = []

    private let session: SessionModel

    public init(session: SessionModel) {
        self.session = session
    }

    /// True only after the server returns a revision. Asset-only create is not a saved prompt body.
    public var presentsSuccess: Bool { revisionSaved && failure == nil }

    public func applyTitle(_ title: String) {
        self.title = title
        if !slugTouched {
            slug = PromptText.slugify(title)
        }
    }

    public func syncVariablesFromBody() {
        let found = PromptText.names(in: body)
        var next: [VariableDraft] = []
        for name in found {
            if let existing = variables.first(where: { $0.name == name }) {
                next.append(existing)
            } else {
                next.append(VariableDraft(name: name, value: "", required: true, detail: nil, manual: false))
            }
        }
        for extra in variables where extra.manual && !found.contains(extra.name) {
            next.append(extra)
        }
        variables = next
    }

    public func addManualVariable() {
        let name = manualName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard PromptText.isVariableName(name), !variables.contains(where: { $0.name == name }) else {
            failure = PresentedFailure(code: "INVALID_REQUEST", message: "变量名必须是字母、数字或下划线，且不能重复。", status: nil)
            return
        }
        variables.append(VariableDraft(name: name, value: "", required: false, detail: nil, manual: true))
        manualName = ""
        failure = nil
    }

    public func updateValue(name: String, value: String) {
        guard let index = variables.firstIndex(where: { $0.name == name }) else { return }
        variables[index].value = value
    }

    public func render() -> PromptRenderResult {
        PromptText.render(body: body, variables: variables)
    }

    public func requestCopy() {
        let rendered = render()
        copyBlocked = rendered.missingRequired
        guard rendered.missingRequired.isEmpty else {
            copyText = nil
            failure = PresentedFailure(
                code: "INVALID_REQUEST",
                message: "还有必填变量未填写：\(rendered.missingRequired.joined(separator: ", "))",
                status: nil
            )
            return
        }
        copyText = rendered.text
        copyCount += 1
        failure = nil
    }

    public func create() async -> PromptCreateOutcome {
        revisionSaved = false
        assetID = nil
        failure = nil
        syncVariablesFromBody()
        guard let api = session.api else {
            let failure = PresentedFailure(code: "MISSING_CREDENTIAL", message: "未登录。", status: nil)
            self.failure = failure
            return PromptCreateOutcome(assetID: nil, revision: nil, failure: failure)
        }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSlug = slug.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedTitle.isEmpty || trimmedBody.isEmpty || !PromptText.isSlug(trimmedSlug) {
            let failure = PresentedFailure(
                code: "INVALID_REQUEST",
                message: "需要标题、合法 slug（小写字母、数字和短横线）和非空正文。",
                status: nil
            )
            self.failure = failure
            return PromptCreateOutcome(assetID: nil, revision: nil, failure: failure)
        }
        if variables.contains(where: { !PromptText.isVariableName($0.name) }) {
            let failure = PresentedFailure(code: "INVALID_REQUEST", message: "变量名不合法。", status: nil)
            self.failure = failure
            return PromptCreateOutcome(assetID: nil, revision: nil, failure: failure)
        }
        let description = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let asset = try await api.createAsset(
                CreateAssetRequest(
                    kind: AssetKind.prompt.rawValue,
                    slug: trimmedSlug,
                    title: trimmedTitle,
                    description: description.isEmpty ? nil : description,
                    tags: ["prompt"],
                    favorite: false,
                    source: nil
                ),
                idempotencyKey: SessionModel.idempotencyKey()
            )
            assetID = asset.id.raw
            let content = Self.promptContent(
                description: description.isEmpty ? nil : description,
                body: trimmedBody,
                variables: variables
            )
            let revision = try await api.createRevision(
                assetId: asset.id.raw,
                request: CreateRevisionRequest(
                    baseRevisionId: asset.headRevisionId?.raw,
                    content: content
                ),
                idempotencyKey: SessionModel.idempotencyKey()
            )
            revisionSaved = true
            return PromptCreateOutcome(assetID: asset.id.raw, revision: revision, failure: nil)
        } catch {
            let presented = HubFailureMap.present(error)
            failure = presented
            revisionSaved = false
            return PromptCreateOutcome(assetID: assetID, revision: nil, failure: presented)
        }
    }

    static func promptContent(description: String?, body: String, variables: [VariableDraft]) -> JSONValue {
        let variableValues = variables.map { variable -> JSONValue in
            .object([
                "name": .string(variable.name),
                "description": variable.detail.map(JSONValue.string) ?? .null,
                "required": .bool(variable.required),
            ])
        }
        return .object([
            "kind": .string("prompt"),
            "description": description.map(JSONValue.string) ?? .null,
            "body": .string(body),
            "variables": .array(variableValues),
        ])
    }

    static func digest(of content: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(content)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

@MainActor
@Observable
public final class RevisionListModel {
    public private(set) var opened = false
    public private(set) var assetID: String?
    public private(set) var revisions: [Revision] = []
    public let unavailableReason = HubClientGap.revisionList

    /// The list endpoint is not available, so opening it is never a successful fetch.
    public var presentsSuccess: Bool { false }

    public init() {}

    public var visible: [Revision] {
        guard let assetID else { return revisions }
        return revisions.filter { $0.assetId.raw == assetID }
    }

    public func open(assetID: String?) {
        opened = true
        self.assetID = assetID
    }

    public func record(_ revision: Revision) {
        revisions.removeAll { $0.id.raw == revision.id.raw }
        revisions.append(revision)
        if assetID == nil {
            assetID = revision.assetId.raw
        }
    }
}

@MainActor
@Observable
public final class BindingModel {
    public var scope = "project"
    public var projectID = ""
    public var product = "claude"
    public var nativeEntry = "prompt-copy"
    public private(set) var accepted = false
    public private(set) var bindingID: String?
    public private(set) var failure: PresentedFailure?
    public private(set) var attempted = false

    /// A binding record is not an install.
    public var installed: Bool { false }

    private let session: SessionModel

    public init(session: SessionModel) {
        self.session = session
    }

    public var statusTitle: String { "未安装" }

    public func submit(assetID: String?) async {
        attempted = true
        accepted = false
        bindingID = nil
        failure = nil
        guard let api = session.api else {
            failure = PresentedFailure(code: "MISSING_CREDENTIAL", message: "未登录。", status: nil)
            return
        }
        guard let assetID, !assetID.isEmpty else {
            failure = PresentedFailure(code: "INVALID_REQUEST", message: "先选择一个资产。", status: nil)
            return
        }
        let project = projectID.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = BindingCreateRequest(
            assetId: assetID,
            scope: scope,
            projectId: scope == "user" ? nil : (project.isEmpty ? nil : project),
            targets: [
                BindingTargetBody(product: product, surface: scope, nativeEntry: nativeEntry),
            ],
            revisionSelector: RevisionSelectorBody(kind: "followLatest", revisionId: nil),
            enabled: true,
            generation: "0",
            requiredSemantics: nil
        )
        do {
            let binding = try await api.createBinding(request, idempotencyKey: SessionModel.idempotencyKey())
            accepted = true
            bindingID = binding.id.raw
        } catch {
            accepted = false
            failure = HubFailureMap.present(error)
        }
    }
}

public enum DeployPhase: Equatable, Sendable {
    case idle
    case loading
    case refused
    case notExecuted
}

@MainActor
@Observable
public final class DeployModel {
    public private(set) var phase: DeployPhase = .idle
    public private(set) var serverCode: String?
    public private(set) var serverMessage = ""
    public private(set) var planAttempted = false
    public private(set) var beginAttempted = false
    public let localGateCode = "PRECONDITION_FAILED"
    public let localGateMessage = CompilerGate.productRefusal

    /// Never true. The compiler gate is closed and file execution is not connected.
    public var installed: Bool { false }

    public var statusTitle: String { "未安装" }

    private let session: SessionModel

    public init(session: SessionModel) {
        self.session = session
    }

    public func attempt() async {
        phase = .loading
        serverCode = nil
        serverMessage = ""
        planAttempted = false
        beginAttempted = false
        guard let api = session.api else {
            phase = .refused
            serverCode = "MISSING_CREDENTIAL"
            serverMessage = "未登录。"
            return
        }
        let deviceID = session.devices.first?.id.raw ?? "00000000-0000-0000-0000-000000000000"
        let digest = String(repeating: "0", count: 64)
        planAttempted = true
        do {
            let plan = try await api.createDeploymentPlan(
                CreateDeploymentPlanBody(
                    deviceId: deviceID,
                    localInstanceId: deviceID,
                    targetGroupId: "t09-ui-group",
                    logicalPath: LogicalPathBody(root: "agentsProjectSkills", relativePath: "ah-review"),
                    expectedExistingState: .absent(),
                    localMappingGeneration: "0",
                    rootIdentityDigest: digest,
                    discoveredReaders: []
                ),
                idempotencyKey: SessionModel.idempotencyKey()
            )
            beginAttempted = true
            do {
                let began = try await api.beginDeployment(
                    planId: plan.id.raw,
                    request: Self.beginBody(for: plan),
                    idempotencyKey: SessionModel.idempotencyKey()
                )
                phase = .notExecuted
                serverMessage = "begin 返回阶段 \(began.phase.raw)。本地部署执行未接通，不能当作已安装。"
            } catch {
                let presented = HubFailureMap.present(error)
                phase = .refused
                serverCode = presented.code
                serverMessage = presented.message
            }
        } catch {
            let presented = HubFailureMap.present(error)
            phase = .refused
            serverCode = presented.code
            serverMessage = presented.message
        }
    }

    static func beginBody(for plan: DeploymentPlan) -> BeginDeploymentBody {
        func refs(_ items: [GenerationRef]) -> [GenerationRefBody] {
            items.map { GenerationRefBody(id: $0.id.raw, generation: $0.generation.raw) }
        }
        return BeginDeploymentBody(
            planDigest: plan.planDigest.raw,
            ownerSetDigest: plan.ownerSetDigest.raw,
            generations: GenerationSnapshotBody(
                bindings: refs(plan.generations.bindings),
                subscriptions: refs(plan.generations.subscriptions),
                deviceProjects: refs(plan.generations.deviceProjects),
                agentProfiles: refs(plan.generations.agentProfiles)
            ),
            localMappingGeneration: plan.localMappingGeneration.raw,
            rootIdentityDigest: plan.rootIdentityDigest.raw,
            ownershipBaseline: nil,
            transactionPreimage: nil
        )
    }
}

@MainActor
@Observable
public final class AppModel {
    public let session: SessionModel
    public let browser: AssetBrowserModel
    public let prompt: PromptDraftModel
    public let revisions: RevisionListModel
    public let binding: BindingModel
    public let deploy: DeployModel
    public var focus: HubFocusTarget?
    public private(set) var focusToken = 0

    public init(makeClient: @escaping @MainActor (String?) -> any HubAPI) {
        let session = SessionModel(makeClient: makeClient)
        self.session = session
        browser = AssetBrowserModel(session: session)
        prompt = PromptDraftModel(session: session)
        revisions = RevisionListModel()
        binding = BindingModel(session: session)
        deploy = DeployModel(session: session)
    }

    public func requestFocus(_ target: HubFocusTarget) {
        focus = target
        focusToken += 1
    }

    public func createPrompt() async {
        guard session.authenticated else { return }
        let outcome = await prompt.create()
        if let revision = outcome.revision {
            revisions.record(revision)
        }
        browser.kind = .prompt
        browser.query = ""
        await browser.load()
        if let assetID = outcome.assetID {
            browser.selectedID = assetID
            revisions.open(assetID: assetID)
        }
    }

    public func reloadKind(_ kind: AssetKind) async {
        guard session.authenticated else { return }
        browser.kind = kind
        await browser.load()
        requestFocus(.search)
    }
}
