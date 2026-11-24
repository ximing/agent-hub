import AgentHubContract
import AgentHubCore
import AgentHubUI
import SwiftUI

enum AssetEditorRequest: Identifiable, Hashable {
    case new(AssetKind)
    case existing(String)

    var id: String {
        switch self {
        case let .new(kind):
            return "new-\(kind.rawValue)"
        case let .existing(assetID):
            return "existing-\(assetID)"
        }
    }
}

/// Uses the same typed model for new and existing assets. In particular, a new
/// Skill never falls back to PromptDraftModel or the Prompt variable workflow.
struct AssetEditorView: View {
    private let model: AppModel
    private let shell: HubShellState
    private let requestedMode: AssetEditorRequest?

    init(model: AppModel, shell: HubShellState, request: AssetEditorRequest? = nil) {
        self.model = model
        self.shell = shell
        self.requestedMode = request
    }

    var body: some View {
        UnifiedAssetEditorView(
            model: model,
            shell: shell,
            isSheet: requestedMode != nil,
            assetID: effectiveAssetID,
            draftKind: effectiveDraftKind
        )
        .frame(minWidth: requestedMode == nil ? 390 : 680)
    }

    private var effectiveAssetID: String? {
        if let requestedMode {
            guard case let .existing(assetID) = requestedMode else { return nil }
            return assetID
        }
        return model.editor.draftKind == nil ? model.browser.selectedID : nil
    }

    private var effectiveDraftKind: AssetKind? {
        if let requestedMode {
            guard case let .new(kind) = requestedMode else { return nil }
            return kind
        }
        return model.editor.draftKind
    }
}

@MainActor
func saveNewAssetRevision(model: AppModel) async -> Revision? {
    guard let kind = model.editor.draftKind else { return nil }
    let draft = model.editor.captureTransitionDraft()
    let revision = await model.editor.createAssetAndRevision()
    guard let revision, let assetID = model.editor.assetID,
          model.editor.isCurrentTransitionDraft(draft), !Task.isCancelled else { return nil }
    model.revisions.record(revision)
    model.browser.kind = kind
    model.browser.query = ""
    await model.browser.load()
    guard model.editor.isCurrentTransitionDraft(draft), !Task.isCancelled else { return nil }
    model.browser.selectedID = assetID
    model.revisions.open(assetID: assetID)
    return revision
}

@MainActor
func saveExistingAssetRevision(model: AppModel) async -> Revision? {
    let revision = await model.editor.saveRevision()
    if let revision {
        model.revisions.record(revision)
        await model.browser.refresh()
    }
    return revision
}

/// Shared editor for new and existing assets. All remote reads and writes go
/// through AssetEditorModel so test and live sessions expose the same contract.
private struct UnifiedAssetEditorView: View {
    @Environment(\.hubPalette) private var palette
    @FocusState private var focus: HubFieldFocus?
    @State private var showsPreview = false
    @State private var metadataStatus: String?
    @State private var revisionStatus: String?
    @State private var variableFailure: PresentedFailure?
    @State private var manualVariableName = ""

    let model: AppModel
    let shell: HubShellState
    let isSheet: Bool
    let assetID: String?
    let draftKind: AssetKind?

    private var editor: AssetEditorModel { model.editor }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(palette.separator)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let failure = editor.failure {
                        HubErrorBanner(failure: failure)
                    }
                    if let variableFailure {
                        HubErrorBanner(failure: variableFailure)
                    }
                    if editor.baseConflict {
                        Label("Head 已变化；草稿与原 base 均保留。请到版本历史比较后再决定，不会自动重试。", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(palette.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    content
                }
                .padding(18)
            }
            .background(palette.background)
        }
        .frame(minWidth: 390, idealWidth: 820, minHeight: 620, idealHeight: 740)
        .background(palette.background)
        .navigationTitle(navigationTitle)
        .task(id: taskID) {
            metadataStatus = nil
            revisionStatus = nil
            if let assetID {
                if editor.assetID != assetID || (editor.asset == nil && !editor.isDirty) {
                    await editor.load(assetID: assetID)
                }
            } else if let draftKind, editor.draftKind != draftKind {
                editor.beginNewDraft(kind: draftKind)
            }
        }
        .onChange(of: model.focusToken) { _, _ in
            if model.focus == .promptBody { focus = .promptBody }
            if model.focus == .promptTitle { focus = .promptTitle }
        }
        .onChange(of: editor.body) { _, _ in
            guard currentKind == .prompt else { return }
            addMissingPromptVariableDefinitions()
        }
    }

    private var taskID: String {
        assetID.map { "existing-\($0)" } ?? "new-\(draftKind?.rawValue ?? "unknown")"
    }

    private var currentKind: AssetKind? {
        if let draftKind { return draftKind }
        if let draftKind = editor.draftKind { return draftKind }
        return AssetKind(rawValue: editor.asset?.kind.raw ?? "")
    }

    private var navigationTitle: String {
        if let draftKind {
            if editor.revisionSaved { return "已创建 \(kindTitle(draftKind))" }
            return editor.assetID == nil ? "新建 \(kindTitle(draftKind))" : "补存 \(kindTitle(draftKind)) 版本"
        }
        return editor.asset.map { "编辑 \($0.title)" } ?? "编辑资产"
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text(breadcrumb)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                Text(navigationTitle)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(palette.text)
                    .accessibilityAddTraits(.isHeader)
                Text(draftKind == nil
                    ? "元数据更新与不可变 Revision 是两次独立操作。保存不绑定、不部署，也不等于安装。"
                    : "先创建对应类型的 Asset，再创建首个不可变 Revision；两步可能部分成功，草稿会保留。")
                    .font(.callout)
                    .foregroundStyle(palette.secondaryText)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 8) {
                statusBadge
                HStack {
                    Button(isSheet ? "关闭" : "返回资产库") {
                        if isSheet { closeAssetDraftSheet(model: model, shell: shell) }
                        else { shell.destination = .assets(model.browser.kind) }
                    }
                        .keyboardShortcut(.cancelAction)
                    if draftKind == nil {
                        Button("保存元数据") { Task { await saveMetadata() } }
                            .disabled(!canMutate)
                    }
                    Button(primarySaveTitle) {
                        Task {
                            if draftKind == nil {
                                await saveRevision()
                            } else {
                                await createAsset()
                            }
                        }
                    }
                    .buttonStyle(HubActionButtonStyle(role: .primary))
                    .tint(palette.accent)
                    .disabled(!canSavePrimary)
                    .keyboardShortcut("s", modifiers: .command)
                }
            }
        }
        .padding(18)
        .background(palette.surface)
    }

    @ViewBuilder
    private var statusBadge: some View {
        if editor.isSaving {
            HubBadge(title: "正在保存", tone: .info, systemImage: "arrow.triangle.2.circlepath")
        } else if editor.revisionSaved {
            HubBadge(title: "新版本已保存", tone: .success, systemImage: "checkmark.circle")
        } else if draftKind != nil, editor.assetID != nil {
            HubBadge(title: "资产已建 · 版本失败", tone: .warning, systemImage: "exclamationmark.triangle")
        } else {
            HubBadge(
                title: editor.isDirty ? "未保存" : (draftKind == nil ? "已读取" : "草稿"),
                tone: editor.isDirty ? .warning : .neutral
            )
        }
    }

    private var primarySaveTitle: String {
        if editor.isSaving { return "正在保存…" }
        if let draftKind {
            if editor.assetID != nil, !editor.revisionSaved { return "重试保存版本" }
            return "创建 \(kindTitle(draftKind))"
        }
        return "保存为新版本"
    }

    @ViewBuilder
    private var content: some View {
        if draftKind == nil, editor.phase == .loading && editor.asset == nil {
            ProgressView("正在读取资产与当前 Head…")
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(40)
        } else if let kind = currentKind, draftKind != nil || editor.asset != nil {
            metadataEditor
            if kind == .skill {
                SkillPackageEditorSection(editor: editor)
            } else {
                bodyEditor(kind)
            }
            if kind == .prompt {
                promptVariablesEditor
            }
            revisionSection
        } else {
            HubEmptyState(
                systemImage: "exclamationmark.triangle",
                title: "无法读取资产",
                message: "读取失败与空内容分开显示。请根据错误码重试；不会用本地示例替代远端资产。"
            ) {
                HubAction(title: "重试", label: "重新读取资产和 Head", role: .secondary) {
                    if let assetID {
                        Task { await editor.load(assetID: assetID) }
                    }
                }
            }
        }
    }

    private var metadataEditor: some View {
        HubSection(title: "资产元数据", label: "资产元数据编辑") {
            HubField(title: "标题", text: metadataBinding(\.title), focus: $focus, target: .promptTitle)
            HubField(title: "Slug", text: metadataBinding(\.slug), focus: $focus, target: .promptSlug)
            HubField(title: "描述", text: metadataBinding(\.summary), focus: $focus, target: .promptSummary)
            HubInput("标签（逗号分隔）", text: Bindable(editor).tagsText)
                .textFieldStyle(HubInputStyle())
                .accessibilityLabel("资产标签，逗号分隔")
            Toggle("收藏", isOn: Bindable(editor).favorite)
                .toggleStyle(HubCheckboxStyle())
            if let metadataStatus {
                Text(metadataStatus)
                    .font(.caption)
                    .foregroundStyle(palette.success)
            }
        }
    }

    @ViewBuilder
    private func bodyEditor(_ kind: AssetKind) -> some View {
        HubSection(title: showsPreview ? "正文预览" : bodyTitle(kind), label: "Revision 正文编辑区") {
            if kind == .prompt {
                HubSegmentedControl(
                    title: "编辑器模式", selection: $showsPreview,
                    options: [("正文", false), ("预览", true)]
                )
            }
            if showsPreview, kind == .prompt {
                Text(editor.body)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, minHeight: 280, alignment: .topLeading)
                    .padding(10)
                    .background(palette.field, in: RoundedRectangle(cornerRadius: 6))
            } else {
                HubTextArea(text: Bindable(editor).body, minHeight: 280)
                    .focused($focus, equals: .promptBody)
                    .accessibilityLabel(bodyTitle(kind))
            }
            Text("正文保存在该类型的完整 content 中。其他类型专属字段不会被静默删除或转换。")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var promptVariablesEditor: some View {
        HubSection(title: "Prompt 变量定义", label: "Prompt Revision 变量定义") {
            Text("正文中的新占位符会补充为必填定义；已有定义及说明保留。变量使用值不写入 Revision，替换仍为一次字面复制。")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if promptVariableNames.isEmpty {
                Text("当前真实 content 没有变量定义。")
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(promptVariableNames, id: \.self) { name in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("{{\(name)}}")
                                .font(.body.monospaced().weight(.semibold))
                            Spacer()
                            Toggle("必填", isOn: promptRequiredBinding(name))
                                .toggleStyle(HubCheckboxStyle())
                        }
                        HubInput("变量说明", text: promptDescriptionBinding(name), axis: .vertical)
                            .textFieldStyle(HubInputStyle())
                            .lineLimit(1...3)
                    }
                    .padding(8)
                    .background(palette.subtleSurface, in: RoundedRectangle(cornerRadius: 6))
                }
            }
            HStack {
                HubInput("添加未使用变量", text: $manualVariableName)
                    .textFieldStyle(HubInputStyle())
                Button("添加") { addManualPromptVariable() }
                    .disabled(manualVariableName.isEmpty)
            }
        }
    }

    private var revisionSection: some View {
        HubSection(title: "版本与保存", label: "Revision 保存状态") {
            LabeledContent("基础版本") {
                Text(editor.baseRevisionID ?? "无")
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
            Text(HubClientGap.revisionCreateBody)
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
            Text(draftKind == nil
                ? "服务端以打开草稿时的 Head 检查并发。保存成功后 FollowLatest 绑定才具有推进语义；Pinned 保持固定版本。"
                : "Asset 已创建但 Revision 失败时，重试只补建 Revision；409 或其他错误均保留当前正文、完整 content 与原 base。")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
            if let assetID = editor.assetID, draftKind != nil, !editor.revisionSaved {
                Label("Asset \(assetID) 已创建，但版本尚未保存；不会重复创建 Asset。", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let saved = editor.savedRevision {
                Label("已创建不可变版本 \(saved.id.raw)。这不是绑定、部署或安装。", systemImage: "checkmark.circle")
                    .foregroundStyle(palette.success)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let revisionStatus {
                Text(revisionStatus)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
            if let failure = model.browser.failure, editor.savedRevision != nil {
                Text("Revision 已保存；资产列表刷新失败不会回滚新版本。")
                    .font(.caption)
                    .foregroundStyle(palette.warning)
                Text(failure.message)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
            if draftKind == nil {
                HStack {
                    Spacer()
                    Button("刷新资产与 Head") { Task { await refresh() } }
                        .disabled(editor.isSaving || editor.phase == .loading)
                }
                Text(editor.asset?.headRevisionId?.raw == editor.baseRevisionID
                    ? "列表 Head 与编辑基础一致。"
                    : "列表 Head 与编辑基础不同；保存可能返回冲突，草稿不会被覆盖。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
        }
    }

    private var canMutate: Bool {
        draftKind == nil && editor.asset != nil && editor.phase != .loading && !editor.isSaving && !shell.draftTransitions.isPending
    }

    private var canSavePrimary: Bool {
        if let draftKind {
            return editor.draftKind == draftKind && !editor.isSaving && !shell.draftTransitions.isPending && editor.content != nil &&
                (!editor.revisionSaved || editor.isDirty)
        }
        return canMutate && editor.isDirty && editor.content != nil && currentKind != nil
    }

    private func bodyTitle(_ kind: AssetKind) -> String {
        "\(kind.rawValue.capitalized) 正文"
    }

    /// Skill slug and description stay in the manual template until the user edits SKILL.md.
    private func metadataBinding(_ keyPath: ReferenceWritableKeyPath<AssetEditorModel, String>) -> SwiftUI.Binding<String> {
        SwiftUI.Binding(
            get: { editor[keyPath: keyPath] },
            set: { newValue in
                editor[keyPath: keyPath] = newValue
                editor.refreshSkillTemplateFromMetadata()
            }
        )
    }

    private var breadcrumb: String {
        if let draftKind {
            return "\(kindTitle(draftKind)) / \(editor.assetID == nil ? "新建草稿" : "补存首个版本")"
        }
        return editor.asset.map { "\($0.kind.raw.capitalized) / \($0.slug) / 编辑草稿" } ?? "资产 / 编辑草稿"
    }

    private func createAsset() async {
        guard canSavePrimary else { return }
        metadataStatus = nil
        revisionStatus = nil
        variableFailure = nil
        if currentKind == .prompt {
            addMissingPromptVariableDefinitions()
        }
        let revision = await saveNewAssetRevision(model: model)
        if let revision {
            revisionStatus = "Asset 与首个版本 \(revision.id.raw) 已保存，并重新读取真实 Asset/Head。"
        }
    }

    private func saveMetadata() async {
        guard canMutate else { return }
        metadataStatus = nil
        revisionStatus = nil
        let updated = await editor.saveMetadata()
        if updated != nil {
            metadataStatus = "元数据已保存；这不创建 Revision，也不部署。"
            await model.browser.refresh()
        }
    }

    private func saveRevision() async {
        guard canSavePrimary else { return }
        metadataStatus = nil
        revisionStatus = nil
        variableFailure = nil
        if currentKind == .prompt {
            addMissingPromptVariableDefinitions()
        }
        let revision = await saveExistingAssetRevision(model: model)
        if let revision {
            revisionStatus = "新版本 \(revision.id.raw) 已保存。列表刷新与部署状态分别确认。"
        }
    }

    private func refresh() async {
        metadataStatus = nil
        revisionStatus = nil
        await editor.refresh()
        if editor.asset != nil && editor.failure == nil {
            await model.browser.refresh()
        }
    }

    private var promptVariableNames: [String] {
        promptVariableObjects().compactMap { object in
            guard case let .string(name)? = object["name"] else { return nil }
            return name
        }
    }

    private func promptRequiredBinding(_ name: String) -> SwiftUI.Binding<Bool> {
        SwiftUI.Binding(
            get: {
                guard let object = promptVariableObject(name),
                      case let .bool(required)? = object["required"]
                else { return false }
                return required
            },
            set: { updatePromptVariable(name: name, required: $0, description: nil) }
        )
    }

    private func promptDescriptionBinding(_ name: String) -> SwiftUI.Binding<String> {
        SwiftUI.Binding(
            get: {
                guard let object = promptVariableObject(name),
                      case let .string(description)? = object["description"]
                else { return "" }
                return description
            },
            set: { updatePromptVariable(name: name, required: nil, description: $0) }
        )
    }

    private func promptVariableObject(_ name: String) -> [String: JSONValue]? {
        promptVariableObjects().first { object in
            guard case let .string(candidate)? = object["name"] else { return false }
            return candidate == name
        }
    }

    private func promptVariableObjects() -> [[String: JSONValue]] {
        guard case let .object(root)? = editor.content,
              case let .array(values)? = root["variables"]
        else { return [] }
        return values.compactMap { value in
            guard case let .object(object) = value else { return nil }
            return object
        }
    }

    private func updatePromptVariable(name: String, required: Bool?, description: String?) {
        mutatePromptVariables { variables in
            guard let index = variables.firstIndex(where: {
                guard case let .string(candidate)? = $0["name"] else { return false }
                return candidate == name
            }) else { return }
            if let required { variables[index]["required"] = .bool(required) }
            if let description {
                variables[index]["description"] = description.isEmpty ? .null : .string(description)
            }
        }
    }

    private func addMissingPromptVariableDefinitions() {
        let existing = Set(promptVariableNames)
        let missing = PromptText.names(in: editor.body).filter { !existing.contains($0) }
        guard !missing.isEmpty else { return }
        mutatePromptVariables { variables in
            for name in missing {
                variables.append(["name": .string(name), "description": .null, "required": .bool(true)])
            }
        }
    }

    private func addManualPromptVariable() {
        variableFailure = nil
        let name = manualVariableName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard PromptText.isVariableName(name), !promptVariableNames.contains(name) else {
            variableFailure = PresentedFailure(
                code: "INVALID_REQUEST",
                message: "变量名必须是字母、数字或下划线，且不能重复。",
                status: nil
            )
            return
        }
        mutatePromptVariables { variables in
            variables.append(["name": .string(name), "description": .null, "required": .bool(false)])
        }
        manualVariableName = ""
    }

    private func mutatePromptVariables(_ mutate: (inout [[String: JSONValue]]) -> Void) {
        guard case var .object(root)? = editor.content else { return }
        var variables = promptVariableObjects()
        mutate(&variables)
        root["variables"] = .array(variables.map(JSONValue.object))
        editor.content = .object(root)
    }
}
