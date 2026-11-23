import AgentHubContract
import AgentHubUI
import SwiftUI

/// Asset browsing, read-only details, Prompt use, and access to type-specific editors.
/// Every row comes from `model.browser.assets`; no prototype assets are synthesized.
struct AssetLibraryView: View {
    @Environment(\.hubPalette) private var palette
    @FocusState private var focus: HubFieldFocus?

    @State private var filter = AssetLibraryFilter.all
    @State private var detailTab = AssetDetailTab.content
    @State private var editorRequest: AssetEditorRequest?
    @State private var promptUseRequest: PromptUseRequest?
    @State private var revisionCache: [String: Revision] = [:]
    @State private var revisionFailures: [String: PresentedFailure] = [:]
    @State private var loadingRevisionAssetID: String?

    private let model: AppModel

    init(model: AppModel) {
        self.model = model
    }

    var body: some View {
        HStack(spacing: 0) {
            browserColumn
                .frame(minWidth: 260, idealWidth: 300, maxWidth: 340)
            Divider().overlay(palette.separator)
            detailColumn
                .frame(minWidth: 420, maxWidth: .infinity)
            Divider().overlay(palette.separator)
            inspectorColumn
                .frame(minWidth: 220, idealWidth: 250, maxWidth: 280)
        }
        .background(palette.background)
        .navigationTitle("资产库")
        .task(id: revisionTaskID) {
            await loadSelectedRevision()
        }
        .onChange(of: model.focusToken) { _, _ in
            applyFocus(model.focus)
        }
        .sheet(item: $editorRequest) { request in
            AssetEditorView(model: model, request: request)
        }
        .sheet(item: $promptUseRequest) { request in
            PromptUseSheet(model: model, asset: request.asset, revision: request.revision)
        }
    }

    private var browserColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("资产库")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(palette.text)
                        .accessibilityAddTraits(.isHeader)
                    Text("\(model.browser.assets.count) 个已加载资产")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer()
                Menu {
                    Button("新建 Prompt") { editorRequest = .newPrompt }
                    ForEach([AssetKind.command, .skill, .rule], id: \.self) { kind in
                        Button("新建 \(kindTitle(kind))（受限）") {
                            editorRequest = .unsupportedNew(kind)
                        }
                    }
                } label: {
                    Label("新建资产", systemImage: "plus")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(palette.accentText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(palette.accent, in: RoundedRectangle(cornerRadius: 6))
                }
                .menuStyle(.borderlessButton)
                .accessibilityLabel("新建资产；Prompt 可用，其他类型显示受限状态")
            }

            Picker("资产类型", selection: Bindable(model.browser).kind) {
                ForEach(AssetKind.allCases, id: \.self) { kind in
                    Text(shortKindTitle(kind)).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("资产类型")
            .onChange(of: model.browser.kind) { _, _ in
                Task { await model.browser.load() }
            }

            VStack(alignment: .leading, spacing: 6) {
                HubField(title: "搜索", text: Bindable(model.browser).query, focus: $focus, target: .search)
                    .onSubmit { Task { await model.browser.load() } }
                Text("搜索标题、描述和版本正文，不包含 slug。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                HubAction(
                    title: model.browser.phase == .loading ? "正在搜索" : "搜索当前类型",
                    label: "搜索当前类型资产",
                    enabled: model.browser.phase != .loading,
                    role: .secondary,
                    systemImage: "magnifyingglass"
                ) {
                    Task { await model.browser.load() }
                }
            }

            Picker("列表筛选", selection: $filter) {
                Text("全部").tag(AssetLibraryFilter.all)
                Text("收藏").tag(AssetLibraryFilter.favorites)
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("资产列表筛选")

            if let failure = model.browser.failure {
                HubErrorBanner(failure: failure)
            }

            Group {
                if model.browser.phase == .loading {
                    ProgressView("正在读取资产…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel("正在读取资产")
                } else if filteredAssets.isEmpty {
                    HubEmptyState(
                        systemImage: model.browser.phase == .failed ? "exclamationmark.triangle" : "tray",
                        title: emptyTitle,
                        message: emptyMessage
                    ) {
                        if model.browser.phase == .failed {
                            HubAction(title: "重试", label: "重新读取资产", role: .secondary) {
                                Task { await model.browser.load() }
                            }
                        }
                    }
                    .frame(maxHeight: .infinity)
                } else {
                    List(selection: Bindable(model.browser).selectedID) {
                        ForEach(filteredAssets, id: \.id.raw) { asset in
                            AssetLibraryRow(asset: asset)
                                .tag(asset.id.raw)
                        }
                    }
                    .listStyle(.inset)
                    .scrollContentBackground(.hidden)
                    .accessibilityLabel("资产列表")
                    .accessibilityHint("使用上下箭头选择资产")
                }
            }
            .frame(maxHeight: .infinity)

            if model.browser.nextCursor != nil {
                HubAction(
                    title: model.browser.phase == .loading ? "正在加载" : "加载更多",
                    label: "加载更多资产",
                    enabled: model.browser.phase != .loading,
                    role: .quiet
                ) {
                    Task { await model.browser.loadMore() }
                }
            } else {
                Text(model.browser.assets.isEmpty ? "尚无列表数据" : "当前页已加载完毕")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .padding(14)
        .background(palette.background)
    }

    @ViewBuilder
    private var detailColumn: some View {
        if let asset = selectedAsset {
            VStack(alignment: .leading, spacing: 0) {
                detailHeader(asset)
                Divider().overlay(palette.separator)
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        switch detailTab {
                        case .content:
                            contentTab(asset)
                        case .variables:
                            variablesTab(asset)
                        case .bindings:
                            bindingsTab(asset)
                        case .compatibility:
                            compatibilityTab(asset)
                        }
                    }
                    .padding(18)
                }
                .background(palette.background)
            }
        } else {
            HubEmptyState(
                systemImage: "square.stack.3d.up",
                title: "选择一个资产",
                message: "从左侧真实资产列表选择一项以查看元数据和可用内容。远端正文或绑定不可读取时会明确标注未接入。"
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.background)
        }
    }

    private func detailHeader(_ asset: Asset) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(kindTitleFromRaw(asset.kind.raw)) / \(asset.slug)")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(asset.title)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(palette.text)
                        .accessibilityAddTraits(.isHeader)
                    Text(asset.description ?? "没有描述")
                        .font(.callout)
                        .foregroundStyle(palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                HStack {
                    HubAction(title: "编辑", label: "编辑 \(asset.title)", role: .secondary) {
                        editorRequest = .existing(asset.id.raw)
                    }
                    if case .known(.prompt) = asset.kind {
                        HubAction(title: "使用 Prompt", label: "填写变量并使用 \(asset.title)", systemImage: "doc.on.doc") {
                            promptUseRequest = PromptUseRequest(asset: asset, revision: selectedRevision)
                        }
                    }
                }
            }
            HStack {
                if asset.favorite {
                    HubBadge(title: "已收藏", tone: .accent, systemImage: "star.fill")
                }
                HubBadge(
                    title: asset.headRevisionId.map { "Head \($0.raw)" } ?? "无 Head",
                    tone: asset.headRevisionId == nil ? .warning : .neutral
                )
                if selectedRevision != nil {
                    HubBadge(title: "正文已读取", tone: .success)
                } else {
                    HubBadge(title: "正文未接入或不可读", tone: .warning)
                }
            }
            Picker("资产详情", selection: $detailTab) {
                Text("正文").tag(AssetDetailTab.content)
                Text("变量").tag(AssetDetailTab.variables)
                Text("绑定").tag(AssetDetailTab.bindings)
                Text("兼容性").tag(AssetDetailTab.compatibility)
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("资产详情标签")
        }
        .padding(18)
        .background(palette.surface)
    }

    @ViewBuilder
    private func contentTab(_ asset: Asset) -> some View {
        if loadingRevisionAssetID == asset.id.raw {
            ProgressView("正在读取当前版本…")
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(36)
        } else if let revision = selectedRevision {
            versionHeading(asset: asset, revision: revision)
            revisionContent(revision, asset: asset)
        } else {
            HubEmptyState(
                systemImage: "doc.text.magnifyingglass",
                title: asset.headRevisionId == nil ? "没有可读取的 Head" : "远端正文不可用",
                message: revisionUnavailableMessage(asset)
            ) {
                if asset.headRevisionId != nil {
                    HubAction(title: "重试读取", label: "重新读取当前版本", role: .secondary) {
                        Task { await loadSelectedRevision(force: true) }
                    }
                }
            }
            if let failure = revisionFailures[asset.id.raw] {
                HubErrorBanner(failure: failure)
            }
        }
    }

    private func versionHeading(asset: Asset, revision: Revision) -> some View {
        HStack {
            Text("版本正文")
                .font(.headline)
                .foregroundStyle(palette.text)
            HubBadge(
                title: revision.id.raw == asset.headRevisionId?.raw ? "Head \(revision.id.raw)" : "本次会话版本 \(revision.id.raw)",
                tone: revision.id.raw == asset.headRevisionId?.raw ? .success : .info
            )
            Spacer()
            Text("只读")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func revisionContent(_ revision: Revision, asset: Asset) -> some View {
        switch revision.content {
        case let .prompt(prompt):
            HubSection(title: "prompt.md", label: "Prompt 当前版本正文") {
                readOnlyBody(prompt.body, label: "Prompt 正文")
                if prompt.variables.isEmpty {
                    Text("此版本没有变量定义。")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(prompt.variables, id: \.name) { variable in
                                HubBadge(
                                    title: "{{\(variable.name)}} · \(variable.required ? "必填" : "可选")",
                                    tone: variable.required ? .accent : .neutral
                                )
                            }
                        }
                    }
                    .accessibilityLabel("Prompt 正文变量")
                }
                Text("使用 Prompt 时只做一次字面替换；变量值不会再次解析，正文也不会在 Agent Hub 中执行。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case let .command(command):
            HubSection(title: "Command · \(command.callName)", label: "Command 当前版本内容") {
                readOnlyBody(command.body, label: "Command 正文")
                detailText("argumentHint", command.argumentHint ?? "null")
                detailText("invocation", command.invocation)
                detailText("disableModelInvocation", String(command.disableModelInvocation))
                detailText("参数", command.parameters.isEmpty ? "无" : command.parameters.map { "\($0.name): \($0.valueType)，\($0.required ? "必填" : "可选")" }.joined(separator: "\n"))
            }
        case let .skill(skill):
            HubSection(title: "Skill 包", label: "Skill 当前版本内容") {
                Text(skill.description)
                    .foregroundStyle(palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                Text("\(skill.files.count) 个真实文件记录。Skill 不是单段 Prompt 正文。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                ForEach(skill.files, id: \.relativePath) { file in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.relativePath).font(.body.monospaced())
                        Text(verbatim: "\(file.byteLength) bytes · \(file.mediaType) · executable=\(file.executable)")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        case let .rule(rule):
            HubSection(title: "Rule 正文与条件", label: "Rule 当前版本内容") {
                readOnlyBody(rule.body, label: "Rule 正文")
                detailText("pathPatterns", rule.pathPatterns.joined(separator: "\n"))
                detailText("matchBase", rule.matchBase.raw)
                detailText("triggerEvents", rule.triggerEvents.map(\.raw).joined(separator: ", "))
                detailText("targets", rule.targets.map { "\($0.product.raw): \($0.nativeEntry)" }.joined(separator: "\n"))
            }
        case let .unknown(raw):
            HubEmptyState(title: "未知内容类型 \(raw)", message: "当前客户端没有该类型的内容解码与展示能力，未进行格式转换。")
        }

        if revision.kind.raw != asset.kind.raw {
            HubErrorBanner(failure: PresentedFailure(
                code: "KIND_MISMATCH",
                message: "资产类型与返回版本类型不一致；界面保留原始类型，不静默转换。",
                status: nil
            ))
        }
    }

    @ViewBuilder
    private func variablesTab(_ asset: Asset) -> some View {
        if let revision = selectedRevision {
            switch revision.content {
            case let .prompt(prompt):
                HubSection(title: "Prompt 变量", label: "当前版本 Prompt 变量") {
                    if prompt.variables.isEmpty {
                        Text("此版本没有变量定义。").foregroundStyle(palette.secondaryText)
                    } else {
                        ForEach(prompt.variables, id: \.name) { variable in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("{{\(variable.name)}}").font(.body.monospaced().weight(.semibold))
                                    Spacer()
                                    HubBadge(title: variable.required ? "必填" : "可选", tone: variable.required ? .accent : .neutral)
                                }
                                Text(variable.description ?? "没有变量说明")
                                    .font(.callout)
                                    .foregroundStyle(palette.secondaryText)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            case let .command(command):
                HubSection(title: "Command 参数", label: "Command 参数定义") {
                    if command.parameters.isEmpty {
                        Text("此 Command 没有 parameters。").foregroundStyle(palette.secondaryText)
                    } else {
                        ForEach(command.parameters, id: \.name) { parameter in
                            Text("\(parameter.name) · \(parameter.valueType) · \(parameter.required ? "必填" : "可选")\n\(parameter.description ?? "没有说明")")
                                .foregroundStyle(palette.text)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            case let .skill(skill):
                HubSection(title: "Skill 语义与扩展", label: "Skill 语义定义") {
                    detailText("invocation", skill.requiredSemantics.invocation.raw)
                    detailText("toolAuthorization", String(skill.requiredSemantics.toolAuthorization))
                    detailText("subAgent", String(skill.requiredSemantics.subAgent))
                    detailText("dynamicPreprocess", String(skill.requiredSemantics.dynamicPreprocess))
                    detailText("optionalExtensions", skill.optionalExtensions.isEmpty ? "无" : skill.optionalExtensions.map(\.key).joined(separator: ", "))
                }
            case let .rule(rule):
                HubSection(title: "Rule 条件", label: "Rule 条件定义") {
                    detailText("pathPatterns", rule.pathPatterns.joined(separator: "\n"))
                    detailText("matchBase", rule.matchBase.raw)
                    detailText("triggerEvents", rule.triggerEvents.map(\.raw).joined(separator: ", "))
                    detailText("scope", rule.scope.raw)
                }
            case .unknown:
                HubEmptyState(title: "变量与条件不可用", message: "未知内容类型没有已解码的变量或条件模型。")
            }
        } else {
            HubEmptyState(title: "变量与条件未读取", message: revisionUnavailableMessage(asset))
        }
    }

    private func bindingsTab(_ asset: Asset) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HubSection(title: "已有绑定与订阅", label: "已有绑定读取状态") {
                HubBadge(title: "列表未接入", tone: .warning, systemImage: "minus.circle")
                Text("AppModel / HubAPI 没有按资产列出 binding 或 deviceSubscription 的接口，因此这里不显示数量、目标、范围、Pinned / Follow latest 或订阅状态。BindingModel 只保存最近一次创建结果，不能当作远端列表。")
                    .font(.callout)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HubSection(title: "创建绑定记录", label: "为选中资产创建绑定") {
                Text("此操作只调用现有 BindingModel.submit。绑定被接受不等于写入本机配置，也不等于 Agent 已安装或完成运行验证。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Picker("范围", selection: Bindable(model.binding).scope) {
                    Text("项目").tag("project")
                    Text("用户").tag("user")
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("绑定范围")
                Picker("产品", selection: Bindable(model.binding).product) {
                    Text("Claude").tag("claude")
                    Text("Grok").tag("grok")
                    Text("Codex").tag("codex")
                    Text("Antigravity").tag("antigravity")
                }
                .accessibilityLabel("绑定产品")
                if model.binding.scope == "project" {
                    HubField(title: "项目 ID", text: Bindable(model.binding).projectID, focus: $focus, target: .projectID)
                }
                HubField(title: "nativeEntry", text: Bindable(model.binding).nativeEntry, focus: $focus, target: .nativeEntry)
                if model.binding.accepted, let bindingID = model.binding.bindingID {
                    Label("已接受绑定 \(bindingID)。不是已安装。", systemImage: "link")
                        .foregroundStyle(palette.success)
                        .accessibilityLabel("绑定已接受，不是已安装")
                }
                if let failure = model.binding.failure {
                    HubErrorBanner(failure: failure)
                }
                HubAction(title: "提交绑定", label: "为 \(asset.title) 提交绑定记录") {
                    Task { await model.binding.submit(assetID: asset.id.raw) }
                }
            }
        }
    }

    private func compatibilityTab(_ asset: Asset) -> some View {
        HubSection(title: "目标能力与验证", label: "资产目标兼容性") {
            HubBadge(title: "实机验证未接入", tone: .neutral)
            Text("下列仅说明当前界面已有的真实操作或明确限制，不是服务端兼容性矩阵，也不代表部署、发现或运行验证已通过。")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if case .known(.prompt) = asset.kind {
                capabilityRow("Agent Hub 剪贴板", "可用", "填写必填变量后，通过 PromptDraftModel 字面替换并复制；不会安装。", tone: .success)
                capabilityRow("其他 Agent 原生入口", "未接入", "没有等价入口或兼容性证据时不推断能力。", tone: .neutral)
            } else {
                capabilityRow("正文 / 包读取", selectedRevision == nil ? "未读取" : "只读", "仅展示已解码的真实 revision content。", tone: selectedRevision == nil ? .warning : .info)
                capabilityRow("类型专属创建与编辑", "受限", "需要完整内容模型；不会转换为 Prompt。", tone: .warning)
                capabilityRow("Agent 部署与运行验证", "未验证", "请在部署流程中分别检查计划、回执、发现和运行状态。", tone: .neutral)
            }
        }
    }

    private func capabilityRow(_ title: String, _ status: String, _ detail: String, tone: HubBadgeTone) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(palette.secondaryText)
            }
            Spacer()
            HubBadge(title: status, tone: tone)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var inspectorColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("详细信息")
                    .font(.headline)
                    .foregroundStyle(palette.text)
                    .accessibilityAddTraits(.isHeader)
                if let asset = selectedAsset {
                    metadataRow("资产 ID", asset.id.raw)
                    metadataRow("Slug", asset.slug)
                    metadataRow("类型", asset.kind.raw)
                    metadataRow("收藏", asset.favorite ? "是" : "否")
                    metadataRow("Head", asset.headRevisionId?.raw ?? "无")
                    metadataRow("标签", asset.tags.isEmpty ? "无" : asset.tags.joined(separator: ", "))
                    metadataRow("来源", asset.source.map { "\($0.name)\($0.externalId.map { " · \($0)" } ?? "")" } ?? "无来源记录")
                    metadataRow("创建时间", asset.createdAt.raw)
                    metadataRow("更新时间", asset.updatedAt.raw)
                    if let revision = selectedRevision {
                        metadataRow("已读 Revision", revision.id.raw)
                        metadataRow("基础 Revision", revision.baseRevisionId?.raw ?? "无")
                        metadataRow("Digest", revision.contentDigest.raw)
                    }
                    Text("时间戳与 ID 按服务端返回值原样展示。没有 Digest、基础版本或来源时不会补造。")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("尚未选择资产。")
                        .font(.callout)
                        .foregroundStyle(palette.secondaryText)
                }
            }
            .padding(16)
        }
        .background(palette.surface)
    }

    private func metadataRow(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
            Text(value)
                .font(.callout)
                .foregroundStyle(palette.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title)：\(value)")
    }

    private func readOnlyBody(_ body: String, label: String) -> some View {
        Text(body)
            .font(.body.monospaced())
            .foregroundStyle(palette.text)
            .textSelection(.enabled)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.field, in: RoundedRectangle(cornerRadius: 6))
            .accessibilityLabel(label)
    }

    private func detailText(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.monospaced()).foregroundStyle(palette.secondaryText)
            Text(value.isEmpty ? "无" : value)
                .font(.callout)
                .foregroundStyle(palette.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var selectedAsset: Asset? {
        guard let selectedID = model.browser.selectedID else { return nil }
        return model.browser.assets.first(where: { $0.id.raw == selectedID })
    }

    private var selectedRevision: Revision? {
        guard let asset = selectedAsset, let headID = asset.headRevisionId?.raw else { return nil }
        if let editorHead = model.editor.headRevision,
           model.editor.assetID == asset.id.raw,
           editorHead.id.raw == headID {
            return editorHead
        }
        if let localHead = model.revisions.revisions.first(where: {
            $0.assetId.raw == asset.id.raw && $0.id.raw == headID
        }) {
            return localHead
        }
        return revisionCache[headID]
    }

    private var filteredAssets: [Asset] {
        switch filter {
        case .all:
            return model.browser.assets
        case .favorites:
            return model.browser.assets.filter(\.favorite)
        }
    }

    private var revisionTaskID: String {
        guard let asset = selectedAsset else { return "none" }
        return "\(asset.id.raw)-\(asset.headRevisionId?.raw ?? "no-head")"
    }

    private var emptyTitle: String {
        if model.browser.phase == .failed { return "资产读取失败" }
        if filter == .favorites, !model.browser.assets.isEmpty { return "当前页没有收藏资产" }
        if !model.browser.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "没有匹配结果" }
        return "此类型还没有资产"
    }

    private var emptyMessage: String {
        if model.browser.phase == .failed { return "没有以空列表替代失败结果。请检查错误后重试。" }
        if filter == .favorites, !model.browser.assets.isEmpty { return "筛选只作用于 model.browser.assets 已加载的数据；切回全部可查看当前页。" }
        return "当前查询没有返回资产。可更改类型、搜索词，或新建 Prompt。"
    }

    private func revisionUnavailableMessage(_ asset: Asset) -> String {
        if asset.headRevisionId == nil {
            return "资产只有元数据且没有 headRevisionId，不能展示或复制正文。"
        }
        if revisionFailures[asset.id.raw] != nil {
            return "当前版本读取失败。不会以 PromptDraftModel 的本地草稿冒充远端正文。"
        }
        if model.editor.failure != nil {
            return "当前版本读取失败。不会以本地草稿或较旧版本冒充远端 Head。"
        }
        return "尚未取得当前 Head 的 revision content。可重试读取；绑定列表与正文读取是不同能力。"
    }

    private func loadSelectedRevision(force: Bool = false) async {
        guard let asset = selectedAsset else { return }
        guard let headID = asset.headRevisionId?.raw else { return }
        if !force {
            let hasLocalHead = model.revisions.revisions.contains {
                $0.assetId.raw == asset.id.raw && $0.id.raw == headID
            }
            if hasLocalHead || revisionCache[headID] != nil { return }
        }
        loadingRevisionAssetID = asset.id.raw
        revisionFailures[asset.id.raw] = nil
        defer {
            if loadingRevisionAssetID == asset.id.raw {
                loadingRevisionAssetID = nil
            }
        }

        if model.editor.assetID == asset.id.raw, model.editor.isDirty {
            await model.editor.refresh()
        } else {
            await model.editor.load(assetID: asset.id.raw)
        }
        guard !Task.isCancelled else { return }
        if let revision = model.editor.headRevision,
           model.editor.assetID == asset.id.raw,
           revision.id.raw == headID {
            revisionCache[revision.id.raw] = revision
            model.revisions.record(revision)
        } else if let failure = model.editor.failure {
            revisionFailures[asset.id.raw] = failure
        }
    }

    private func applyFocus(_ target: HubFocusTarget?) {
        switch target {
        case .search:
            focus = .search
        case .binding:
            detailTab = .bindings
            focus = model.binding.scope == "project" ? .projectID : .nativeEntry
        default:
            break
        }
    }

    private func kindTitleFromRaw(_ raw: String) -> String {
        AssetKind(rawValue: raw).map(kindTitle) ?? raw
    }

    private func shortKindTitle(_ kind: AssetKind) -> String {
        switch kind {
        case .command: return "Command"
        case .skill: return "Skill"
        case .prompt: return "Prompt"
        case .rule: return "Rule"
        }
    }
}

private enum AssetLibraryFilter: Hashable {
    case all
    case favorites
}

private enum AssetDetailTab: Hashable {
    case content
    case variables
    case bindings
    case compatibility
}

private struct PromptUseRequest: Identifiable {
    let asset: Asset
    let revision: Revision?

    var id: String { asset.id.raw }
}

private struct AssetLibraryRow: View {
    @Environment(\.hubPalette) private var palette
    let asset: Asset

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(asset.title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(palette.text)
                    .lineLimit(2)
                Spacer(minLength: 2)
                if asset.favorite {
                    Image(systemName: "star.fill")
                        .font(.caption)
                        .foregroundStyle(palette.accent)
                        .accessibilityLabel("已收藏")
                }
            }
            Text(asset.slug)
                .font(.caption.monospaced())
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
            if let description = asset.description, !description.isEmpty {
                Text(description)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(asset.kind.raw) \(asset.title)，标识 \(asset.slug)\(asset.favorite ? "，已收藏" : "")")
        .accessibilityAddTraits(.isButton)
    }
}

/// A real Prompt variable-fill and clipboard workflow. It never copies an unread remote body.
private struct PromptUseSheet: View {
    @Environment(\.hubPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: HubFieldFocus?
    @State private var prepared = false
    @State private var attemptedCopy = false

    let model: AppModel
    let asset: Asset
    let revision: Revision?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("使用 Prompt")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(palette.text)
                        .accessibilityAddTraits(.isHeader)
                    Text("\(asset.title) · \(asset.slug)")
                        .font(.callout)
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer()
                HubAction(title: "关闭", label: "关闭 Prompt 使用窗口", role: .secondary) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(18)
            .background(palette.surface)
            Divider().overlay(palette.separator)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let prompt = promptContent {
                        HubSection(title: "原始正文", label: "Prompt 原始正文，只读") {
                            Text(prompt.body)
                                .font(.body.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                                .background(palette.field, in: RoundedRectangle(cornerRadius: 6))
                                .accessibilityLabel("Prompt 原始正文")
                            Text("来自 Revision \(revision?.id.raw ?? "未知")；只读展示，不在这里修改版本。")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                        }

                        HubSection(title: "填写变量", label: "填写 Prompt 变量") {
                            if model.prompt.variables.isEmpty {
                                Text("此 Prompt 没有变量，可直接复制。")
                                    .foregroundStyle(palette.secondaryText)
                            } else {
                                ForEach(model.prompt.variables) { variable in
                                    HubField(
                                        title: variable.required ? "\(variable.name)（必填）" : variable.name,
                                        text: valueBinding(variable.name),
                                        focus: $focus,
                                        target: .variable(variable.name)
                                    )
                                    if let detail = variable.detail {
                                        Text(detail)
                                            .font(.caption)
                                            .foregroundStyle(palette.secondaryText)
                                    }
                                }
                            }
                        }

                        HubSection(title: "复制预览", label: "字面替换后的 Prompt 预览") {
                            Text(model.prompt.render().text)
                                .font(.body.monospaced())
                                .textSelection(.enabled)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(palette.field, in: RoundedRectangle(cornerRadius: 6))
                                .accessibilityLabel("填写后的 Prompt 正文预览")
                            Text("只做一次字面替换，不执行正文。复制不是绑定、部署或安装。")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                        }
                    } else {
                        HubEmptyState(
                            systemImage: "doc.text.magnifyingglass",
                            title: "正文未接入，不能复制",
                            message: "当前没有此资产的可读取 revision content。界面没有把新建草稿的默认正文当成远端 Prompt，也不会复制空内容或编造变量。"
                        )
                    }

                    if attemptedCopy, let failure = model.prompt.failure {
                        HubErrorBanner(failure: failure)
                    }
                    if attemptedCopy, !model.prompt.copyBlocked.isEmpty {
                        Text("未复制。缺少必填变量：\(model.prompt.copyBlocked.joined(separator: ", "))")
                            .foregroundStyle(palette.error)
                            .accessibilityLabel("未复制，缺少必填变量 \(model.prompt.copyBlocked.joined(separator: "，"))")
                    } else if attemptedCopy, model.prompt.copyText != nil {
                        Label("已复制到剪贴板。这不是安装。", systemImage: "checkmark.circle")
                            .foregroundStyle(palette.success)
                            .accessibilityLabel("已复制到剪贴板，不是安装")
                    }

                    HStack {
                        Spacer()
                        HubAction(
                            title: "复制正文",
                            label: "复制填写后的 Prompt 正文",
                            enabled: promptContent != nil && prepared,
                            systemImage: "doc.on.doc"
                        ) {
                            attemptedCopy = true
                            model.prompt.requestCopy()
                            pasteCopiedText(model.prompt.copyText)
                        }
                    }
                }
                .padding(18)
            }
            .background(palette.background)
        }
        .frame(minWidth: 600, idealWidth: 700, minHeight: 580, idealHeight: 680)
        .background(palette.background)
        .task {
            prepareDraft()
        }
        .onChange(of: model.focusToken) { _, _ in
            if model.focus == .variableValue, let name = model.prompt.variables.first?.name {
                focus = .variable(name)
            }
        }
    }

    private var promptContent: PromptContent? {
        guard let revision, case let .prompt(content) = revision.content else { return nil }
        return content
    }

    private func prepareDraft() {
        guard !prepared, let content = promptContent else { return }
        let previousValues = Dictionary(uniqueKeysWithValues: model.prompt.variables.map { ($0.name, $0.value) })
        model.prompt.applyTitle(asset.title)
        model.prompt.slug = asset.slug
        model.prompt.slugTouched = true
        model.prompt.summary = content.description ?? asset.description ?? ""
        model.prompt.body = content.body
        model.prompt.variables = content.variables.map {
            VariableDraft(
                name: $0.name,
                value: previousValues[$0.name] ?? "",
                required: $0.required,
                detail: $0.description,
                manual: false
            )
        }
        model.prompt.manualName = ""
        attemptedCopy = false
        prepared = true
    }

    private func valueBinding(_ name: String) -> SwiftUI.Binding<String> {
        SwiftUI.Binding(
            get: { model.prompt.variables.first(where: { $0.name == name })?.value ?? "" },
            set: { model.prompt.updateValue(name: name, value: $0) }
        )
    }
}
