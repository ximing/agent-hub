import AgentHubContract
import AgentHubCore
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

@MainActor
func selectAssetKind(_ kind: AssetKind, model: AppModel, shell: HubShellState) {
    shell.destination = .assets(kind)
    shell.saveFailure = nil
    shell.saveStatus = nil
    if model.browser.kind != kind {
        model.browser.kind = kind
        Task { await model.browser.load() }
    } else if model.browser.phase == .idle {
        Task { await model.browser.load() }
    }
    model.requestFocus(.search)
}

@MainActor
func focusAssetSearch(model: AppModel, shell: HubShellState) {
    shell.destination = .assets(model.browser.kind)
    model.requestFocus(.search)
}

@MainActor
func beginNewDraft(model: AppModel, shell: HubShellState) {
    model.browser.selectedID = nil
    shell.destination = .editor
    shell.saveFailure = nil
    shell.saveStatus = nil
    if model.browser.kind == .prompt {
        model.requestFocus(.promptTitle)
    }
}

@MainActor
func openRevisionHistory(model: AppModel, shell: HubShellState) {
    model.revisions.open(assetID: model.browser.selectedID ?? model.prompt.assetID)
    shell.destination = .revisions
    model.requestFocus(.revisionList)
}

@MainActor
func canSaveAssetDraft(model: AppModel, shell: HubShellState) -> Bool {
    guard model.session.authenticated, !shell.isSaving, !model.editor.isSaving,
          shell.destination == .editor
    else { return false }
    if model.browser.selectedID != nil {
        return model.editor.content != nil && model.editor.isDirty
    }
    return model.browser.kind == .prompt
}

/// Saves only through the existing create-asset/create-revision APIs. Existing
/// assets use their current Head as the concurrency base; no update or retry is
/// invented when the server rejects that base.
@MainActor
func saveAssetDraft(model: AppModel, shell: HubShellState) async {
    guard canSaveAssetDraft(model: model, shell: shell) else { return }
    shell.isSaving = true
    shell.saveFailure = nil
    shell.saveStatus = nil
    defer { shell.isSaving = false }

    guard let selectedID = model.browser.selectedID else {
        await model.createPrompt()
        shell.saveFailure = model.prompt.failure
        if model.prompt.revisionSaved {
            shell.saveStatus = "已创建 Asset 和不可变 Revision。未安装。"
        } else if model.prompt.assetID != nil {
            shell.saveStatus = "Asset 已创建，但 Revision 未保存；草稿仍保留。"
        }
        return
    }

    if model.editor.assetID != selectedID || model.editor.asset == nil {
        await model.editor.load(assetID: selectedID)
    }
    guard model.editor.content != nil else {
        shell.saveFailure = model.editor.failure ?? PresentedFailure(
            code: "INVALID_REQUEST",
            message: "当前资产没有可保存的 Revision 内容。",
            status: nil
        )
        return
    }

    let revision = await saveExistingAssetRevision(model: model)
    if let revision {
        shell.saveStatus = "已创建不可变版本 \(revision.id.raw)。未安装。"
    } else {
        // AssetEditorModel preserves the draft and original base on failure,
        // including a stale-Head conflict. Never blindly retry the mutation.
        shell.saveFailure = model.editor.failure
    }
}

struct MainView: View {
    @Environment(\.hubPalette) private var palette
    @Environment(\.openSettings) private var openSettings
    @FocusState private var searchFocus: HubFieldFocus?
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var model: AppModel
    var shell: HubShellState

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sourceList
                .navigationSplitViewColumnWidth(min: 180, ideal: 205, max: 250)
        } content: {
            contextColumn
                .navigationSplitViewColumnWidth(min: 240, ideal: 282, max: 380)
        } detail: {
            detailColumn
        }
        .navigationSplitViewStyle(.balanced)
        .navigationTitle(windowTitle)
        .toolbar { toolbarContent }
        .inspector(isPresented: Bindable(shell).showsInspector) {
            inspectorContent
                .inspectorColumnWidth(min: 220, ideal: 264, max: 360)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            statusBar
        }
        .sheet(isPresented: Bindable(shell).presentsPromptUse) {
            PromptUseSheet(model: model)
        }
        .sheet(isPresented: Bindable(shell).presentsDeployment) {
            DeploymentConfigurationSheet(model: model)
        }
        .task {
            if model.browser.phase == .idle {
                await model.browser.load()
            }
        }
        .onChange(of: shell.destination) { oldValue, newValue in
            guard case let .assets(kind) = newValue else { return }
            if model.browser.kind != kind {
                model.browser.kind = kind
                Task { await model.browser.load() }
            } else if model.browser.phase == .idle {
                Task { await model.browser.load() }
            }
            if oldValue != newValue {
                shell.saveFailure = nil
                shell.saveStatus = nil
            }
        }
        .onChange(of: model.browser.selectedID) { _, _ in
            shell.saveFailure = nil
            shell.saveStatus = nil
        }
        .onChange(of: model.focusToken) { _, _ in
            applyFocus(model.focus)
        }
        .onChange(of: model.promptUse.copyCount) { _, _ in
            pasteCopiedText(model.promptUse.copyText)
        }
    }

    private var sourceList: some View {
        VStack(spacing: 0) {
            List(selection: destinationSelection) {
                assetSourceSection
                workspaceSourceSection
                deliverySourceSection
                settingsSourceSection
            }
            .listStyle(.sidebar)
            .tint(palette.accent)

            Divider()
            Button {
                openSettings()
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.title2)
                        .foregroundStyle(palette.secondaryText)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.session.accountName ?? model.session.displayName)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(palette.text)
                            .lineLimit(1)
                        Text(HubEndpoint.baseURL().absoluteString)
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Circle()
                        .fill(palette.success)
                        .frame(width: 7, height: 7)
                        .accessibilityLabel("已连接")
                }
                .padding(10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("账户与连接设置")
        }
        .background(palette.background)
    }

    private var assetSourceSection: some View {
        Section("资源库") {
            ForEach(AssetKind.allCases, id: \.self) { kind in
                assetSourceRow(kind)
            }
        }
    }

    private func assetSourceRow(_ kind: AssetKind) -> some View {
        HStack {
            Label(kindTitle(kind), systemImage: kindSystemImage(kind))
            Spacer()
            if model.browser.kind == kind, !model.browser.assets.isEmpty {
                Text("\(model.browser.assets.count)")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
        }
        .tag(HubDestination.assets(kind))
        .accessibilityLabel(kindTitle(kind))
    }

    private var workspaceSourceSection: some View {
        Section("本机工作区") {
            Label("项目与 Agents", systemImage: "folder")
                .tag(HubDestination.projects)
            Label("发现与导入", systemImage: "square.and.arrow.down")
                .tag(HubDestination.import)
        }
    }

    private var deliverySourceSection: some View {
        Section("交付") {
            Label("部署与同步", systemImage: "arrow.triangle.2.circlepath")
                .tag(HubDestination.deployment)
            Label("活动与恢复", systemImage: "waveform.path.ecg")
                .tag(HubDestination.activity)
        }
    }

    private var settingsSourceSection: some View {
        Section {
            Button {
                openSettings()
            } label: {
                Label("设置", systemImage: "gearshape")
            }
            .buttonStyle(.plain)
            .accessibilityHint("打开独立设置窗口，快捷键 Command 逗号")
        }
    }

    @ViewBuilder
    private var contextColumn: some View {
        switch shell.destination {
        case .assets, .editor, .revisions:
            assetContext
        case .projects:
            projectsContext
        case .import:
            importContext
        case .deployment:
            deploymentContext
        case .activity:
            activityContext
        }
    }

    private var assetContext: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(kindTitle(model.browser.kind))
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(palette.text)
                    Spacer()
                    if model.browser.phase == .loading {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel("正在读取资产")
                    }
                }
                Text("\(model.browser.assets.count) 个已加载资产")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                Picker("资产视图", selection: assetDetailSelection) {
                    Text("正文").tag(HubDestination.assets(model.browser.kind))
                    Text("编辑").tag(HubDestination.editor)
                    Text("版本").tag(HubDestination.revisions)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            .padding(12)

            if let failure = model.browser.failure {
                HubErrorBanner(failure: failure)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
            }

            if model.browser.assets.isEmpty {
                HubEmptyState(
                    systemImage: model.browser.phase == .empty ? "magnifyingglass" : "tray",
                    title: model.browser.phase == .empty ? "没有匹配的资产" : "资产列表为空",
                    message: model.browser.phase == .failed
                        ? "读取失败与空结果分开显示；请根据错误码处理连接或请求。"
                        : "搜索不匹配 slug。空结果不是一次加载失败。"
                )
                .frame(maxHeight: .infinity)
            } else {
                List(selection: Bindable(model.browser).selectedID) {
                    ForEach(model.browser.assets, id: \.id.raw) { asset in
                        AssetContextRow(asset: asset)
                            .tag(asset.id.raw)
                    }
                }
                .listStyle(.inset)
                .accessibilityLabel("资产列表")
                .accessibilityHint("使用上下箭头选择资产")
            }

            if model.browser.nextCursor != nil {
                HubAction(
                    title: model.browser.phase == .loading ? "正在读取" : "加载更多",
                    label: "加载更多资产",
                    enabled: model.browser.phase != .loading,
                    role: .secondary
                ) {
                    Task { await model.browser.loadMore() }
                }
                .padding(10)
            }

            Text(assetFooterTitle)
                .font(.caption2)
                .foregroundStyle(palette.secondaryText)
                .frame(maxWidth: .infinity)
                .padding(8)
                .background(palette.background)
        }
        .background(palette.surface)
    }

    private var projectsContext: some View {
        List {
            Section("当前连接") {
                LabeledContent("账户", value: model.session.accountName ?? model.session.displayName)
            }
            Section("已返回设备") {
                if model.session.devices.isEmpty {
                    Text("当前 /me 响应没有设备。")
                        .foregroundStyle(palette.secondaryText)
                } else {
                    ForEach(model.session.devices, id: \.id.raw) { device in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(device.name)
                            Text(device.id.raw)
                                .font(.caption.monospaced())
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                }
            }
            Section {
                Text(HubClientGap.projectsAndDevices)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
        }
        .navigationTitle("项目与 Agents")
    }

    private var importContext: some View {
        List {
            Section("授权范围") {
                Label("目录访问由 macOS 明确授权", systemImage: "folder.badge.questionmark")
                Text("Shell 不推断已授权路径。请在详情页选择目录并盘点；扫描本身不会自动上传。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
            Section("导入边界") {
                Text("来源、重复和依赖检查由 ImportView 呈现。上传完成、Revision 发布和目标编译是不同状态。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
        }
        .navigationTitle("发现与导入")
    }

    private var deploymentContext: some View {
        List {
            Section("当前本地结果") {
                LabeledContent("状态", value: model.deploy.statusTitle)
                LabeledContent("门禁", value: model.deploy.localGateCode)
                if !model.deploy.serverMessage.isEmpty {
                    Text(model.deploy.serverMessage)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
            }
            Section {
                Button("打开部署配置…") {
                    shell.presentsDeployment = true
                }
                Button("查看活动与恢复") {
                    shell.destination = .activity
                }
            }
            Section {
                Text("正式部署未开放。调试目录写入不等于已认证客户端安装或运行验证。")
                    .font(.caption)
                    .foregroundStyle(palette.warning)
            }
        }
        .navigationTitle("部署与同步")
    }

    private var activityContext: some View {
        List {
            Section("本机记录") {
                Label("活动历史来自此 Mac", systemImage: "clock")
                Text("服务端没有 Job 列表 API；详情页只显示本机事件，并允许按 Job ID 单独查询。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
            Section("本次会话部署状态") {
                Text(model.deploy.statusTitle)
                if let code = model.deploy.serverCode {
                    Text(code)
                        .font(.caption.monospaced())
                        .foregroundStyle(palette.secondaryText)
                }
            }
        }
        .navigationTitle("活动与恢复")
    }

    private var detailColumn: some View {
        VStack(spacing: 0) {
            if let failure = shell.saveFailure {
                HubErrorBanner(failure: failure)
                    .padding(12)
            }
            destinationDetail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(palette.surface)
    }

    @ViewBuilder
    private var destinationDetail: some View {
        switch shell.destination {
        case .assets:
            AssetLibraryView(model: model)
        case .editor:
            AssetEditorView(model: model)
        case .revisions:
            RevisionHistoryView(model: model)
        case .projects:
            ProjectsView(model: model)
        case .import:
            ImportView(model: model)
        case .deployment:
            DeploymentView(model: model)
        case .activity:
            ActivityView(model: model)
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                columnVisibility = columnVisibility == .all ? .doubleColumn : .all
            } label: {
                Image(systemName: "sidebar.left")
            }
            .help("显示或隐藏 Source List")
            .accessibilityLabel("显示或隐藏 Source List")
        }

        ToolbarItem(placement: .principal) {
            HStack {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(palette.secondaryText)
                    .accessibilityHidden(true)
                TextField("搜索标题、描述和正文", text: Bindable(model.browser).query)
                    .textFieldStyle(.plain)
                    .focused($searchFocus, equals: .search)
                    .onSubmit(submitSearch)
                    .accessibilityLabel("搜索当前资产库")
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .frame(minWidth: 220, idealWidth: 340, maxWidth: 440)
            .background(palette.field, in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .stroke(searchFocus == .search ? palette.focus : palette.controlBorder)
            }
        }

        ToolbarItem(placement: .primaryAction) {
            primaryToolbarAction
        }

        ToolbarItem(placement: .secondaryAction) {
            Button {
                shell.showsInspector.toggle()
            } label: {
                Image(systemName: "sidebar.right")
            }
            .help(shell.showsInspector ? "隐藏检查器" : "显示检查器")
            .accessibilityLabel(shell.showsInspector ? "隐藏检查器" : "显示检查器")
        }
    }

    @ViewBuilder
    private var primaryToolbarAction: some View {
        switch shell.destination {
        case .assets:
            Button {
                beginNewDraft(model: model, shell: shell)
            } label: {
                Label("新建资产", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.accent)
            .help("新建当前类型草稿 (Command-N)")
        case .editor:
            Button {
                Task { await saveAssetDraft(model: model, shell: shell) }
            } label: {
                if shell.isSaving {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Text("保存为新版本")
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.accent)
            .disabled(!canSaveAssetDraft(model: model, shell: shell))
            .help("保存为新的不可变 Revision (Command-S)；元数据请在编辑器中单独保存")
        case .revisions:
            Button("编辑资产") {
                shell.destination = .editor
            }
            .disabled(model.browser.selectedID == nil)
        case .deployment:
            Button("部署配置…") {
                shell.presentsDeployment = true
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.accent)
        case .projects, .import, .activity:
            EmptyView()
        }
    }

    @ViewBuilder
    private var inspectorContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                switch shell.destination {
                case .assets, .revisions:
                    assetInspector
                case .editor:
                    editorInspector
                case .projects:
                    projectsInspector
                case .import:
                    importInspector
                case .deployment:
                    deploymentInspector
                case .activity:
                    activityInspector
                }
            }
            .padding(16)
        }
        .background(palette.background)
    }

    @ViewBuilder
    private var assetInspector: some View {
        if let asset = selectedAsset {
            inspectorTitle("详细信息")
            inspectorSection("资产") {
                InspectorFact(title: "标识", value: asset.slug, monospaced: true)
                InspectorFact(title: "类型", value: asset.kind.raw)
                InspectorFact(title: "Head", value: asset.headRevisionId?.raw ?? "无", monospaced: true)
                InspectorFact(title: "更新", value: asset.updatedAt.raw)
                InspectorFact(title: "标签", value: asset.tags.isEmpty ? "无" : asset.tags.joined(separator: ", "))
                InspectorFact(title: "收藏", value: asset.favorite ? "是" : "否")
            }
            inspectorSection("本次会话交付轨迹") {
                HubDeliveryTrack(steps: [
                    HubDeliveryStep(
                        id: "revision",
                        title: asset.headRevisionId == nil ? "尚无 Head" : "Revision 已发布",
                        detail: asset.headRevisionId.map { "当前 Head：\($0.raw)" },
                        state: asset.headRevisionId == nil ? .pending : .completed
                    ),
                    HubDeliveryStep(
                        id: "binding",
                        title: model.binding.accepted ? "绑定已记录" : "没有本次会话确认的绑定",
                        detail: model.binding.bindingID ?? "绑定关系不等于安装。",
                        state: model.binding.accepted ? .completed : .pending
                    ),
                    HubDeliveryStep(
                        id: "files",
                        title: model.deploy.installed ? "调试目录已写入" : "没有本次会话确认的文件写入",
                        detail: model.deploy.installed ? model.deploy.sandboxPath : "没有运行验证证据。",
                        state: model.deploy.installed ? .completed : .pending
                    ),
                ])
            }
            HStack {
                Button("编辑") { shell.destination = .editor }
                Button("版本") { openRevisionHistory(model: model, shell: shell) }
            }
        } else {
            HubEmptyState(
                systemImage: "sidebar.right",
                title: "未选择资产",
                message: "从上下文列表选择资产后，这里显示真实标识、Head 和本次会话的交付状态。"
            )
        }
    }

    private var editorInspector: some View {
        Group {
            inspectorTitle("资产信息")
            inspectorSection("当前草稿") {
                InspectorFact(title: "类型", value: kindTitle(model.browser.kind))
                InspectorFact(
                    title: "Slug",
                    value: model.browser.selectedID == nil
                        ? (model.prompt.slug.isEmpty ? "未填写" : model.prompt.slug)
                        : (model.editor.slug.isEmpty ? "读取中" : model.editor.slug),
                    monospaced: true
                )
                InspectorFact(
                    title: "正文字符",
                    value: "\(model.browser.selectedID == nil ? model.prompt.body.count : model.editor.body.count)"
                )
                InspectorFact(
                    title: "基础版本",
                    value: model.browser.selectedID == nil ? "新 Asset" : (model.editor.baseRevisionID ?? "无"),
                    monospaced: true
                )
            }
            if let status = shell.saveStatus {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            inspectorSection("保存语义") {
                Text("保存创建新的不可变 Revision，不覆盖历史。已有资产以编辑器保留的 Head 作为 baseRevisionId；标题、slug、标签等元数据使用独立保存操作。发生冲突时保留草稿，不自动重试。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var projectsInspector: some View {
        Group {
            inspectorTitle("当前 Mac 环境")
            inspectorSection("登录返回") {
                InspectorFact(title: "设备数", value: "\(model.session.devices.count)")
                InspectorFact(title: "账户", value: model.session.accountName ?? model.session.displayName)
            }
            inspectorSection("写入边界") {
                Text("用户级指当前 macOS 用户的 Agent 配置，不是全系统目录。未映射的项目不会猜测路径。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
        }
    }

    private var importInspector: some View {
        Group {
            inspectorTitle("导入摘要")
            inspectorSection("数据边界") {
                Text("Shell 没有扫描结果，因此不显示发现数量、文件大小或已选择数量。实际盘点结果由 ImportView 提供。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
            inspectorSection("发布阶段") {
                HubDeliveryTrack(steps: [
                    HubDeliveryStep(id: "scope", title: "选择授权范围", detail: "只扫描明确选择的目录。"),
                    HubDeliveryStep(id: "upload", title: "上传并验证", detail: "上传完成不等于 Revision 已发布。"),
                    HubDeliveryStep(id: "publish", title: "发布 Revision", detail: "之后另行等待目标编译。"),
                ])
            }
        }
    }

    private var deploymentInspector: some View {
        Group {
            inspectorTitle("部署摘要")
            inspectorSection("执行边界") {
                InspectorFact(title: "本地状态", value: model.deploy.statusTitle)
                InspectorFact(title: "门禁", value: model.deploy.localGateCode, monospaced: true)
                InspectorFact(title: "运行状态", value: "未验证")
                if !model.deploy.sandboxPath.isEmpty {
                    InspectorFact(title: "调试路径", value: model.deploy.sandboxPath, monospaced: true)
                }
            }
            Text(model.deploy.localGateMessage)
                .font(.caption)
                .foregroundStyle(palette.warning)
                .fixedSize(horizontal: false, vertical: true)
            Button("打开部署配置…") {
                shell.presentsDeployment = true
            }
        }
    }

    private var activityInspector: some View {
        Group {
            inspectorTitle("恢复决定")
            inspectorSection("可用证据") {
                Text("没有本机事件数据时，不推断冲突、恢复副本或运行状态。外部修改必须保留现场并人工决定，不能自动覆盖。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
            inspectorSection("本次会话") {
                InspectorFact(title: "部署状态", value: model.deploy.statusTitle)
                InspectorFact(title: "服务端代码", value: model.deploy.serverCode ?? "无", monospaced: true)
            }
        }
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(palette.success)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text("已连接到 \(HubEndpoint.baseURL().absoluteString)")
            Text("·")
            Text(destinationTitle)
            Spacer()
            if shell.isSaving {
                ProgressView()
                    .controlSize(.mini)
                Text("正在保存")
            } else if let status = shell.saveStatus {
                Text(status)
                    .lineLimit(1)
            } else if let asset = selectedAsset {
                Text("Head \(asset.headRevisionId?.raw ?? "无")")
                    .font(.caption.monospaced())
            } else {
                Text("未选择资产")
            }
        }
        .font(.caption2)
        .foregroundStyle(palette.secondaryText)
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(palette.background)
        .overlay(alignment: .top) {
            Divider()
        }
        .accessibilityElement(children: .contain)
    }

    private var destinationSelection: SwiftUI.Binding<HubDestination?> {
        SwiftUI.Binding(
            get: { shell.destination },
            set: { newValue in
                guard let newValue else { return }
                shell.destination = newValue
            }
        )
    }

    private var assetDetailSelection: SwiftUI.Binding<HubDestination> {
        SwiftUI.Binding(
            get: {
                switch shell.destination {
                case .editor: .editor
                case .revisions: .revisions
                default: .assets(model.browser.kind)
                }
            },
            set: { destination in
                if destination == .revisions {
                    openRevisionHistory(model: model, shell: shell)
                } else {
                    shell.destination = destination
                }
            }
        )
    }

    private var selectedAsset: Asset? {
        guard let selectedID = model.browser.selectedID else { return nil }
        return model.browser.assets.first { $0.id.raw == selectedID }
    }

    private var windowTitle: String {
        selectedAsset?.title ?? destinationTitle
    }

    private var assetFooterTitle: String {
        if model.browser.phase == .failed {
            return "读取失败，不能确认是否已加载全部"
        }
        return model.browser.nextCursor == nil ? "当前查询已加载全部返回项" : "还有更多服务端结果"
    }

    private var destinationTitle: String {
        switch shell.destination {
        case let .assets(kind): kindTitle(kind)
        case .editor: "编辑 \(kindTitle(model.browser.kind))"
        case .revisions: "版本历史"
        case .projects: "项目与 Agents"
        case .import: "发现与导入"
        case .deployment: "部署与同步"
        case .activity: "活动与恢复"
        }
    }

    private func kindSystemImage(_ kind: AssetKind) -> String {
        switch kind {
        case .command: "command"
        case .skill: "sparkles"
        case .prompt: "text.bubble"
        case .rule: "checklist"
        }
    }

    private func submitSearch() {
        shell.destination = .assets(model.browser.kind)
        Task { await model.browser.load() }
    }

    private func applyFocus(_ target: HubFocusTarget?) {
        switch target {
        case .search:
            searchFocus = .search
        case .revisionList:
            searchFocus = nil
            shell.destination = .revisions
        default:
            searchFocus = nil
        }
    }

    private func inspectorTitle(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(palette.text)
            .accessibilityAddTraits(.isHeader)
    }

    private func inspectorSection<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.secondaryText)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 12)
        .overlay(alignment: .top) {
            Divider()
        }
    }
}

private struct AssetContextRow: View {
    @Environment(\.hubPalette) private var palette
    let asset: Asset

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: asset.favorite ? "star.fill" : "doc.text")
                .foregroundStyle(asset.favorite ? palette.warning : palette.secondaryText)
                .frame(width: 22, height: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(asset.title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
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
                HStack(spacing: 5) {
                    Text(asset.kind.raw)
                    if let head = asset.headRevisionId {
                        Text("·")
                        Text(head.raw)
                            .font(.caption.monospaced())
                    }
                }
                .font(.caption2)
                .foregroundStyle(palette.tertiaryText)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(asset.kind.raw) \(asset.title)，标识 \(asset.slug)")
    }
}

private struct InspectorFact: View {
    @Environment(\.hubPalette) private var palette
    var title: String
    var value: String
    var monospaced = false

    var body: some View {
        LabeledContent {
            Text(value)
                .font(monospaced ? .caption.monospaced() : .caption)
                .foregroundStyle(palette.text)
                .textSelection(.enabled)
                .multilineTextAlignment(.trailing)
        } label: {
            Text(title)
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
        }
    }
}

private struct PromptUseSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.hubPalette) private var palette
    @FocusState private var focus: HubFieldFocus?
    var model: AppModel

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("只做一次字面替换，不执行 Prompt。复制不是保存、绑定或安装。")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)

                    if let asset = model.promptUse.asset, let revision = model.promptUse.revision {
                        Text("\(asset.title) · Head \(revision.id.raw)")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                    }
                    if model.promptUse.phase == .loading {
                        ProgressView("正在读取所选 Prompt 的真实 Head…")
                    }
                    if let failure = model.promptUse.failure {
                        HubErrorBanner(failure: failure)
                    }

                    if model.promptUse.canCopy {
                        if model.promptUse.variables.isEmpty {
                            Text("当前 Prompt 没有变量。")
                                .foregroundStyle(palette.secondaryText)
                        } else {
                            ForEach(model.promptUse.variables) { variable in
                                HubField(
                                    title: variable.required ? "\(variable.name)（必填）" : variable.name,
                                    text: valueBinding(variable.name),
                                    focus: $focus,
                                    target: .variable(variable.name)
                                )
                            }
                        }

                        VStack(alignment: .leading, spacing: 7) {
                            Text("填写后的正文")
                                .font(.headline)
                            Text(model.promptUse.render().text)
                                .font(.body.monospaced())
                                .foregroundStyle(palette.text)
                                .textSelection(.enabled)
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(palette.field, in: RoundedRectangle(cornerRadius: 7))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 7).stroke(palette.separator)
                                }
                        }
                    } else if model.promptUse.phase != .loading {
                        HubEmptyState(
                            systemImage: "doc.text.magnifyingglass",
                            title: "真实 Prompt 正文不可用",
                            message: "没有读取到所选资产的 Head Revision，因此不会使用新建草稿或上次内容，也不能复制。"
                        )
                    }
                }
                .padding(20)
            }
            .background(palette.background)
            .navigationTitle("使用 Prompt")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("复制正文") {
                        model.promptUse.requestCopy()
                        if model.promptUse.copyText != nil {
                            dismiss()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.accent)
                    .disabled(!model.promptUse.canCopy)
                }
            }
        }
        .frame(minWidth: 560, idealWidth: 620, minHeight: 480, idealHeight: 560)
        .onExitCommand { dismiss() }
        .onAppear(perform: focusFirstVariable)
        .onChange(of: model.promptUse.revision?.id.raw) { _, _ in
            focusFirstVariable()
        }
    }

    private func focusFirstVariable() {
        if let name = model.promptUse.variables.first?.name {
            focus = .variable(name)
        }
    }

    private func valueBinding(_ name: String) -> SwiftUI.Binding<String> {
        SwiftUI.Binding(
            get: { model.promptUse.variables.first { $0.name == name }?.value ?? "" },
            set: { model.promptUse.updateValue(name: name, value: $0) }
        )
    }
}

private struct DeploymentConfigurationSheet: View {
    @Environment(\.dismiss) private var dismiss
    var model: AppModel

    var body: some View {
        NavigationStack {
            DeploymentView(model: model)
                .navigationTitle("部署配置")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { dismiss() }
                            .keyboardShortcut(.cancelAction)
                    }
                }
        }
        .frame(minWidth: 760, idealWidth: 860, minHeight: 580, idealHeight: 680)
        .onExitCommand { dismiss() }
    }
}
