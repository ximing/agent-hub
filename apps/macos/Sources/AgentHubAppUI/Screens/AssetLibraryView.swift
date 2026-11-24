import AgentHubContract
import AgentHubUI
import SwiftUI

/// Read-only asset details, Prompt use, and access to type-specific editors.
/// MainView owns asset browsing and the technical Inspector; this view owns only the Detail content.
struct AssetLibraryView: View {
    @Environment(\.hubPalette) private var palette
    @FocusState private var focus: HubFieldFocus?

    @State private var copiedBody: String?
    @State private var detailTab = AssetDetailTab.content
    @State private var promptUseRequest: PromptUseRequest?
    @State private var revisionCache: [String: Revision] = [:]
    @State private var revisionFailures: [String: PresentedFailure] = [:]
    @State private var loadingRevisionAssetID: String?

    private let model: AppModel
    private let shell: HubShellState

    init(model: AppModel, shell: HubShellState) {
        self.model = model
        self.shell = shell
    }

    var body: some View {
        detailColumn
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.background)
            .navigationTitle("资产详情")
            .task(id: revisionTaskID) {
                await loadSelectedRevision()
            }
            .onChange(of: model.focusToken) { _, _ in
                applyFocus(model.focus)
            }
            .sheet(item: $promptUseRequest) { request in
                PromptUseSheet(model: model, asset: request.asset, revision: request.revision)
            }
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
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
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
                        .font(.system(size: 23, weight: .semibold))
                        .foregroundStyle(palette.text)
                        .accessibilityAddTraits(.isHeader)
                    Text(asset.description ?? "没有描述")
                        .font(.callout)
                        .foregroundStyle(palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                HStack {
                    HubAction(
                        title: asset.favorite ? "取消收藏" : "收藏",
                        label: asset.favorite ? "取消收藏当前资产" : "收藏当前资产",
                        enabled: !model.browser.updatingFavoriteIDs.contains(asset.id.raw),
                        role: .secondary,
                        systemImage: asset.favorite ? "star.fill" : "star"
                    ) {
                        Task { await model.browser.setFavorite(assetID: asset.id.raw, favorite: !asset.favorite) }
                    }
                    HubAction(title: "编辑", label: "编辑 \(asset.title)", role: .secondary) {
                        openAssetEditor(asset.id.raw, model: model, shell: shell, asSheet: true)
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
                    title: asset.headRevisionId.map { "Head \(shortRevisionID($0.raw))" } ?? "无 Head",
                    tone: asset.headRevisionId == nil ? .warning : .neutral
                )
                if selectedRevision != nil {
                    HubBadge(title: "正文已读取", tone: .success)
                } else {
                    HubBadge(title: "正文未接入或不可读", tone: .warning)
                }
            }
            HubSegmentedControl(
                title: "资产详情标签", selection: $detailTab,
                options: [("正文", .content), ("变量", .variables), ("绑定", .bindings), ("兼容性", .compatibility)]
            )
            .padding(.top, 5)
        }
        .padding(.horizontal, 24)
        .padding(.top, 22)
        .padding(.bottom, 16)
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
            Text("当前版本正文")
                .font(.headline)
                .foregroundStyle(palette.text)
            HubBadge(
                title: revision.id.raw == asset.headRevisionId?.raw ? "Head \(shortRevisionID(revision.id.raw))" : "本次会话版本 \(shortRevisionID(revision.id.raw))",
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
            VStack(alignment: .leading, spacing: 14) {
                HubSection(title: "prompt.md", label: "Prompt 当前版本正文") {
                    readOnlyBody(prompt.body, label: "Prompt 正文")
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("正文中的变量")
                            .font(.headline)
                            .foregroundStyle(palette.text)
                        Spacer()
                        Text("当前 Head 的变量定义")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                    }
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
                }

                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(palette.info)
                        .accessibilityHidden(true)
                    Text("使用 Prompt 时只做一次字面替换；变量值不会再次解析，正文也不会在 Agent Hub 中执行。")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.infoSurface, in: RoundedRectangle(cornerRadius: 6))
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

            HubSection(title: "创建绑定记录", label: "为选中资产创建绑定并订阅此 Mac") {
                Text("选择全局或一个项目，以及 Claude 或 Grok。应用填写 nativeEntry 并订阅这台 Mac。这不是安装。Prompt 只复制正文。技能门已开放，但这里不会写入 Agent 目录。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                HubSegmentedControl(title: "范围", selection: Bindable(model.binding).scope,
                    options: [("项目", "project"), ("用户", "user")])
                .accessibilityLabel("绑定范围")
                HubSelect(title: "产品", selection: Bindable(model.binding).product,
                    options: [("Claude", "claude"), ("Grok", "grok"), ("Codex", "codex"), ("Antigravity", "antigravity")])
                .accessibilityLabel("绑定产品")
                if model.binding.scope == "project" {
                    HubSelect(
                        title: "项目",
                        selection: Bindable(model.binding).projectID,
                        options: [("选择项目", "")] + model.projects.projects.map { ("\($0.name)", $0.id.raw) }
                    )
                    .accessibilityLabel("绑定项目")
                }
                Text(libraryPlannedInstallText(asset))
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                if let reason = libraryBindingBlockedReason(asset) {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(palette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if model.binding.accepted, let bindingID = model.binding.bindingID {
                    Label("已接受绑定 \(bindingID)。不是已安装。", systemImage: "link")
                        .foregroundStyle(palette.success)
                        .accessibilityLabel("绑定已接受，不是已安装")
                }
                if !model.binding.subscriptionStatus.isEmpty {
                    Text(model.binding.subscriptionStatus)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
                if let failure = model.binding.failure {
                    HubErrorBanner(failure: failure)
                }
                HubAction(
                    title: "创建绑定并订阅此 Mac",
                    label: "为 \(asset.title) 创建绑定并订阅此 Mac，不写入 Agent 目录",
                    enabled: libraryBindingBlockedReason(asset) == nil
                ) {
                    Task {
                        await model.projects.refreshProjects()
                        await model.binding.submitAndSubscribe(asset: asset)
                    }
                }
            }
            .task {
                await model.projects.refreshProjects()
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

    private func readOnlyBody(_ body: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Spacer()
                Button {
                    pasteCopiedText(body)
                    copiedBody = body
                } label: {
                    Label(copiedBody == body ? "已复制" : "复制正文", systemImage: copiedBody == body ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.accent)
                .accessibilityLabel("复制\(label)")
            }
            Text(body)
                .font(.body.monospaced())
                .foregroundStyle(palette.text)
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.field, in: RoundedRectangle(cornerRadius: 6))
                .accessibilityLabel(label)
        }
        .onChange(of: model.browser.selectedID) { _, _ in copiedBody = nil }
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

    private func shortRevisionID(_ raw: String) -> String {
        String(raw.prefix(8))
    }

    private var revisionTaskID: String {
        guard let asset = selectedAsset else { return "none" }
        return "\(asset.id.raw)-\(asset.headRevisionId?.raw ?? "no-head")"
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

        guard let api = model.session.api else { return }
        do {
            let revision = try await api.revision(assetId: asset.id.raw, revisionId: headID)
            try Task.checkCancellation()
            guard selectedAsset?.id == asset.id, selectedAsset?.headRevisionId?.raw == headID,
                  revision.assetId == asset.id, revision.id.raw == headID else { return }
            revisionCache[revision.id.raw] = revision
            model.revisions.record(revision)
        } catch {
            guard !Task.isCancelled else { return }
            revisionFailures[asset.id.raw] = HubFailureMap.presentRead(error)
        }
    }

    private func libraryPlannedInstallText(_ asset: Asset) -> String {
        guard case .known(.skill) = asset.kind else {
            if case .known(.prompt) = asset.kind {
                return "Prompt 只复制正文，没有安装路径。"
            }
            return "命令和规则仍关闭，这里不会写入 Agent 目录。"
        }
        if model.binding.scope == "user" {
            return "逻辑根 agentsUserSkills / \(asset.slug)。技能门已开放。这个界面仍不会写入该目录。"
        }
        let projectID = model.binding.projectID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !projectID.isEmpty, let directory = model.projects.rememberedDirectory(projectID: projectID) else {
            return "这台 Mac 还没有记下该项目的目录。技能门已开放。这个界面仍不会写入。"
        }
        return "计划路径 \(directory)/.agents/skills/\(asset.slug)。技能门已开放。这个界面仍不会写入该目录。"
    }

    private func libraryBindingBlockedReason(_ asset: Asset) -> String? {
        guard case let .known(kind) = asset.kind else {
            return "这个类型还不能安装到所选 Agent。Prompt 只复制正文。"
        }
        guard BindingModel.installEntry(kind: kind, product: model.binding.product) != nil else {
            return "这个类型还不能安装到所选 Agent。Prompt 只复制正文。"
        }
        if model.binding.scope == "project", model.binding.projectID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "先选择一个项目。"
        }
        return nil
    }

    private func applyFocus(_ target: HubFocusTarget?) {
        switch target {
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
                            Text("来自 Revision \(revision.map { String($0.id.raw.prefix(8)) } ?? "未知")；只读展示，不在这里修改版本。")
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
