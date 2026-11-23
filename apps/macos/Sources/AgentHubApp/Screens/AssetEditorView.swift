import AgentHubContract
import AgentHubCore
import AgentHubUI
import SwiftUI

enum AssetEditorRequest: Identifiable, Hashable {
    case newPrompt
    case unsupportedNew(AssetKind)
    case existing(String)

    var id: String {
        switch self {
        case .newPrompt:
            return "new-prompt"
        case let .unsupportedNew(kind):
            return "new-\(kind.rawValue)"
        case let .existing(assetID):
            return "existing-\(assetID)"
        }
    }
}

/// Creates Prompt assets and appends Prompt revisions with the existing models.
/// Other asset kinds deliberately remain read-only until they have draft models.
struct AssetEditorView: View {
    @Environment(\.hubPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: HubFieldFocus?

    @State private var loadedRevision: Revision?
    @State private var loadingRevision = false
    @State private var loadFailure: PresentedFailure?
    @State private var savePhase = AssetSavePhase.idle
    @State private var saveFailure: PresentedFailure?
    @State private var savedRevisionID: String?
    @State private var createdAssetID: String?
    @State private var baseRevisionID: String?
    @State private var isDirty = false
    @State private var showsPreview = false

    private let model: AppModel
    private let requestedMode: AssetEditorRequest?

    init(model: AppModel, request: AssetEditorRequest? = nil) {
        self.model = model
        self.requestedMode = request
    }

    var body: some View {
        if let assetID = unifiedAssetID {
            UnifiedAssetEditorView(model: model, assetID: assetID)
        } else {
            legacyNewDraftBody
        }
    }

    private var unifiedAssetID: String? {
        guard createdAssetID == nil || savedRevisionID != nil,
              case let .existing(assetID) = effectiveMode
        else { return nil }
        return assetID
    }

    private var legacyNewDraftBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(palette.separator)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let saveFailure {
                        HubErrorBanner(failure: saveFailure)
                    }
                    if let loadFailure {
                        HubErrorBanner(failure: loadFailure)
                    }
                    if let failure = model.browser.failure, savedRevisionID != nil {
                        HubErrorBanner(failure: failure)
                        Text("版本已经保存；上述错误仅表示资产列表刷新失败，不会回滚新版本。")
                            .font(.caption)
                            .foregroundStyle(palette.warning)
                    }
                    editorContent
                }
                .padding(18)
            }
            .background(palette.background)
        }
        .frame(minWidth: 680, idealWidth: 820, minHeight: 620, idealHeight: 740)
        .background(palette.background)
        .navigationTitle(navigationTitle)
        .task(id: preparationID) {
            await prepareDraft()
        }
        .onChange(of: model.focusToken) { _, _ in
            applyFocus(model.focus)
        }
        .onChange(of: model.prompt.body) { _, _ in
            model.prompt.syncVariablesFromBody()
            isDirty = true
        }
        .onChange(of: model.prompt.title) { _, _ in isDirty = true }
        .onChange(of: model.prompt.slug) { _, _ in isDirty = true }
        .onChange(of: model.prompt.summary) { _, _ in isDirty = true }
        .onChange(of: model.prompt.variables) { _, _ in isDirty = true }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(breadcrumb)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                    Text(navigationTitle)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(palette.text)
                        .accessibilityAddTraits(.isHeader)
                    Text(headerExplanation)
                        .font(.callout)
                        .foregroundStyle(palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 8) {
                    statusBadge
                    HStack {
                        HubAction(title: "关闭", label: "关闭编辑器", role: .secondary) {
                            dismiss()
                        }
                        .keyboardShortcut(.cancelAction)
                        if isPromptDraft {
                            HubAction(
                                title: saveButtonTitle,
                                label: saveButtonLabel,
                                enabled: canSave,
                                systemImage: "square.and.arrow.down"
                            ) {
                                Task { await save() }
                            }
                            .keyboardShortcut("s", modifiers: .command)
                        } else {
                            HubBadge(title: "保存尚未接入", tone: .neutral, systemImage: "lock")
                        }
                    }
                }
            }
            if isPromptDraft {
                Picker("编辑器模式", selection: $showsPreview) {
                    Text("正文").tag(false)
                    Text("预览").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 260)
                .accessibilityLabel("正文编辑或预览")
            }
        }
        .padding(18)
        .background(palette.surface)
    }

    @ViewBuilder
    private var editorContent: some View {
        switch effectiveMode {
        case .newPrompt:
            promptEditor(isNew: createdAssetID == nil)
        case .existing:
            if let asset = currentAsset, case .known(.prompt) = asset.kind {
                if loadingRevision {
                    ProgressView("正在读取当前版本正文…")
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(36)
                } else if loadedPromptContent != nil || createdAssetID != nil {
                    promptEditor(isNew: false)
                } else {
                    HubEmptyState(
                        systemImage: "doc.text.magnifyingglass",
                        title: "无法建立 Prompt 编辑草稿",
                        message: "当前会话没有此资产的可读取版本正文。不要以新建草稿的默认正文替代远端正文。需要 ViewModel 暴露 revision 读取与加载状态后才能编辑。"
                    ) {
                        if asset.headRevisionId != nil {
                            HubAction(
                                title: "重试读取",
                                label: "重新读取 Prompt 当前版本",
                                role: .secondary,
                                systemImage: "arrow.clockwise"
                            ) {
                                Task { await prepareDraft(force: true) }
                            }
                        }
                    }
                    if asset.headRevisionId == nil {
                        Text("此资产没有 headRevisionId，因此没有可作为编辑基础的远端正文。")
                            .font(.caption)
                            .foregroundStyle(palette.warning)
                    }
                }
            } else if let asset = currentAsset {
                limitedKindEditor(kindName: kindTitleFromRaw(asset.kind.raw), revision: loadedRevision)
            } else {
                HubEmptyState(
                    title: "资产不在当前列表中",
                    message: "请返回资产库重新选择。编辑器没有伪造所选资产，也不会把当前草稿保存到另一个资产。"
                )
            }
        case let .unsupportedNew(kind):
            limitedKindEditor(kindName: kindTitle(kind), revision: nil)
        }
    }

    @ViewBuilder
    private func promptEditor(isNew: Bool) -> some View {
        HubSection(title: "资产信息", label: "Prompt 资产信息") {
            HubField(title: "标题", text: titleBinding, focus: $focus, target: .promptTitle)
                .disabled(!isNew)
            HubField(title: "Slug", text: slugBinding, focus: $focus, target: .promptSlug)
                .disabled(!isNew)
            if !isNew {
                Text("标题和 slug 的 PATCH 尚未通过 AppModel / HubAPI 暴露，因此此处只读；保存不会声称更新它们。")
                    .font(.caption)
                    .foregroundStyle(palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HubField(title: "描述", text: Bindable(model.prompt).summary, focus: $focus, target: .promptSummary)
            Text(isNew ? "创建时描述同时写入资产和首个 Prompt 版本。" : "描述保存在新版本的 Prompt content 中；资产列表元数据是否更新取决于服务端行为，界面不作额外承诺。")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }

        HubSection(title: showsPreview ? "正文预览" : "Prompt 正文", label: "Prompt 正文编辑区") {
            if showsPreview {
                Text(model.prompt.render().text)
                    .font(.body.monospaced())
                    .foregroundStyle(palette.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, minHeight: 260, alignment: .topLeading)
                    .padding(10)
                    .background(palette.field, in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityLabel("Prompt 字面替换预览")
            } else {
                TextEditor(text: Bindable(model.prompt).body)
                    .font(.body.monospaced())
                    .foregroundStyle(palette.text)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .frame(minHeight: 280)
                    .background(palette.field, in: RoundedRectangle(cornerRadius: 6))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(focus == .promptBody ? palette.focus : palette.controlBorder)
                    }
                    .focused($focus, equals: .promptBody)
                    .accessibilityLabel("Prompt 正文")
            }
            HStack {
                Text("UTF-8 · Markdown · 检测到 \(PromptText.names(in: model.prompt.body).count) 个正文变量")
                Spacer()
                Text(baseRevisionID.map { "基础版本 \($0)" } ?? "无基础版本")
            }
            .font(.caption)
            .foregroundStyle(palette.secondaryText)
            .textSelection(.enabled)
            Text("只做字面替换，不执行正文。保存版本不要求填写变量使用值。")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
        }

        HubSection(title: "变量定义", label: "Prompt 变量定义") {
            if model.prompt.variables.isEmpty {
                Text("正文中还没有 {{variable}}。可在下方添加未使用变量，或直接在正文中书写占位符。")
                    .font(.callout)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(model.prompt.variables) { variable in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("{{\(variable.name)}}")
                                .font(.body.monospaced().weight(.semibold))
                                .foregroundStyle(palette.text)
                            Spacer()
                            Toggle("必填", isOn: requiredBinding(variable.name))
                                .toggleStyle(.checkbox)
                                .accessibilityLabel("变量 \(variable.name) 是否必填")
                        }
                        TextField("变量说明", text: detailBinding(variable.name), axis: .vertical)
                            .textFieldStyle(.roundedBorder)
                            .lineLimit(1...3)
                            .focused($focus, equals: .variable(variable.name))
                            .accessibilityLabel("变量 \(variable.name) 的说明")
                    }
                    .padding(8)
                    .background(palette.subtleSurface, in: RoundedRectangle(cornerRadius: 6))
                }
            }
            HStack(alignment: .bottom) {
                HubField(
                    title: "添加未使用变量",
                    text: Bindable(model.prompt).manualName,
                    focus: $focus,
                    target: .manualVariable
                )
                HubAction(title: "添加", label: "添加未使用的 Prompt 变量", role: .secondary) {
                    model.prompt.addManualVariable()
                    isDirty = true
                    if let failure = model.prompt.failure {
                        saveFailure = failure
                    } else {
                        saveFailure = nil
                    }
                }
            }
            if let failure = model.prompt.failure, savePhase == .idle {
                Text(failure.message)
                    .font(.caption)
                    .foregroundStyle(palette.error)
            }
        }

        HubSection(title: "版本与保存", label: "Prompt 版本保存状态") {
            Text(HubClientGap.revisionCreateBody)
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
            Text("已有资产以打开草稿时的 headRevisionId 作为 baseRevisionId。若服务端返回并发冲突，草稿会保留，界面不会自动重试或覆盖远端版本。")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if let savedRevisionID {
                Label("已创建不可变版本 \(savedRevisionID)。这不是绑定、部署或安装。", systemImage: "checkmark.circle")
                    .foregroundStyle(palette.success)
                    .accessibilityLabel("新版本已保存，不是安装")
            } else if let createdAssetID {
                Label("资产 \(createdAssetID) 已创建，但版本尚未保存。重试只会补建版本，不会再次创建资产。", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("资产已创建，版本保存失败，可重试补建版本")
            }
        }
    }

    @ViewBuilder
    private func limitedKindEditor(kindName: String, revision: Revision?) -> some View {
        HubSection(title: "\(kindName) 内容模型", label: "\(kindName) 编辑能力受限") {
            HubBadge(title: "草稿与保存尚未接入", tone: .warning, systemImage: "lock")
            Text("PromptDraftModel 只生成 kind=prompt 的 content。这里不会把 \(kindName) 静默转换成 Prompt，也不会用通用正文文本伪造完整内容。")
                .foregroundStyle(palette.text)
                .fixedSize(horizontal: false, vertical: true)
            if revision == nil, case .existing = effectiveMode {
                Text("下列字段是该类型真实 content 契约。当前版本正文未读到时只显示字段名，不填入示例值。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
        }

        if let content = revision?.content {
            actualLimitedContent(content)
        } else {
            requiredLimitedFields(kindName: kindName)
        }

        HubSection(title: "需要补充的 ViewModel 接口", label: "待接入的编辑接口") {
            Text("需要类型专属草稿、完整 content 校验、远端 Head 读取、createRevision 保存状态与部分失败处理。Skill 还需要多文件上传及 digest / manifest 工作流；元数据 PATCH 也需要经 HubAPI 暴露。")
                .font(.callout)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func actualLimitedContent(_ content: AssetContent) -> some View {
        switch content {
        case let .command(command):
            limitedFields([
                ("callName", command.callName),
                ("description", command.description ?? "null"),
                ("argumentHint", command.argumentHint ?? "null"),
                ("body", command.body),
                ("parameters", command.parameters.map { "\($0.name): \($0.valueType), required=\($0.required)" }.joined(separator: "\n")),
                ("invocation / disableModelInvocation", "\(command.invocation) / \(command.disableModelInvocation)"),
                ("nativeEntry", "claudeCommand=\(command.nativeEntry.claudeCommand), grokCommand=\(command.nativeEntry.grokCommand), codexPreset=\(command.nativeEntry.codexPreset)"),
                ("codexPreset", command.codexPreset.map { "slot=\($0.slot), label=\($0.label), input=\($0.input)" } ?? "null"),
            ])
        case let .skill(skill):
            limitedFields([
                ("description", skill.description),
                ("requiredSemantics", "invocation=\(skill.requiredSemantics.invocation.raw), toolAuthorization=\(skill.requiredSemantics.toolAuthorization), subAgent=\(skill.requiredSemantics.subAgent), dynamicPreprocess=\(skill.requiredSemantics.dynamicPreprocess)"),
                ("optionalExtensions", skill.optionalExtensions.map { "\($0.key): \($0.value ?? "null"), unresolved=\($0.unresolved)" }.joined(separator: "\n")),
                ("files", "\(skill.files.count) 个文件；必须包含 SKILL.md"),
            ])
            HubSection(title: "Skill 文件（只读）", label: "当前 Skill 文件清单") {
                ForEach(skill.files, id: \.relativePath) { file in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(file.relativePath).font(.body.monospaced())
                        Text(verbatim: "\(file.byteLength) bytes · \(file.mediaType) · executable=\(file.executable) · digest=\(file.digest.raw)")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                    }
                    .textSelection(.enabled)
                }
            }
        case let .rule(rule):
            limitedFields([
                ("body", rule.body),
                ("pathPatterns", rule.pathPatterns.joined(separator: "\n")),
                ("matchBase", rule.matchBase.raw),
                ("triggerEvents", rule.triggerEvents.map(\.raw).joined(separator: ", ")),
                ("scope", rule.scope.raw),
                ("targets", rule.targets.map { "\($0.product.raw): \($0.nativeEntry)" }.joined(separator: "\n")),
                ("perTargetOptions", rule.perTargetOptions.map { "\($0.target): paths=\($0.pathPatterns?.joined(separator: ", ") ?? "default"), notes=\($0.notes ?? "null")" }.joined(separator: "\n")),
            ])
        case .prompt:
            HubEmptyState(title: "类型不匹配", message: "所选资产不是 Prompt，但版本返回了 Prompt content；不会据此启用 Prompt 编辑器。")
        case let .unknown(raw):
            HubEmptyState(title: "未知内容类型 \(raw)", message: "没有可验证的草稿模型，保持只读。")
        }
    }

    @ViewBuilder
    private func requiredLimitedFields(kindName: String) -> some View {
        switch kindName {
        case kindTitle(.command):
            limitedFields([
                ("callName", "待类型草稿提供"),
                ("description / argumentHint / body", "待类型草稿提供"),
                ("parameters", "name、description、required、valueType"),
                ("invocation / disableModelInvocation", "需要 Command 语义校验"),
                ("nativeEntry / codexPreset", "需要按目标能力编辑，不能推断"),
            ])
        case kindTitle(.skill):
            limitedFields([
                ("description", "待 Skill 草稿提供"),
                ("requiredSemantics", "invocation、toolAuthorization、subAgent、dynamicPreprocess"),
                ("optionalExtensions", "key、value、source、unresolved"),
                ("files", "多文件正文、relativePath、mediaType、executable、digest；必须包含 SKILL.md"),
            ])
        case kindTitle(.rule):
            limitedFields([
                ("body", "待 Rule 草稿提供"),
                ("pathPatterns / matchBase", "条件字段，不能为空或猜测默认值"),
                ("triggerEvents / scope", "需要 Rule 语义校验"),
                ("targets / perTargetOptions", "产品、nativeEntry 与各目标覆盖项"),
            ])
        default:
            limitedFields([("content", "未知类型没有可编辑字段")])
        }
    }

    @ViewBuilder
    private func limitedFields(_ fields: [(String, String)]) -> some View {
        HubSection(title: "类型字段（只读）", label: "类型专属内容字段") {
            ForEach(fields.indices, id: \.self) { index in
                VStack(alignment: .leading, spacing: 4) {
                    Text(fields[index].0)
                        .font(.caption.monospaced().weight(.semibold))
                        .foregroundStyle(palette.secondaryText)
                    Text(fields[index].1.isEmpty ? "空数组" : fields[index].1)
                        .font(.callout)
                        .foregroundStyle(palette.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                if index != fields.indices.last {
                    Divider().overlay(palette.separator)
                }
            }
        }
    }

    private var effectiveMode: AssetEditorRequest {
        if let requestedMode {
            return requestedMode
        }
        if let createdAssetID {
            return .existing(createdAssetID)
        }
        if let selectedID = model.browser.selectedID {
            return .existing(selectedID)
        }
        return .newPrompt
    }

    private var currentAsset: Asset? {
        let assetID: String?
        switch effectiveMode {
        case let .existing(id):
            assetID = id
        case .newPrompt:
            assetID = createdAssetID
        case .unsupportedNew:
            assetID = nil
        }
        guard let assetID else { return nil }
        return model.browser.assets.first(where: { $0.id.raw == assetID })
    }

    private var loadedPromptContent: PromptContent? {
        guard let revision = loadedRevision else { return nil }
        if case let .prompt(content) = revision.content {
            return content
        }
        return nil
    }

    private var isPromptDraft: Bool {
        switch effectiveMode {
        case .newPrompt:
            return true
        case .existing:
            if createdAssetID != nil { return true }
            guard let asset = currentAsset, case .known(.prompt) = asset.kind else { return false }
            return loadedPromptContent != nil
        case .unsupportedNew:
            return false
        }
    }

    private var navigationTitle: String {
        switch effectiveMode {
        case .newPrompt:
            return createdAssetID == nil ? "新建 Prompt" : "补存 Prompt 版本"
        case let .unsupportedNew(kind):
            return "新建 \(kindTitle(kind))"
        case .existing:
            return currentAsset.map { "编辑 \($0.title)" } ?? "编辑资产"
        }
    }

    private var breadcrumb: String {
        switch effectiveMode {
        case .newPrompt:
            return "Prompt / 新建草稿"
        case let .unsupportedNew(kind):
            return "\(kindTitle(kind)) / 新建草稿受限"
        case .existing:
            return currentAsset.map { "\(kindTitleFromRaw($0.kind.raw)) / \($0.slug) / 编辑草稿" } ?? "资产 / 编辑草稿"
        }
    }

    private var headerExplanation: String {
        if isPromptDraft {
            return createdAssetID == nil && effectiveMode == .newPrompt
                ? "先创建资产，再创建首个不可变版本；两步可能部分成功。"
                : "修改会创建不可变的新版本，不覆盖已有版本，也不等于部署。"
        }
        return "当前仅查看真实元数据和已读取内容；类型专属编辑尚未接入。"
    }

    private var statusBadge: some View {
        Group {
            switch savePhase {
            case .idle:
                HubBadge(title: isDirty ? "未保存" : "草稿", tone: isDirty ? .warning : .neutral)
            case .saving:
                HubBadge(title: "正在保存", tone: .info, systemImage: "arrow.triangle.2.circlepath")
            case .saved:
                HubBadge(title: "新版本已保存", tone: .success, systemImage: "checkmark.circle")
            case .partial:
                HubBadge(title: "资产已建 · 版本失败", tone: .warning, systemImage: "exclamationmark.triangle")
            case .failed:
                HubBadge(title: "保存失败 · 草稿保留", tone: .error, systemImage: "xmark.circle")
            }
        }
    }

    private var saveButtonTitle: String {
        if savePhase == .saving { return "正在保存…" }
        if createdAssetID != nil, savedRevisionID == nil { return "重试保存版本" }
        return effectiveMode == .newPrompt && createdAssetID == nil ? "创建 Prompt" : "保存为新版本"
    }

    private var saveButtonLabel: String {
        saveButtonTitle + "；不会安装到 Agent"
    }

    private var canSave: Bool {
        guard isPromptDraft, savePhase != .saving else { return false }
        if savePhase == .saved, !isDirty { return false }
        if createdAssetID != nil { return true }
        if effectiveMode == .newPrompt { return true }
        return loadedPromptContent != nil
    }

    private var preparationID: String {
        requestedMode?.id ?? "automatic-\(model.browser.selectedID ?? "new-prompt")"
    }

    private var titleBinding: SwiftUI.Binding<String> {
        SwiftUI.Binding(
            get: { model.prompt.title },
            set: { model.prompt.applyTitle($0) }
        )
    }

    private var slugBinding: SwiftUI.Binding<String> {
        SwiftUI.Binding(
            get: { model.prompt.slug },
            set: {
                model.prompt.slugTouched = true
                model.prompt.slug = $0
            }
        )
    }

    private func requiredBinding(_ name: String) -> SwiftUI.Binding<Bool> {
        SwiftUI.Binding(
            get: { model.prompt.variables.first(where: { $0.name == name })?.required ?? false },
            set: { newValue in
                guard let index = model.prompt.variables.firstIndex(where: { $0.name == name }) else { return }
                model.prompt.variables[index].required = newValue
            }
        )
    }

    private func detailBinding(_ name: String) -> SwiftUI.Binding<String> {
        SwiftUI.Binding(
            get: { model.prompt.variables.first(where: { $0.name == name })?.detail ?? "" },
            set: { newValue in
                guard let index = model.prompt.variables.firstIndex(where: { $0.name == name }) else { return }
                model.prompt.variables[index].detail = newValue.isEmpty ? nil : newValue
            }
        )
    }

    private func prepareDraft(force: Bool = false) async {
        saveFailure = nil
        loadFailure = nil
        savedRevisionID = nil
        isDirty = false

        switch effectiveMode {
        case .newPrompt:
            guard createdAssetID == nil else { return }
            model.prompt.applyTitle("")
            model.prompt.slug = ""
            model.prompt.slugTouched = false
            model.prompt.summary = ""
            model.prompt.body = ""
            model.prompt.variables = []
            model.prompt.manualName = ""
            baseRevisionID = nil
            loadedRevision = nil
        case .unsupportedNew:
            loadedRevision = nil
            baseRevisionID = nil
        case let .existing(assetID):
            if !force, loadedRevision?.assetId.raw == assetID { return }
            guard let asset = model.browser.assets.first(where: { $0.id.raw == assetID }) else { return }
            baseRevisionID = asset.headRevisionId?.raw
            if let local = latestLocalRevision(assetID: assetID),
               asset.headRevisionId == nil || local.id.raw == asset.headRevisionId?.raw {
                loadedRevision = local
                applyPromptIfAvailable(local, asset: asset)
                return
            }
            guard let headID = asset.headRevisionId?.raw else {
                loadedRevision = nil
                return
            }
            guard let api = model.session.api else {
                loadedRevision = nil
                loadFailure = PresentedFailure(
                    code: "MISSING_CREDENTIAL",
                    message: "未登录，无法读取当前版本正文。",
                    status: nil
                )
                return
            }
            loadingRevision = true
            defer { loadingRevision = false }
            do {
                let revision = try await api.revision(assetId: assetID, revisionId: headID)
                try Task.checkCancellation()
                model.revisions.record(revision)
                loadedRevision = revision
                applyPromptIfAvailable(revision, asset: asset)
            } catch is CancellationError {
                return
            } catch {
                loadedRevision = nil
                loadFailure = HubFailureMap.present(error)
            }
        }
    }

    private func latestLocalRevision(assetID: String) -> Revision? {
        model.revisions.revisions
            .filter { $0.assetId.raw == assetID }
            .sorted { $0.createdAt.raw > $1.createdAt.raw }
            .first
    }

    private func applyPromptIfAvailable(_ revision: Revision, asset: Asset) {
        guard case .known(.prompt) = asset.kind, case let .prompt(content) = revision.content else { return }
        let oldValues = Dictionary(uniqueKeysWithValues: model.prompt.variables.map { ($0.name, $0.value) })
        model.prompt.applyTitle(asset.title)
        model.prompt.slug = asset.slug
        model.prompt.slugTouched = true
        model.prompt.summary = content.description ?? asset.description ?? ""
        model.prompt.body = content.body
        model.prompt.variables = content.variables.map {
            VariableDraft(
                name: $0.name,
                value: oldValues[$0.name] ?? "",
                required: $0.required,
                detail: $0.description,
                manual: false
            )
        }
        model.prompt.manualName = ""
        baseRevisionID = revision.id.raw
        isDirty = false
    }

    private func save() async {
        guard canSave else { return }
        savePhase = .saving
        saveFailure = nil

        if effectiveMode == .newPrompt, createdAssetID == nil {
            await model.createPrompt()
            createdAssetID = model.prompt.assetID
            if model.prompt.revisionSaved, let assetID = model.prompt.assetID {
                let revision = latestLocalRevision(assetID: assetID)
                loadedRevision = revision
                savedRevisionID = revision?.id.raw
                baseRevisionID = revision?.id.raw
                savePhase = .saved
                isDirty = false
            } else if model.prompt.assetID != nil {
                savePhase = .partial
                saveFailure = model.prompt.failure
            } else {
                savePhase = .failed
                saveFailure = model.prompt.failure
            }
            return
        }

        let assetID = createdAssetID ?? currentAsset?.id.raw
        guard let assetID else {
            savePhase = .failed
            saveFailure = PresentedFailure(code: "INVALID_REQUEST", message: "找不到要保存版本的资产。", status: nil)
            return
        }
        await saveRevision(assetID: assetID)
    }

    private func saveRevision(assetID: String) async {
        guard let api = model.session.api else {
            savePhase = createdAssetID == nil ? .failed : .partial
            saveFailure = PresentedFailure(code: "MISSING_CREDENTIAL", message: "未登录，草稿仍保留在界面中。", status: nil)
            return
        }
        let title = model.prompt.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let slug = model.prompt.slug.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = model.prompt.body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, PromptText.isSlug(slug), !body.isEmpty,
              model.prompt.variables.allSatisfy({ PromptText.isVariableName($0.name) })
        else {
            savePhase = createdAssetID == nil ? .failed : .partial
            saveFailure = PresentedFailure(
                code: "INVALID_REQUEST",
                message: "需要标题、合法 slug、非空正文和合法变量名；草稿未发送。",
                status: nil
            )
            return
        }

        model.prompt.syncVariablesFromBody()
        let description = model.prompt.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let variables = model.prompt.variables.map { variable in
            JSONValue.object([
                "name": .string(variable.name),
                "description": variable.detail.map(JSONValue.string) ?? .null,
                "required": .bool(variable.required),
            ])
        }
        let content = JSONValue.object([
            "kind": .string("prompt"),
            "description": description.isEmpty ? JSONValue.null : .string(description),
            "body": .string(body),
            "variables": .array(variables),
        ])
        let base = baseRevisionID ?? currentAsset?.headRevisionId?.raw

        do {
            let revision = try await api.createRevision(
                assetId: assetID,
                request: CreateRevisionRequest(baseRevisionId: base, content: content),
                idempotencyKey: UUID().uuidString
            )
            model.revisions.record(revision)
            loadedRevision = revision
            createdAssetID = assetID
            savedRevisionID = revision.id.raw
            baseRevisionID = revision.id.raw
            savePhase = .saved
            isDirty = false
            model.browser.selectedID = assetID
            await model.browser.load()
        } catch {
            savePhase = savedRevisionID == nil && baseRevisionID == nil ? .partial : .failed
            saveFailure = HubFailureMap.present(error)
        }
    }

    private func applyFocus(_ target: HubFocusTarget?) {
        switch target {
        case .promptTitle:
            focus = .promptTitle
        case .promptBody:
            focus = .promptBody
        case .variableValue:
            if let name = model.prompt.variables.first?.name {
                focus = .variable(name)
            }
        default:
            break
        }
    }

    private func kindTitleFromRaw(_ raw: String) -> String {
        AssetKind(rawValue: raw).map(kindTitle) ?? raw
    }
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

/// Shared editor for an existing asset. All remote reads and writes go through
/// AssetEditorModel so test and live sessions expose the same editing contract.
private struct UnifiedAssetEditorView: View {
    @Environment(\.hubPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: HubFieldFocus?
    @State private var showsPreview = false
    @State private var metadataStatus: String?
    @State private var revisionStatus: String?
    @State private var variableFailure: PresentedFailure?
    @State private var manualVariableName = ""

    let model: AppModel
    let assetID: String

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
        .frame(minWidth: 680, idealWidth: 820, minHeight: 620, idealHeight: 740)
        .background(palette.background)
        .navigationTitle(editor.asset.map { "编辑 \($0.title)" } ?? "编辑资产")
        .task(id: assetID) {
            metadataStatus = nil
            revisionStatus = nil
            await editor.load(assetID: assetID)
        }
        .onChange(of: model.focusToken) { _, _ in
            if model.focus == .promptBody { focus = .promptBody }
            if model.focus == .promptTitle { focus = .promptTitle }
        }
        .onChange(of: editor.body) { _, _ in
            guard editor.asset?.kind.raw == AssetKind.prompt.rawValue else { return }
            addMissingPromptVariableDefinitions()
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text(editor.asset.map { "\($0.kind.raw.capitalized) / \($0.slug) / 编辑草稿" } ?? "资产 / 编辑草稿")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                Text(editor.asset.map { "编辑 \($0.title)" } ?? "编辑资产")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(palette.text)
                    .accessibilityAddTraits(.isHeader)
                Text("元数据更新与不可变 Revision 是两次独立操作。保存不绑定、不部署，也不等于安装。")
                    .font(.callout)
                    .foregroundStyle(palette.secondaryText)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 8) {
                if editor.isSaving {
                    HubBadge(title: "正在保存", tone: .info, systemImage: "arrow.triangle.2.circlepath")
                } else if editor.revisionSaved {
                    HubBadge(title: "新版本已保存", tone: .success, systemImage: "checkmark.circle")
                } else {
                    HubBadge(title: editor.isDirty ? "未保存" : "已读取", tone: editor.isDirty ? .warning : .neutral)
                }
                HStack {
                    Button("关闭") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("保存元数据") { Task { await saveMetadata() } }
                        .disabled(!canMutate)
                    Button("保存为新版本") { Task { await saveRevision() } }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.accent)
                        .disabled(!canSaveRevision)
                        .keyboardShortcut("s", modifiers: .command)
                }
            }
        }
        .padding(18)
        .background(palette.surface)
    }

    @ViewBuilder
    private var content: some View {
        if editor.phase == .loading && editor.asset == nil {
            ProgressView("正在读取资产与当前 Head…")
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(40)
        } else if let asset = editor.asset {
            metadataEditor(asset)
            if supportsTextBody(asset) {
                bodyEditor(asset)
            } else {
                HubEmptyState(
                    systemImage: "doc.badge.ellipsis",
                    title: "此内容没有可编辑的文本映射",
                    message: "真实 content 保持只读；不会把未知类型转换为 Prompt 或生成空正文。"
                )
            }
            if asset.kind.raw == AssetKind.prompt.rawValue {
                promptVariablesEditor
            }
            revisionSection(asset)
        } else {
            HubEmptyState(
                systemImage: "exclamationmark.triangle",
                title: "无法读取资产",
                message: "读取失败与空内容分开显示。请根据错误码重试；不会用本地示例替代远端资产。"
            ) {
                HubAction(title: "重试", label: "重新读取资产和 Head", role: .secondary) {
                    Task { await editor.load(assetID: assetID) }
                }
            }
        }
    }

    private func metadataEditor(_ asset: Asset) -> some View {
        HubSection(title: "资产元数据", label: "资产元数据编辑") {
            HubField(title: "标题", text: Bindable(editor).title, focus: $focus, target: .promptTitle)
            HubField(title: "Slug", text: Bindable(editor).slug, focus: $focus, target: .promptSlug)
            HubField(title: "描述", text: Bindable(editor).summary, focus: $focus, target: .promptSummary)
            TextField("标签（逗号分隔）", text: Bindable(editor).tagsText)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("资产标签，逗号分隔")
            Toggle("收藏", isOn: Bindable(editor).favorite)
                .toggleStyle(.checkbox)
            Text("Asset ID \(asset.id.raw) · 当前 Head \(asset.headRevisionId?.raw ?? "无")")
                .font(.caption.monospaced())
                .foregroundStyle(palette.secondaryText)
                .textSelection(.enabled)
            if let metadataStatus {
                Text(metadataStatus)
                    .font(.caption)
                    .foregroundStyle(palette.success)
            }
        }
    }

    @ViewBuilder
    private func bodyEditor(_ asset: Asset) -> some View {
        HubSection(title: showsPreview ? "正文预览" : bodyTitle(asset), label: "Revision 正文编辑区") {
            if asset.kind.raw == AssetKind.prompt.rawValue {
                Picker("编辑器模式", selection: $showsPreview) {
                    Text("正文").tag(false)
                    Text("预览").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 260)
            }
            if showsPreview {
                Text(editor.body)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, minHeight: 280, alignment: .topLeading)
                    .padding(10)
                    .background(palette.field, in: RoundedRectangle(cornerRadius: 6))
            } else {
                TextEditor(text: Bindable(editor).body)
                    .font(.body.monospaced())
                    .foregroundStyle(palette.text)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .frame(minHeight: 280)
                    .background(palette.field, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(focus == .promptBody ? palette.focus : palette.controlBorder))
                    .focused($focus, equals: .promptBody)
                    .accessibilityLabel(bodyTitle(asset))
            }
            Text(asset.kind.raw == AssetKind.skill.rawValue
                ? "仅编辑已内联的 SKILL.md；其余文件、digest 与包结构保留在真实 content 中。"
                : "正文保存在原有完整 content 中。其他类型专属字段不会被静默删除或转换。")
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
                                .toggleStyle(.checkbox)
                        }
                        TextField("变量说明", text: promptDescriptionBinding(name), axis: .vertical)
                            .textFieldStyle(.roundedBorder)
                            .lineLimit(1...3)
                    }
                    .padding(8)
                    .background(palette.subtleSurface, in: RoundedRectangle(cornerRadius: 6))
                }
            }
            HStack {
                TextField("添加未使用变量", text: $manualVariableName)
                    .textFieldStyle(.roundedBorder)
                Button("添加") { addManualPromptVariable() }
                    .disabled(manualVariableName.isEmpty)
            }
        }
    }

    private func revisionSection(_ asset: Asset) -> some View {
        HubSection(title: "版本与保存", label: "Revision 保存状态") {
            LabeledContent("基础版本") {
                Text(editor.baseRevisionID ?? "无")
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
            Text(HubClientGap.revisionCreateBody)
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
            Text("服务端以打开草稿时的 Head 检查并发。保存成功后 FollowLatest 绑定才具有推进语义；Pinned 保持固定版本。")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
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
            HStack {
                Spacer()
                Button("刷新资产与 Head") { Task { await refresh() } }
                    .disabled(editor.isSaving || editor.phase == .loading)
            }
            Text(asset.headRevisionId?.raw == editor.baseRevisionID
                ? "列表 Head 与编辑基础一致。"
                : "列表 Head 与编辑基础不同；保存可能返回冲突，草稿不会被覆盖。")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
        }
    }

    private var canMutate: Bool {
        editor.asset != nil && editor.phase != .loading && !editor.isSaving
    }

    private var canSaveRevision: Bool {
        canMutate && editor.isDirty && editor.content != nil && editor.asset.map(supportsTextBody) == true
    }

    private func supportsTextBody(_ asset: Asset) -> Bool {
        switch asset.kind.raw {
        case AssetKind.prompt.rawValue, AssetKind.command.rawValue,
             AssetKind.rule.rawValue, AssetKind.skill.rawValue:
            return true
        default:
            return false
        }
    }

    private func bodyTitle(_ asset: Asset) -> String {
        asset.kind.raw == AssetKind.skill.rawValue ? "SKILL.md 正文" : "\(asset.kind.raw.capitalized) 正文"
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
        guard canSaveRevision else { return }
        metadataStatus = nil
        revisionStatus = nil
        variableFailure = nil
        if editor.asset?.kind.raw == AssetKind.prompt.rawValue {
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
        guard case var .object(root)? = editor.content else { return [] }
        if root["variables"] == nil { root["variables"] = .array([]) }
        guard case let .array(values)? = root["variables"] else { return [] }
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

private enum AssetSavePhase: Equatable {
    case idle
    case saving
    case saved
    case partial
    case failed
}
