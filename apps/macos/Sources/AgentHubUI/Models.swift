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

    func registerCreatedDevice(_ device: Device) {
        devices.removeAll { $0.id == device.id }
        devices.append(device)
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

    public static func idempotencyKey() -> String {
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
    private let activity: ActivityModel?
    private var requestID = 0

    public init(session: SessionModel, activity: ActivityModel? = nil) {
        self.session = session
        self.activity = activity
    }

    /// Non-empty 200 only. An empty page and any error, including 401, are not success.
    public var presentsSuccess: Bool {
        phase == .ready && !assets.isEmpty && failure == nil
    }

    public func load() async {
        await fetch(cursor: nil, appending: false, preservingOnFailure: false)
    }

    /// Unlike `load()`, a failed refresh keeps the last non-empty page visible.
    public func refresh() async {
        await fetch(cursor: nil, appending: false, preservingOnFailure: !assets.isEmpty)
    }

    public func loadMore() async {
        guard let nextCursor else { return }
        await fetch(cursor: nextCursor, appending: true, preservingOnFailure: false)
    }

    private func fetch(cursor: String?, appending: Bool, preservingOnFailure: Bool) async {
        requestID += 1
        let request = requestID
        let requestedKind = kind
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !appending, !preservingOnFailure {
            phase = .loading
            assets = []
            nextCursor = nil
        } else if !appending {
            phase = .loading
        }
        failure = nil
        guard let api = session.api else {
            if !preservingOnFailure, !appending { assets = [] }
            phase = preservingOnFailure && !assets.isEmpty ? .ready : .failed
            let presented = PresentedFailure(code: "MISSING_CREDENTIAL", message: "未登录。", status: nil)
            failure = presented
            activity?.record(action: "asset.list", summary: "资产列表读取失败。", outcome: .failed, failure: presented)
            return
        }
        let listQuery = AssetListQuery(
            kind: requestedKind.rawValue,
            q: trimmed.isEmpty ? nil : trimmed,
            cursor: cursor
        )
        lastQuery = listQuery
        do {
            let page = try await api.listAssets(listQuery)
            guard requestID == request, kind == requestedKind,
                  query.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed
            else { return }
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
            activity?.record(
                action: "asset.list",
                summary: "已读取 \(page.items.count) 个资产。",
                outcome: .succeeded
            )
        } catch {
            guard requestID == request, kind == requestedKind,
                  query.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed
            else { return }
            if !appending, !preservingOnFailure {
                assets = []
            }
            if !appending, !preservingOnFailure { nextCursor = nil }
            phase = preservingOnFailure && !assets.isEmpty ? .ready : .failed
            let presented = HubFailureMap.present(error)
            failure = presented
            activity?.record(
                action: "asset.list",
                summary: preservingOnFailure ? "刷新失败，保留旧列表。" : "资产列表读取失败。",
                outcome: .failed,
                failure: presented
            )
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
    private let activity: ActivityModel?

    public init(session: SessionModel, activity: ActivityModel? = nil) {
        self.session = session
        self.activity = activity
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
            activity?.record(
                action: "prompt.create",
                summary: "Prompt 资产与 Revision 已保存。",
                resourceID: revision.id.raw,
                outcome: .succeeded
            )
            return PromptCreateOutcome(assetID: asset.id.raw, revision: revision, failure: nil)
        } catch {
            let presented = HubFailureMap.present(error)
            failure = presented
            revisionSaved = false
            activity?.record(
                action: "prompt.create",
                summary: "Prompt 保存未确认；资产可能已创建，正文未标记为已保存。",
                resourceID: assetID,
                outcome: .failed,
                failure: presented
            )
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
    public private(set) var nextCursor: String?
    public private(set) var phase: BrowserPhase = .idle
    public private(set) var failure: PresentedFailure?
    public private(set) var lastQuery: PageQuery?
    public let unavailableReason = HubClientGap.revisionList

    private let session: SessionModel?
    private let activity: ActivityModel?
    private var requestID = 0

    public var presentsSuccess: Bool {
        phase == .ready && !visible.isEmpty && failure == nil
    }

    public init(session: SessionModel? = nil, activity: ActivityModel? = nil) {
        self.session = session
        self.activity = activity
    }

    public var visible: [Revision] {
        guard let assetID else { return revisions }
        return revisions.filter { $0.assetId.raw == assetID }
    }

    /// Selection invalidates older responses. Call `load()` or `refresh()` to fetch server history.
    public func open(assetID: String?) {
        let normalized = assetID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let selected = normalized?.isEmpty == true ? nil : normalized
        if self.assetID != selected {
            requestID += 1
            self.assetID = selected
            nextCursor = nil
            failure = nil
            phase = visible.isEmpty ? .idle : .ready
        }
        opened = true
    }

    public func select(assetID: String?) async {
        open(assetID: assetID)
        await load()
    }

    public func load() async {
        await fetch(cursor: nil, appending: false, preservingOnFailure: false)
    }

    public func refresh() async {
        await fetch(cursor: nil, appending: false, preservingOnFailure: !visible.isEmpty)
    }

    public func loadMore() async {
        guard let nextCursor else { return }
        await fetch(cursor: nextCursor, appending: true, preservingOnFailure: false)
    }

    /// A create response is only an immediate supplement; the next load replaces it with server history.
    public func record(_ revision: Revision) {
        if assetID == nil || assetID == revision.assetId.raw {
            requestID += 1
        }
        revisions.removeAll { $0.id.raw == revision.id.raw }
        revisions.append(revision)
        if assetID == nil {
            assetID = revision.assetId.raw
        }
        if opened, assetID == revision.assetId.raw {
            phase = .ready
            failure = nil
        }
    }

    private func fetch(cursor: String?, appending: Bool, preservingOnFailure: Bool) async {
        guard let assetID, !assetID.isEmpty else {
            phase = .failed
            failure = PresentedFailure(code: "INVALID_REQUEST", message: "先选择一个资产。", status: nil)
            return
        }
        guard let api = session?.api else {
            if !preservingOnFailure { removeRevisions(for: assetID) }
            phase = preservingOnFailure && !visible.isEmpty ? .ready : .failed
            failure = PresentedFailure(code: "MISSING_CREDENTIAL", message: "未登录。", status: nil)
            return
        }
        requestID += 1
        let request = requestID
        if !appending, !preservingOnFailure {
            removeRevisions(for: assetID)
            nextCursor = nil
        }
        phase = .loading
        failure = nil
        let pageQuery = PageQuery(cursor: cursor)
        lastQuery = pageQuery
        do {
            let page = try await api.listRevisions(assetId: assetID, query: pageQuery)
            guard requestID == request, self.assetID == assetID else { return }
            if !appending { removeRevisions(for: assetID) }
            revisions.append(contentsOf: page.items)
            nextCursor = page.nextCursor?.raw
            phase = visible.isEmpty ? .empty : .ready
            activity?.record(
                action: "revision.list",
                summary: "已读取 \(page.items.count) 个服务端 Revision。",
                resourceID: assetID,
                outcome: .succeeded
            )
        } catch {
            guard requestID == request, self.assetID == assetID else { return }
            phase = preservingOnFailure && !visible.isEmpty ? .ready : .failed
            let presented = HubFailureMap.present(error)
            failure = presented
            activity?.record(
                action: "revision.list",
                summary: preservingOnFailure ? "刷新失败，保留旧版本历史。" : "版本历史读取失败。",
                resourceID: assetID,
                outcome: .failed,
                failure: presented
            )
        }
    }

    private func removeRevisions(for assetID: String) {
        revisions.removeAll { $0.assetId.raw == assetID }
    }
}

public enum BindingRevisionMode: String, CaseIterable, Equatable, Sendable {
    case pinned
    case followLatest
}

@MainActor
@Observable
public final class BindingModel {
    public var scope = "project"
    public var projectID = ""
    public var product = "claude"
    public var nativeEntry = "prompt-copy"
    public var revisionMode: BindingRevisionMode = .pinned
    /// Optional explicit revision. In Pinned mode, an omitted value resolves to the asset's current Head.
    public var pinnedRevisionID: String?
    public private(set) var accepted = false
    public private(set) var bindingID: String?
    public private(set) var currentBinding: Binding?
    public private(set) var failure: PresentedFailure?
    public private(set) var attempted = false

    /// A binding record, subscription or deployment plan is not an install.
    public var installed: Bool { false }
    public var generation: String? { currentBinding?.generation.raw }
    public var statusDetail: String { "绑定只是管理关系，不代表文件写入、安装或运行验证。" }

    private let session: SessionModel
    private let activity: ActivityModel?
    private var requestID = 0

    public init(session: SessionModel, activity: ActivityModel? = nil) {
        self.session = session
        self.activity = activity
    }

    public var statusTitle: String { "未安装" }

    public func submit(assetID: String?) async {
        await submit(assetID: assetID, headRevisionID: nil)
    }

    /// Creates only a binding. Pinned defaults to `headRevisionID`, then to a real `GET asset` Head lookup.
    public func submit(assetID: String?, headRevisionID: String?) async {
        requestID += 1
        let request = requestID
        attempted = true
        accepted = false
        bindingID = nil
        currentBinding = nil
        failure = nil
        guard let api = session.api else {
            fail(PresentedFailure(code: "MISSING_CREDENTIAL", message: "未登录。", status: nil), action: "binding.create")
            return
        }
        guard let assetID, !assetID.isEmpty else {
            fail(PresentedFailure(code: "INVALID_REQUEST", message: "先选择一个资产。", status: nil), action: "binding.create")
            return
        }
        do {
            let selector = try await resolveSelector(
                api: api,
                assetID: assetID,
                headRevisionID: headRevisionID,
                mode: revisionMode
            )
            guard requestID == request else { return }
            let project = projectID.trimmingCharacters(in: .whitespacesAndNewlines)
            let body = BindingCreateRequest(
                assetId: assetID,
                scope: scope,
                projectId: scope == "user" ? nil : (project.isEmpty ? nil : project),
                targets: [
                    BindingTargetBody(product: product, surface: scope, nativeEntry: nativeEntry),
                ],
                revisionSelector: selector,
                enabled: true,
                generation: "0",
                requiredSemantics: nil
            )
            let binding = try await api.createBinding(body, idempotencyKey: SessionModel.idempotencyKey())
            guard requestID == request else { return }
            accepted = true
            bindingID = binding.id.raw
            currentBinding = binding
            activity?.record(
                action: "binding.create",
                summary: "绑定已创建；未安装。",
                resourceID: binding.id.raw,
                outcome: .succeeded
            )
        } catch {
            guard requestID == request else { return }
            accepted = false
            fail(HubFailureMap.present(error), action: "binding.create", resourceID: assetID)
        }
    }

    @discardableResult
    public func refreshBinding(id: String? = nil) async -> Binding? {
        guard let api = session.api else {
            fail(PresentedFailure(code: "MISSING_CREDENTIAL", message: "未登录。", status: nil), action: "binding.load")
            return nil
        }
        let id = id ?? bindingID
        guard let id, !id.isEmpty else {
            fail(PresentedFailure(code: "INVALID_REQUEST", message: "先提供 Binding ID。", status: nil), action: "binding.load")
            return nil
        }
        requestID += 1
        let request = requestID
        failure = nil
        do {
            let binding = try await api.binding(id: id)
            guard requestID == request else { return nil }
            currentBinding = binding
            bindingID = binding.id.raw
            accepted = binding.enabled
            activity?.record(action: "binding.load", summary: "绑定已读取；未安装。", resourceID: id, outcome: .succeeded)
            return binding
        } catch {
            guard requestID == request else { return nil }
            fail(HubFailureMap.present(error), action: "binding.load", resourceID: id)
            return nil
        }
    }

    @discardableResult
    public func setEnabled(_ enabled: Bool) async -> Binding? {
        await patch(action: "binding.update") { generation in
            PatchBindingRequest(baseGeneration: generation, enabled: enabled)
        }
    }

    @discardableResult
    public func updateRevisionSelector(
        _ mode: BindingRevisionMode,
        revisionID: String? = nil
    ) async -> Binding? {
        guard let binding = currentBinding, let api = session.api else {
            fail(saveBindingFailure(), action: "binding.update")
            return nil
        }
        do {
            let selector = try await resolveSelector(
                api: api,
                assetID: binding.assetId.raw,
                headRevisionID: revisionID,
                mode: mode
            )
            revisionMode = mode
            pinnedRevisionID = selector.revisionId
            return await patch(action: "binding.update") { generation in
                PatchBindingRequest(baseGeneration: generation, revisionSelector: selector)
            }
        } catch {
            fail(HubFailureMap.present(error), action: "binding.update", resourceID: binding.id.raw)
            return nil
        }
    }

    /// DELETE returns the tombstoned Binding. It never claims to uninstall local files.
    @discardableResult
    public func remove() async -> Binding? {
        guard let api = session.api, let bindingID else {
            fail(saveBindingFailure(), action: "binding.delete")
            return nil
        }
        requestID += 1
        let request = requestID
        failure = nil
        do {
            let binding = try await api.deleteBinding(id: bindingID, idempotencyKey: SessionModel.idempotencyKey())
            guard requestID == request else { return nil }
            currentBinding = binding
            accepted = false
            activity?.record(
                action: "binding.delete",
                summary: "绑定已 tombstone；没有卸载本机文件。",
                resourceID: bindingID,
                outcome: .succeeded
            )
            return binding
        } catch {
            guard requestID == request else { return nil }
            fail(HubFailureMap.present(error), action: "binding.delete", resourceID: bindingID)
            return nil
        }
    }

    private func patch(
        action: String,
        body: (String) -> PatchBindingRequest
    ) async -> Binding? {
        guard let api = session.api, let binding = currentBinding else {
            fail(saveBindingFailure(), action: action)
            return nil
        }
        requestID += 1
        let request = requestID
        let generation = binding.generation.raw
        failure = nil
        do {
            let updated = try await api.patchBinding(
                id: binding.id.raw,
                request: body(generation),
                idempotencyKey: SessionModel.idempotencyKey()
            )
            guard requestID == request else { return nil }
            currentBinding = updated
            bindingID = updated.id.raw
            activity?.record(action: action, summary: "绑定已更新；未安装。", resourceID: updated.id.raw, outcome: .succeeded)
            return updated
        } catch {
            guard requestID == request else { return nil }
            fail(HubFailureMap.present(error), action: action, resourceID: binding.id.raw)
            return nil
        }
    }

    private func resolveSelector(
        api: any HubAPI,
        assetID: String,
        headRevisionID: String?,
        mode: BindingRevisionMode
    ) async throws -> RevisionSelectorBody {
        switch mode {
        case .followLatest:
            return RevisionSelectorBody(kind: "followLatest", revisionId: nil)
        case .pinned:
            let explicit = pinnedRevisionID?.trimmingCharacters(in: .whitespacesAndNewlines)
            let supplied = headRevisionID?.trimmingCharacters(in: .whitespacesAndNewlines)
            var revisionID = explicit?.isEmpty == false ? explicit : supplied
            if revisionID?.isEmpty != false {
                revisionID = try await api.asset(id: assetID).headRevisionId?.raw
            }
            guard let revisionID, !revisionID.isEmpty else {
                throw HubClientError.invalidRequest("Pinned 绑定需要当前 Head 或显式 Revision ID。")
            }
            return RevisionSelectorBody(kind: "pinned", revisionId: revisionID)
        }
    }

    private func saveBindingFailure() -> PresentedFailure {
        if session.api == nil {
            return PresentedFailure(code: "MISSING_CREDENTIAL", message: "未登录。", status: nil)
        }
        return PresentedFailure(code: "INVALID_REQUEST", message: "先读取或创建一个绑定。", status: nil)
    }

    private func fail(_ presented: PresentedFailure, action: String, resourceID: String? = nil) {
        failure = presented
        activity?.record(
            action: action,
            summary: "操作未确认；本机安装状态不变。",
            resourceID: resourceID,
            outcome: .failed,
            failure: presented
        )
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

    public private(set) var installed = false
    public private(set) var statusTitle = "未安装"
    public private(set) var sandboxPath = ""

    private let session: SessionModel

    public init(session: SessionModel) {
        self.session = session
    }

    public func attempt(asset: Asset? = nil) async {
        if let asset {
            await deployAsset(asset)
            return
        }
        phase = .loading
        serverCode = nil
        serverMessage = ""
        installed = false
        statusTitle = "未安装"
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

    private func deployAsset(_ asset: Asset) async {
        phase = .loading
        serverCode = nil
        serverMessage = ""
        installed = false
        statusTitle = "未安装"
        sandboxPath = ""
        planAttempted = false
        beginAttempted = false
        guard let api = session.api as? LiveHubAPI else {
            phase = .refused
            serverCode = "MISSING_CREDENTIAL"
            serverMessage = "当前连接不能做本机调试部署。"
            return
        }
        guard let deviceID = session.devices.first?.id.raw else {
            phase = .refused
            serverCode = "PRECONDITION_FAILED"
            serverMessage = "登录后没有设备。先重新登录再部署。"
            return
        }
        guard case let .known(kind) = asset.kind else {
            phase = .refused
            serverCode = "UNSUPPORTED"
            serverMessage = "未知资产类型，没有安装文件。"
            return
        }
        guard let target = Self.debugTarget(kind: kind, slug: asset.slug) else {
            phase = .refused
            serverCode = "UNSUPPORTED"
            serverMessage = "Prompt 只复制正文，不会安装到客户端。"
            return
        }
        do {
            let binding = try await api.createBinding(
                BindingCreateRequest(
                    assetId: asset.id.raw,
                    scope: "user",
                    projectId: nil,
                    targets: [BindingTargetBody(product: "claude", surface: "user", nativeEntry: target.entry)],
                    revisionSelector: RevisionSelectorBody(kind: "followLatest", revisionId: nil),
                    enabled: true,
                    generation: "0",
                    requiredSemantics: nil
                ),
                idempotencyKey: SessionModel.idempotencyKey()
            )
            _ = try await api.putSubscription(
                deviceId: deviceID,
                bindingId: binding.id.raw,
                request: SubscriptionBody(
                    baseGeneration: "0",
                    localInstanceIds: [deviceID],
                    enabled: true,
                    tombstone: false
                ),
                idempotencyKey: SessionModel.idempotencyKey()
            )
            let compile = try await api.compileAsset(assetId: asset.id.raw, idempotencyKey: SessionModel.idempotencyKey())
            let finished = try await Self.waitForJob(api, id: compile.id.raw)
            guard case .known(.succeeded) = finished.status else {
                phase = .refused
                serverCode = "PENDING_COMPILATION"
                serverMessage = finished.lastError ?? "编译没有完成。"
                return
            }
            planAttempted = true
            let sandbox = try Self.sandboxLayout()
            sandboxPath = sandbox.projectRoot.path
            let digest = try RootIdentity.hex(layout: sandbox)
            let plan = try await api.createDeploymentPlan(
                CreateDeploymentPlanBody(
                    deviceId: deviceID,
                    localInstanceId: deviceID,
                    targetGroupId: "debug-\(asset.slug)",
                    logicalPath: LogicalPathBody(root: target.root, relativePath: target.relative),
                    expectedExistingState: .absent(),
                    localMappingGeneration: "0",
                    rootIdentityDigest: digest,
                    discoveredReaders: ["claude"]
                ),
                idempotencyKey: SessionModel.idempotencyKey()
            )
            beginAttempted = true
            let began = try await api.beginDeployment(
                planId: plan.id.raw,
                request: Self.beginBody(for: plan),
                idempotencyKey: SessionModel.idempotencyKey()
            )
            let revisionID = plan.ownerSet.first?.resolvedRevisionId.raw ?? asset.headRevisionId?.raw
            let downloaded: Data
            if let revisionID {
                let remote = try await api.artifactURL(revisionId: revisionID)
                let (data, response) = try await URLSession.shared.data(from: remote)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    throw HubClientError.transport("artifact download failed")
                }
                downloaded = data
            } else {
                downloaded = Data()
            }
            let payloads = plan.operations.map { operation in
                FixturePayload(operationId: operation.id.raw, files: Self.payloadFiles(downloaded, relativePath: operation.logicalPath.relativePath))
            }
            let stateDirectory = sandbox.projectRoot.appendingPathComponent("state", isDirectory: true)
            try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
            let state = LocalStateStore(directory: stateDirectory)
            if case .recoveryRequired(.missing) = try await state.readManifest() {
                try await state.writeManifest(InstallManifest(entries: []))
            }
            if case .recoveryRequired(.missing) = try await state.readJournal() {
                try await state.writeJournal(LocalJournal(records: []))
            }
            let core = DeploymentCore(stateDirectory: stateDirectory)
            let outcome = try await core.applyFixture(
                plan: plan,
                context: DeploymentContext(
                    layout: sandbox,
                    begin: .accepted(
                        attemptId: began.attemptId.raw,
                        startBefore: ISO8601DateFormatter().date(from: began.startBefore.raw) ?? Date().addingTimeInterval(600)
                    ),
                    now: Date()
                ),
                payloads: payloads
            )
            installed = !outcome.filesWritten.isEmpty
            statusTitle = installed ? "已写入调试目录" : "未安装"
            phase = installed ? .notExecuted : .refused
            serverCode = outcome.code
            serverMessage = "\(outcome.message) 调试目录：\(sandbox.projectRoot.path)。这不是已认证客户端里的安装。"
        } catch {
            let presented = HubFailureMap.present(error)
            phase = .refused
            serverCode = presented.code
            serverMessage = presented.message
            installed = false
            statusTitle = "未安装"
        }
    }

    private static func waitForJob(_ api: LiveHubAPI, id: String) async throws -> Job {
        var latest: Job?
        for _ in 0..<12 {
            let job = try await api.job(id: id)
            latest = job
            if case .known(.succeeded) = job.status { return job }
            if case .known(.failed) = job.status { return job }
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
        if let latest { return latest }
        throw HubClientError.transport("compile job was not found")
    }

    private static func debugTarget(kind: AssetKind, slug: String) -> (root: String, relative: String, entry: String)? {
        switch kind {
        case .skill:
            return ("agentsUserSkills", slug, "skill")
        case .command:
            return ("claudeUserCommands", "\(slug).md", "command")
        case .rule:
            return ("claudeUserRules", "\(slug).md", "paths")
        case .prompt:
            return nil
        }
    }

    private static func payloadFiles(_ data: Data, relativePath: String) -> [String: Data] {
        struct Envelope: Decodable {
            var layout: String
            var text: String?
            var files: [String: String]?
        }
        if let envelope = try? JSONDecoder().decode(Envelope.self, from: data) {
            if envelope.layout == "tree", let files = envelope.files {
                return files.mapValues { Data($0.utf8) }
            }
            if envelope.layout == "file", let text = envelope.text {
                return [relativePath: Data(text.utf8)]
            }
        }
        return [relativePath: data]
    }

    private static func sandboxLayout() throws -> DiscoveryLayout {
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AgentHub/debug-sandbox", isDirectory: true)
        let project = root.appendingPathComponent("project", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return DiscoveryLayout(projectRoot: project, homeRoot: home)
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
    public let editor: AssetEditorModel
    public let promptUse: PromptUseModel
    public let projects: ProjectModel
    public let activity: ActivityModel
    public var assetEditor: AssetEditorModel { editor }
    public var focus: HubFocusTarget?
    public private(set) var focusToken = 0

    public init(makeClient: @escaping @MainActor (String?) -> any HubAPI) {
        let session = SessionModel(makeClient: makeClient)
        self.session = session
        let activity = ActivityModel(session: session)
        self.activity = activity
        browser = AssetBrowserModel(session: session, activity: activity)
        prompt = PromptDraftModel(session: session, activity: activity)
        revisions = RevisionListModel(session: session, activity: activity)
        binding = BindingModel(session: session, activity: activity)
        deploy = DeployModel(session: session)
        editor = AssetEditorModel(session: session, activity: activity)
        promptUse = PromptUseModel(editor: editor)
        projects = ProjectModel(session: session, activity: activity)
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
