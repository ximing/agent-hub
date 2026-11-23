import AgentHubContract
import AgentHubUI
import SwiftUI

func kindTitle(_ kind: AssetKind) -> String {
    switch kind {
    case .command: return "Command 命令"
    case .skill: return "Skill 技能"
    case .prompt: return "Prompt 提示"
    case .rule: return "Rule 规则"
    }
}

struct MainView: View {
    @Environment(\.hubPalette) private var palette
    @FocusState private var focus: HubFieldFocus?
    var model: AppModel

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    promptSection
                    revisionSection
                    fillSection
                    bindingSection
                    deploySection
                    keyboardSection
                }
                .padding(16)
            }
            .background(palette.background)
        }
        .navigationTitle("Agent Hub")
        .onChange(of: model.focusToken) { _, _ in
            applyFocus(model.focus)
        }
        .onChange(of: model.prompt.copyCount) { _, _ in
            pasteCopiedText(model.prompt.copyText)
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(AssetKind.allCases, id: \.self) { kind in
                HubAction(
                    title: kindTitle(kind),
                    label: "列出 \(kindTitle(kind))",
                    enabled: model.browser.phase != .loading
                ) {
                    Task { await model.reloadKind(kind) }
                }
            }
            HubField(title: "搜索", text: Bindable(model.browser).query, focus: $focus, target: .search)
                .onSubmit { Task { await model.browser.load() } }
            Text("搜索标题、描述和版本正文，不包含 slug。")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .accessibilityLabel("搜索标题、描述和版本正文，不包含 slug")
            HubAction(title: "搜索", label: "搜索当前类型") {
                Task { await model.browser.load() }
            }
            if model.browser.phase == .loading {
                Text("正在读取")
                    .foregroundStyle(palette.secondaryText)
                    .accessibilityLabel("正在读取资产")
            } else if model.browser.phase == .empty {
                Text("没有匹配的资产。")
                    .foregroundStyle(palette.secondaryText)
                    .accessibilityLabel("没有匹配的资产")
            }
            if let failure = model.browser.failure {
                HubErrorBanner(failure: failure)
            }
            List(selection: Bindable(model.browser).selectedID) {
                ForEach(model.browser.assets, id: \.id.raw) { asset in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(asset.title)
                            .foregroundStyle(palette.text)
                        Text(asset.slug)
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                    }
                    .tag(asset.id.raw)
                    .accessibilityLabel("\(asset.kind.raw) \(asset.title)，标识 \(asset.slug)")
                }
            }
            .accessibilityLabel("资产列表")
            .accessibilityHint("使用上下箭头选择资产")
            if model.browser.nextCursor != nil {
                HubAction(title: "更多", label: "加载更多资产") {
                    Task { await model.browser.loadMore() }
                }
            }
        }
        .padding(12)
        .background(palette.background)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(model.session.accountName ?? model.session.displayName)
                .font(.headline)
                .foregroundStyle(palette.text)
                .accessibilityLabel("已登录 \(model.session.accountName ?? model.session.displayName)")
            if let asset = selectedAsset {
                Text("\(asset.title) · \(asset.slug) · head \(asset.headRevisionId?.raw ?? "无")")
                    .foregroundStyle(palette.secondaryText)
                    .accessibilityLabel("当前资产 \(asset.title)，标识 \(asset.slug)")
            } else {
                Text("未选择资产。")
                    .foregroundStyle(palette.secondaryText)
            }
            if model.session.devices.isEmpty {
                Text(HubClientGap.projectsAndDevices)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
        }
    }

    private var promptSection: some View {
        HubSection(title: "新建 Prompt", label: "新建 Prompt") {
            HubField(title: "标题", text: titleBinding, focus: $focus, target: .promptTitle)
            HubField(title: "Slug", text: slugBinding, focus: $focus, target: .promptSlug)
            HubField(title: "描述", text: Bindable(model.prompt).summary, focus: $focus, target: .promptSummary)
            VStack(alignment: .leading, spacing: 4) {
                Text("正文")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                TextEditor(text: Bindable(model.prompt).body)
                    .font(.body)
                    .foregroundStyle(palette.text)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(minHeight: 120)
                    .background(palette.field, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(palette.separator))
                    .focused($focus, equals: .promptBody)
                    .accessibilityLabel("Prompt 正文")
                    .onChange(of: model.prompt.body) { _, _ in
                        model.prompt.syncVariablesFromBody()
                    }
            }
            Text(HubClientGap.revisionCreateBody)
                .font(.caption)
                .foregroundStyle(palette.warning)
                .fixedSize(horizontal: false, vertical: true)
            if let failure = model.prompt.failure, model.prompt.assetID == nil || !model.prompt.revisionSaved {
                HubErrorBanner(failure: failure)
            }
            if let assetID = model.prompt.assetID {
                Text(model.prompt.revisionSaved ? "版本已返回 \(assetID)。未安装。" : "资产已创建 \(assetID)。版本正文未保存。未安装。")
                    .foregroundStyle(palette.secondaryText)
                    .accessibilityLabel(model.prompt.revisionSaved ? "版本已返回，未安装" : "资产已创建，版本正文未保存，未安装")
            }
            HubAction(title: "创建 Prompt", label: "创建 Prompt") {
                Task { await model.createPrompt() }
            }
        }
    }

    private var revisionSection: some View {
        HubSection(title: "版本列表", label: "版本列表") {
            Text(model.revisions.unavailableReason)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            HubAction(title: "打开版本列表", label: "打开版本列表") {
                model.revisions.open(assetID: model.browser.selectedID ?? model.prompt.assetID)
                focus = .promptBody
            }
            if model.revisions.opened {
                if model.revisions.visible.isEmpty {
                    Text("没有可显示的版本。这不是一次成功的列表读取。")
                        .foregroundStyle(palette.secondaryText)
                        .accessibilityLabel("版本列表为空，不是成功的列表读取")
                } else {
                    ForEach(model.revisions.visible, id: \.id.raw) { revision in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(revision.id.raw)
                                .foregroundStyle(palette.text)
                            Text(revisionBody(revision))
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("版本 \(revision.id.raw)")
                    }
                    Text("以上来自 createRevision 的响应，不是列表接口。")
                        .font(.caption)
                        .foregroundStyle(palette.warning)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("版本列表区域")
    }

    private var fillSection: some View {
        HubSection(title: "填写变量并复制", label: "填写 Prompt 变量并复制正文") {
            Text("只做字面替换，不执行正文。")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
            ForEach(model.prompt.variables) { variable in
                HubField(
                    title: variable.required ? "\(variable.name)（必填）" : variable.name,
                    text: valueBinding(variable.name),
                    focus: $focus,
                    target: .variable(variable.name)
                )
            }
            HStack {
                HubField(title: "添加变量", text: Bindable(model.prompt).manualName, focus: $focus, target: .manualVariable)
                HubAction(title: "添加", label: "添加变量") { model.prompt.addManualVariable() }
            }
            Text(model.prompt.render().text)
                .font(.body.monospaced())
                .foregroundStyle(palette.text)
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.field, in: RoundedRectangle(cornerRadius: 6))
                .accessibilityLabel("填写后的正文预览 \(model.prompt.render().text)")
            if !model.prompt.copyBlocked.isEmpty {
                Text("未复制。缺少 \(model.prompt.copyBlocked.joined(separator: ", "))")
                    .foregroundStyle(palette.error)
                    .accessibilityLabel("未复制，缺少 \(model.prompt.copyBlocked.joined(separator: "，"))")
            } else if model.prompt.copyText != nil {
                Text("已复制到剪贴板。这不是安装。")
                    .foregroundStyle(palette.secondaryText)
                    .accessibilityLabel("已复制到剪贴板，不是安装")
            }
            HubAction(title: "复制正文", label: "复制填写后的 Prompt 正文") {
                model.prompt.requestCopy()
            }
        }
    }

    private var bindingSection: some View {
        HubSection(title: "绑定", label: "绑定") {
            Text("默认项目范围且没有 projectId，用来看到拒绝原因。不会写本机 Agent 配置。")
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Picker("范围", selection: Bindable(model.binding).scope) {
                Text("项目").tag("project")
                Text("用户").tag("user")
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("绑定范围")
            Picker("产品", selection: Bindable(model.binding).product) {
                Text("claude").tag("claude")
                Text("grok").tag("grok")
                Text("codex").tag("codex")
                Text("antigravity").tag("antigravity")
            }
            .accessibilityLabel("绑定产品")
            HubField(title: "项目 ID", text: Bindable(model.binding).projectID, focus: $focus, target: .projectID)
            HubField(title: "nativeEntry", text: Bindable(model.binding).nativeEntry, focus: $focus, target: .nativeEntry)
            if model.binding.attempted {
                Text(model.binding.statusTitle)
                    .font(.headline)
                    .foregroundStyle(palette.text)
                    .accessibilityLabel("绑定结果 未安装")
            }
            if model.binding.accepted, let bindingID = model.binding.bindingID {
                Text("绑定已记录 \(bindingID)。不是已安装。")
                    .foregroundStyle(palette.warning)
                    .accessibilityLabel("绑定已记录，不是已安装")
            }
            if let failure = model.binding.failure {
                HubErrorBanner(failure: failure)
            }
            HubAction(title: "提交绑定", label: "提交绑定") {
                Task { await model.binding.submit(assetID: model.browser.selectedID ?? model.prompt.assetID) }
            }
        }
    }

    private var deploySection: some View {
        HubSection(title: "部署", label: "部署") {
            Text(model.deploy.statusTitle)
                .font(.title2.weight(.semibold))
                .foregroundStyle(palette.text)
                .accessibilityLabel("部署状态 未安装")
            Text("本地门禁 \(model.deploy.localGateCode)")
                .font(.headline)
                .foregroundStyle(palette.error)
                .accessibilityLabel("本地门禁 \(model.deploy.localGateCode)")
            Text(model.deploy.localGateMessage)
                .foregroundStyle(palette.text)
                .fixedSize(horizontal: false, vertical: true)
            Text(HubClientGap.deploymentPlanBody)
                .font(.caption)
                .foregroundStyle(palette.warning)
                .fixedSize(horizontal: false, vertical: true)
            Text(HubClientGap.deploymentExecution)
                .font(.caption)
                .foregroundStyle(palette.warning)
                .fixedSize(horizontal: false, vertical: true)
            if let code = model.deploy.serverCode {
                Text("服务端 \(code)")
                    .font(.headline)
                    .foregroundStyle(palette.error)
                    .accessibilityLabel("服务端错误码 \(code)")
            }
            if !model.deploy.serverMessage.isEmpty {
                Text(model.deploy.serverMessage)
                    .foregroundStyle(palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(model.deploy.serverMessage)
            }
            HubAction(
                title: model.deploy.phase == .loading ? "正在请求" : "请求部署",
                label: "请求部署，不会写入本机配置",
                enabled: model.deploy.phase != .loading
            ) {
                Task { await model.deploy.attempt() }
            }
        }
    }

    private var keyboardSection: some View {
        HubSection(title: "键盘", label: "键盘路径") {
            Text("Command-1 到 4 切换四类。Command-F 搜索。上下箭头选择列表。Command-N 新建 Prompt。Command-Shift-R 版本列表。Command-Shift-C 复制正文。Command-Shift-B 提交绑定。Command-Shift-D 请求部署。Command-L 登录。")
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var selectedAsset: Asset? {
        guard let selectedID = model.browser.selectedID else { return nil }
        return model.browser.assets.first { $0.id.raw == selectedID }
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

    private func valueBinding(_ name: String) -> SwiftUI.Binding<String> {
        SwiftUI.Binding(
            get: { model.prompt.variables.first { $0.name == name }?.value ?? "" },
            set: { model.prompt.updateValue(name: name, value: $0) }
        )
    }

    private func revisionBody(_ revision: Revision) -> String {
        if case let .prompt(content) = revision.content {
            return content.body
        }
        return revision.kind.raw
    }

    private func applyFocus(_ target: HubFocusTarget?) {
        switch target {
        case .displayName:
            focus = .displayName
        case .search:
            focus = .search
        case .promptTitle:
            focus = .promptTitle
        case .promptBody:
            focus = .promptBody
        case .variableValue:
            if let name = model.prompt.variables.first?.name {
                focus = .variable(name)
            }
        case .revisionList, .binding, .deploy, nil:
            break
        }
    }
}
