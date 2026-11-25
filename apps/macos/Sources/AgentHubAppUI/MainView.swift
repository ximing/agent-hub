import AgentHubContract
import AgentHubCore
import AgentHubUI
import Foundation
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
    prepareDraftTransitions(model: model, shell: shell)
    guard model.browser.kind != kind else {
        shell.destination = .assets(kind)
        if model.browser.phase == .idle { Task { await model.browser.load() } }
        model.requestFocus(.search)
        return
    }
    shell.draftTransitions.request(.switchAsset) {
        shell.editorRequest = nil
        model.editor.select(assetID: nil)
        model.browser.selectedID = nil
        model.browser.kind = kind
        shell.destination = .assets(kind)
        shell.saveFailure = nil
        shell.saveStatus = nil
        Task { await model.browser.load() }
        model.requestFocus(.search)
    }
}

@MainActor
func focusAssetSearch(model: AppModel, shell: HubShellState) {
    shell.destination = .assets(model.browser.kind)
    model.requestFocus(.search)
}

@MainActor
func beginNewDraft(model: AppModel, shell: HubShellState) {
    let kind = model.browser.kind
    prepareDraftTransitions(model: model, shell: shell)
    shell.draftTransitions.request(.newDraft) {
        shell.editorRequest = nil
        model.browser.selectedID = nil
        model.editor.beginNewDraft(kind: kind)
        shell.destination = .editor
        shell.saveFailure = nil
        shell.saveStatus = nil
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
    guard model.session.authenticated, !shell.isSaving, !model.editor.isSaving, !shell.draftTransitions.isPending,
          shell.destination == .editor
    else { return false }
    if model.browser.selectedID != nil {
        return model.editor.content != nil && model.editor.isDirty
    }
    return model.editor.draftKind == model.browser.kind && model.editor.content != nil &&
        (!model.editor.revisionSaved || model.editor.isDirty)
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
        let draftKind = model.editor.draftKind ?? model.browser.kind
        let revision = await saveNewAssetRevision(model: model)
        shell.saveFailure = model.editor.failure
        if let revision {
            shell.saveStatus = "已创建 \(kindTitle(draftKind)) Asset 和不可变 Revision \(revision.id.raw)，并重新读取真实 Head。未安装。"
        } else if model.editor.assetID != nil {
            shell.saveStatus = "Asset 已创建，但 Revision 未保存；类型化草稿仍保留，重试只补建 Revision。"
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
    @AppStorage(HubLocalPreferences.showsSidebar) private var showsSidebar = true
    @State private var assetFilter = AssetContextFilter.all

    var model: AppModel
    var shell: HubShellState

    var body: some View {
        VStack(spacing: 0) {
            if model.session.authenticated, model.session.persistence == .notPersisted {
                HStack(spacing: 12) {
                    Label("本次登录可用，尚未保存登录状态。", systemImage: "key.horizontal")
                    Spacer()
                    Button("重试保存") { Task { await model.session.retryCredentialSave() } }
                        .disabled(!model.session.canRetryCredentialSave)
                    Button("连接与账户…") { openSettings() }
                }
                .font(.callout).padding(10).background(palette.warningSurface)
            }
            HSplitView {
                if showsSidebar {
                    sourceList
                        .frame(minWidth: 205, idealWidth: 205, maxWidth: 250)
                }
                if isLocalDestination {
                    InstalledAssetsView(model: model, inventory: shell.inventory,
                        initialAgentView: shell.destination == .agents,
                        openLibrary: { selectAssetKind(.skill, model: model, shell: shell) })
                        .frame(minWidth: 850, maxWidth: .infinity)
                } else if shell.destination == .account || !model.session.authenticated {
                    accountContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    contextColumn
                        .frame(minWidth: 282, idealWidth: 282, maxWidth: 380)
                    detailColumn
                        .frame(minWidth: 390, maxWidth: .infinity)
                        .layoutPriority(1)
                    if shell.showsInspector {
                        inspectorContent
                            .frame(minWidth: 264, idealWidth: 264, maxWidth: 360)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .layoutPriority(1)

            statusBar
        }
        .tint(palette.accent)
        .toolbar { toolbarContent }
        .modifier(HubCustomToolbarTitle())
        .sheet(isPresented: Bindable(shell).presentsPromptUse) {
            PromptUseSheet(model: model)
        }
        .sheet(isPresented: Bindable(shell).presentsDeployment) {
            DeploymentConfigurationSheet(model: model, shell: shell)
        }
        .task {
            if model.session.authenticated, !isLocalDestination, model.browser.phase == .idle {
                await model.browser.load()
            }
        }
        .task(id: ObjectIdentifier(model.installations)) {
            model.installations.onInstallationChanged = {
                Task { await shell.inventory.refresh() }
            }
            await model.installations.runAutomaticUpdates()
        }
        .onChange(of: model.session.authenticated) { _, authenticated in
            if authenticated {
                shell.destination = .assets(model.browser.kind)
                if model.browser.phase == .idle { Task { await model.browser.load() } }
            } else { shell.destination = .localAssets }
        }
        .onChange(of: shell.destination) { oldValue, newValue in
            guard case let .assets(kind) = newValue else { return }
            if model.browser.kind == kind, model.browser.phase == .idle {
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

    private var isLocalDestination: Bool {
        shell.destination == .localAssets || shell.destination == .agents
    }

    private var localSourceSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sourceHeading("此 Mac")
            sourceItem("已安装", systemImage: "internaldrive", destination: .localAssets)
            if !model.session.authenticated {
                sourceItem("登录云端账户", systemImage: "person.crop.circle", destination: .account)
            }
        }
        .padding(.bottom, 10)
    }

    @ViewBuilder private var accountContent: some View {
        if model.session.authenticated {
            VStack(spacing: 16) {
                Text(model.session.accountName ?? "已登录").font(.title2)
                Button("账户设置") { openSettings() }
            }
        } else {
            VStack(spacing: 12) {
                LoginView(model: model).frame(width: 440)
                Button("继续查看本机资产") { shell.destination = .localAssets }
            }
        }
    }

    private var sourceList: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    assetSourceSection
                    localSourceSection
                    settingsSourceSection
                }
                .padding(.horizontal, 9)
                .padding(.top, 12)
            }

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
                        .fill(model.session.authenticated ? palette.success : palette.tertiaryText)
                        .frame(width: 7, height: 7)
                        .accessibilityLabel(model.session.authenticated ? "已连接" : "未登录")
                }
                .padding(10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("账户与连接设置")
        }
        .background(palette.source)
    }

    private var assetSourceSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sourceHeading("资产库")
            ForEach(AssetKind.allCases, id: \.self) { kind in
                Button {
                    selectAssetKind(kind, model: model, shell: shell)
                } label: {
                    assetSourceRow(kind)
                }
                .buttonStyle(HubSelectableRowStyle(isSelected: selectedSourceAssetKind == kind))
                .accessibilityLabel(kindTitle(kind))
            }
            sourceItem("导入资产", systemImage: "square.and.arrow.down", destination: .import)
        }
    }

    private var selectedSourceAssetKind: AssetKind? {
        switch shell.destination {
        case let .assets(kind):
            kind
        case .editor, .revisions:
            model.browser.kind
        case .projects, .import, .deployment, .activity, .localAssets, .agents, .account, .bindings:
            nil
        }
    }

    private func assetSourceRow(_ kind: AssetKind) -> some View {
        HStack(spacing: 8) {
            sourceLabel(kindTitle(kind), systemImage: kindSystemImage(kind))
            Spacer()
            if model.browser.kind == kind, !model.browser.assets.isEmpty {
                Text("\(model.browser.assets.count)")
                    .font(.caption)
                    .foregroundStyle(
                        selectedSourceAssetKind == kind ? palette.selectionText : palette.secondaryText
                    )
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
    }

    private func sourceHeading(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(palette.secondaryText)
            .padding(.horizontal, 8)
            .padding(.top, 7)
            .padding(.bottom, 5)
    }

    private func sourceLabel(_ title: String, systemImage: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 14))
                .frame(width: 16)
            Text(title)
                .font(.system(size: 13))
                .lineLimit(1)
        }
    }

    private func sourceItem(
        _ title: String,
        systemImage: String,
        destination: HubDestination
    ) -> some View {
        Button {
            shell.destination = destination
        } label: {
            sourceLabel(title, systemImage: systemImage)
                .padding(.horizontal, 8)
                .frame(height: 30)
        }
        .buttonStyle(HubSelectableRowStyle(isSelected: shell.destination == destination))
    }

    private var settingsSourceSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                openSettings()
            } label: {
                sourceLabel("设置", systemImage: "gearshape")
                    .padding(.horizontal, 8)
                    .frame(height: 30)
            }
            .buttonStyle(HubSelectableRowStyle())
            .accessibilityHint("打开独立设置窗口，快捷键 Command 逗号")
        }
        .padding(.top, 12)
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
        case .localAssets, .agents, .account, .bindings:
            EmptyView()
        }
    }

    private var assetContext: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(kindTitle(model.browser.kind))
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(palette.text)
                    Spacer()
                    if model.browser.phase == .loading {
                        ProgressView().controlSize(.small)
                    }
                    Button {
                        Task { await model.browser.refresh() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(HubToolbarButtonStyle())
                    .disabled(model.browser.phase == .loading)
                    .help("刷新资产列表 (Command-R)")
                    .accessibilityLabel("刷新资产列表")
                    Menu {
                        ForEach(AssetKind.allCases, id: \.self) { kind in
                            Button(kindTitle(kind)) {
                                selectAssetKind(kind, model: model, shell: shell)
                            }
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10))
                            .foregroundStyle(palette.secondaryText)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("切换资源类型")
                }
                Text("\(model.browser.assets.count) 个已加载资产")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.secondaryText)
                    .padding(.top, 4)
                    .padding(.bottom, 11)
                HubSegmentedControl(
                    title: "资产列表筛选", selection: $assetFilter,
                    options: [("全部", .all), ("收藏", .favorites)]
                )
            }
            .padding(.horizontal, 13)
            .padding(.top, 16)
            .padding(.bottom, 10)
            Rectangle().fill(palette.subtleSurface).frame(height: 1)

            if let failure = model.browser.failure {
                HubErrorBanner(failure: failure)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
            }

            HubAssetContextList(assets: filteredAssets, selection: assetListSelection)
                .overlay {
                    if model.browser.phase == .loading, model.browser.assets.isEmpty {
                        ProgressView("正在读取资产…")
                    } else if filteredAssets.isEmpty {
                        HubEmptyState(
                            systemImage: emptyStateSystemImage,
                            title: assetListEmptyTitle,
                            message: assetListEmptyMessage
                        )
                    }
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
        .background(palette.background)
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
                LabeledContent("门禁", value: model.deploy.localGateTitle)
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
                Text(model.deploy.localGateMessage)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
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
        VStack(alignment: .leading, spacing: 0) {
            if shell.destination == .editor || shell.destination == .revisions {
                HubSegmentedControl(
                    title: "资产视图", selection: assetDetailSelection,
                    options: [("正文", .assets(model.browser.kind)), ("编辑", .editor), ("版本", .revisions)]
                )
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
            }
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
            AssetLibraryView(model: model, shell: shell)
        case .editor:
            AssetEditorView(model: model, shell: shell)
        case .revisions:
            RevisionHistoryView(model: model, shell: shell)
        case .projects:
            ProjectsView(model: model)
        case .import:
            ImportView(model: model)
        case .deployment:
            DeploymentView(model: model, shell: shell)
        case .activity:
            ActivityView(model: model)
        case .bindings:
            ScrollView { BindingManagementView(model: model).padding(18) }
        case .localAssets, .agents, .account:
            EmptyView()
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            HStack(spacing: 12) {
                Button {
                    showsSidebar.toggle()
                } label: {
                    Image(systemName: "sidebar.left")
                }
                .buttonStyle(HubToolbarButtonStyle())
                .help("显示或隐藏 Source List")
                .accessibilityLabel("显示或隐藏 Source List")

                VStack(alignment: .leading, spacing: 1) {
                    Text("Agent Hub")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.text)
                    Text(isLocalDestination ? "此 Mac 的安装与更新" : "服务端统一管理")
                        .font(.system(size: 10))
                        .foregroundStyle(palette.secondaryText)
                }
            }
        }

        ToolbarItem(placement: .principal) {
            if isLocalDestination {
                Text("已安装")
                    .font(.headline)
            } else if model.session.authenticated, shell.destination != .account {
            HStack {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(palette.secondaryText)
                    .accessibilityHidden(true)
                TextField("搜索标题、描述和正文", text: Bindable(model.browser).query)
                    .textFieldStyle(.plain)
                    .focused($searchFocus, equals: .search)
                    .onSubmit(submitSearch)
                    .accessibilityLabel("搜索当前资产库")
                if !model.browser.query.isEmpty {
                    Button {
                        model.browser.query = ""
                        submitSearch()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(palette.secondaryText)
                    .accessibilityLabel("清除搜索")
                }
                Text("⌘F")
                    .font(.system(size: 10))
                    .foregroundStyle(palette.tertiaryText)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(palette.source, in: RoundedRectangle(cornerRadius: 4))
            }
            .padding(.horizontal, 9)
            .frame(width: 340, height: 30)
            .background(palette.field, in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .stroke(searchFocus == .search ? palette.focus : palette.controlBorder)
            }
            }
        }

        ToolbarItemGroup(placement: .primaryAction) {
            if !isLocalDestination, model.session.authenticated, shell.destination != .account {
            primaryToolbarAction

            Button {
                shell.showsInspector.toggle()
            } label: {
                Image(systemName: "sidebar.right")
            }
            .buttonStyle(HubToolbarButtonStyle())
            .help(shell.showsInspector ? "隐藏检查器" : "显示检查器")
            .accessibilityLabel(shell.showsInspector ? "隐藏检查器" : "显示检查器")
            }
        }
    }

    private var editorSaveTitle: String {
        guard model.browser.selectedID == nil, let kind = model.editor.draftKind else {
            return "保存为新版本"
        }
        if model.editor.assetID != nil, !model.editor.revisionSaved {
            return "补存\(kindTitle(kind))版本"
        }
        return "创建\(kindTitle(kind))"
    }

    @ViewBuilder
    private var primaryToolbarAction: some View {
        switch shell.destination {
        case .assets:
            HubAction(
                title: "新建资产",
                label: "新建\(kindTitle(model.browser.kind))草稿",
                systemImage: "plus"
            ) {
                beginNewDraft(model: model, shell: shell)
            }
            .labelStyle(.titleAndIcon)
            .fixedSize()
            .help("新建\(kindTitle(model.browser.kind))草稿 (Command-N)")
        case .editor:
            Button {
                Task { await saveAssetDraft(model: model, shell: shell) }
            } label: {
                if shell.isSaving {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Text(editorSaveTitle)
                }
            }
            .buttonStyle(HubActionButtonStyle(role: .primary))
            .tint(palette.accent)
            .disabled(!canSaveAssetDraft(model: model, shell: shell))
            .help("保存为新的不可变 Revision (Command-S)；元数据请在编辑器中单独保存")
        case .revisions:
            Button("编辑资产") {
                if let id = model.browser.selectedID {
                    openAssetEditor(id, model: model, shell: shell, asSheet: false)
                }
            }
            .disabled(model.browser.selectedID == nil)
        case .deployment:
            Button("部署配置…") {
                shell.presentsDeployment = true
            }
            .buttonStyle(HubActionButtonStyle(role: .primary))
            .tint(palette.accent)
        case .projects, .import, .activity, .localAssets, .agents, .account, .bindings:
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
                case .localAssets, .agents, .account, .bindings:
                    EmptyView()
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
                InspectorFact(title: "Slug", value: asset.slug, monospaced: true)
                InspectorFact(title: "类型", value: asset.kind.raw)
                InspectorFact(title: "更新", value: relativeTimestamp(asset.updatedAt.raw))
                InspectorFact(title: "标签", value: asset.tags.isEmpty ? "无" : asset.tags.joined(separator: ", "))
                InspectorFact(
                    title: "来源",
                    value: asset.source.map {
                        "\($0.name)\($0.externalId.map { " · \($0)" } ?? "")"
                    } ?? "无来源记录"
                )
                InspectorFact(title: "收藏", value: asset.favorite ? "是" : "否")
            }
            inspectorSection("此 Mac 的安装") {
                let records = model.installations.records.filter { $0.assetID == asset.id.raw }
                InspectorFact(title: "安装记录", value: "\(records.count)")
                ForEach(records) { record in
                    InspectorFact(title: record.product.displayName,
                        value: record.projectDirectory?.lastPathComponent ?? "全局")
                }
                Button("查看安装和更新") { shell.destination = .localAssets }
            }
            inspectorSection("当前版本") {
                if let revision = selectedRevision {
                    InspectorFact(title: "Revision", value: shortIdentifier(revision.id.raw), monospaced: true)
                    InspectorFact(title: "创建", value: relativeTimestamp(revision.createdAt.raw))
                } else if let head = asset.headRevisionId {
                    InspectorFact(title: "Head", value: shortIdentifier(head.raw), monospaced: true)
                    Text("当前版本的详细记录尚未读取。")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                } else {
                    Text("尚无当前版本。")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
            }
            technicalDetails(asset: asset, revision: selectedRevision)
            HStack {
                Button("编辑") { openAssetEditor(asset.id.raw, model: model, shell: shell, asSheet: false) }
                Button("版本") { openRevisionHistory(model: model, shell: shell) }
            }
        } else {
            HubEmptyState(
                systemImage: "sidebar.right",
                title: "未选择资产",
                message: "从资产列表选择一项后，这里显示真实元数据、当前版本和本次会话的交付状态。"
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
                    value: model.browser.selectedID == nil
                        ? "新 Asset"
                        : (model.editor.baseRevisionID.map(shortIdentifier) ?? "无"),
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
            if let asset = selectedAsset {
                technicalDetails(
                    asset: asset,
                    revision: model.editor.assetID == asset.id.raw ? model.editor.headRevision : nil
                )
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
                InspectorFact(title: "门禁", value: model.deploy.localGateTitle)
                InspectorFact(title: "运行状态", value: "未验证")
                if !model.deploy.sandboxPath.isEmpty {
                    InspectorFact(title: "调试路径", value: model.deploy.sandboxPath, monospaced: true)
                }
            }
            Text(model.deploy.localGateMessage)
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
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

    private func technicalDetails(asset: Asset, revision: Revision?) -> some View {
        DisclosureGroup("技术详情") {
            VStack(alignment: .leading, spacing: 10) {
                InspectorTechnicalFact(title: "Asset ID", value: asset.id.raw)
                InspectorTechnicalFact(title: "创建时间（ISO）", value: asset.createdAt.raw)
                InspectorTechnicalFact(title: "更新时间（ISO）", value: asset.updatedAt.raw)
                if let revisionID = revision?.id.raw ?? asset.headRevisionId?.raw {
                    InspectorTechnicalFact(title: "Revision ID", value: revisionID)
                }
                if let revision {
                    if let baseRevisionID = revision.baseRevisionId?.raw {
                        InspectorTechnicalFact(title: "基础 Revision ID", value: baseRevisionID)
                    }
                    InspectorTechnicalFact(title: "Digest", value: revision.contentDigest.raw)
                    InspectorTechnicalFact(title: "Revision 创建时间（ISO）", value: revision.createdAt.raw)
                }
            }
            .padding(.top, 9)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(palette.secondaryText)
        .tint(palette.accent)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 12)
        .overlay(alignment: .top) {
            Divider()
        }
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(palette.success)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(isLocalDestination ? "此 Mac" : (model.session.authenticated ? "账户已验证" : "未登录"))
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
            } else if isLocalDestination {
                Text("\(model.installations.records.count) 份 Agent Hub 安装记录")
            } else if let asset = selectedAsset {
                Text("版本 \(asset.headRevisionId.map { shortIdentifier($0.raw) } ?? "尚无")")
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
                } else if destination == .editor, let id = model.browser.selectedID {
                    openAssetEditor(id, model: model, shell: shell, asSheet: false)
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

    /// List sees only the visible selection. Filtering must not clear the
    /// business ID; refresh reconciliation remains in AssetBrowserModel.
    private var assetListSelection: SwiftUI.Binding<String?> {
        SwiftUI.Binding(
            get: {
                HubAssetListSelection.visibleID(model.browser.selectedID, in: filteredAssets.map { $0.id.raw })
            },
            set: { proposeAssetSelection($0) }
        )
    }

    private func proposeAssetSelection(_ proposedID: String?) {
        guard let id = HubAssetListSelection.proposedID(
            proposedID, currentID: model.browser.selectedID,
            visibleIDs: filteredAssets.map { $0.id.raw }
        ) else { return }
        proposeSharedAssetSelection(id, model: model, shell: shell)
    }

    private var selectedRevision: Revision? {
        guard let asset = selectedAsset, let headID = asset.headRevisionId?.raw else { return nil }
        if let editorHead = model.editor.headRevision,
           model.editor.assetID == asset.id.raw,
           editorHead.id.raw == headID {
            return editorHead
        }
        return model.revisions.revisions.first {
            $0.assetId.raw == asset.id.raw && $0.id.raw == headID
        }
    }

    private var filteredAssets: [Asset] {
        switch assetFilter {
        case .all:
            model.browser.assets
        case .favorites:
            model.browser.assets.filter(\.favorite)
        }
    }

    private var emptyStateSystemImage: String {
        if model.browser.phase == .failed { return "exclamationmark.triangle" }
        if assetFilter == .favorites, !model.browser.assets.isEmpty { return "star" }
        return model.browser.phase == .empty ? "magnifyingglass" : "tray"
    }

    private var assetListEmptyTitle: String {
        if model.browser.phase == .failed { return "资产读取失败" }
        if assetFilter == .favorites, !model.browser.assets.isEmpty { return "当前页没有收藏资产" }
        if model.browser.phase == .empty { return "没有匹配的资产" }
        return "资产列表为空"
    }

    private var assetListEmptyMessage: String {
        if model.browser.phase == .failed {
            return "读取失败与空结果分开显示；请根据错误码处理连接或请求。"
        }
        if assetFilter == .favorites, !model.browser.assets.isEmpty {
            return "收藏筛选只作用于当前已加载资产；切回全部可查看当前页。"
        }
        return "当前查询没有返回资产。搜索不匹配 slug，空结果不是一次加载失败。"
    }

    private var assetFooterTitle: String {
        if model.browser.phase == .failed {
            return "读取失败，不能确认是否已加载全部"
        }
        return model.browser.nextCursor == nil ? "当前查询已加载全部返回项" : "还有更多服务端结果"
    }

    private var destinationTitle: String {
        switch shell.destination {
        case .localAssets: "已安装"
        case .agents: "Agents"
        case .account: "云端账户"
        case .bindings: "云端绑定设置"
        case let .assets(kind): "云端 " + kindTitle(kind)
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
        case .rule: "checkmark.shield"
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

private enum AssetContextFilter: Hashable {
    case all
    case favorites
}

private func shortIdentifier(_ value: String) -> String {
    guard value.count > 8 else { return value }
    return "\(value.prefix(8))…"
}

private func relativeTimestamp(_ raw: String) -> String {
    HubTimestamp.relative(raw)
}

/// Native List owns row activation, focus, selection, keyboard movement and
/// scrolling. The row supplies content only; no per-row buttons or key handlers.
struct HubAssetContextList: View {
    var assets: [Asset]
    @SwiftUI.Binding var selection: String?

    var body: some View {
        List(selection: $selection) {
            ForEach(assets, id: \.id.raw) { asset in
                AssetContextRow(asset: asset)
                    .tag(asset.id.raw)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .accessibilityLabel("资产列表")
        .accessibilityHint("使用上下箭头选择资产")
    }
}

private struct AssetContextRow: View {
    @AppStorage(HubLocalPreferences.showSummaries) private var showSummaries = true
    @Environment(\.hubPalette) private var palette
    let asset: Asset

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: kindGlyph)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(palette.separator)
                }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(asset.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    if asset.favorite {
                        Image(systemName: "star.fill")
                            .font(.caption)
                            .foregroundStyle(palette.warning)
                            .accessibilityLabel("已收藏")
                    }
                }
                Text(asset.slug)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if showSummaries, let description = asset.description, !description.isEmpty {
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .padding(.top, 2)
                }
                HStack(spacing: 5) {
                    if let head = asset.headRevisionId {
                        Circle()
                            .fill(palette.success)
                            .frame(width: 5, height: 5)
                            .accessibilityHidden(true)
                        Text("版本 \(shortIdentifier(head.raw))")
                    } else {
                        Text("尚无版本")
                    }
                    Text("·")
                    Text(relativeTimestamp(asset.updatedAt.raw))
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .padding(.top, 3)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(asset.kind.raw) \(asset.title)，标识 \(asset.slug)")
    }

    private var kindGlyph: String {
        switch asset.kind {
        case .known(.command): "command"
        case .known(.skill): "sparkles"
        case .known(.prompt): "text.bubble"
        case .known(.rule): "checklist"
        case .unknown: "doc.text"
        }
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

private struct InspectorTechnicalFact: View {
    @Environment(\.hubPalette) private var palette
    var title: String
    var value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
            Text(value)
                .font(.caption.monospaced())
                .foregroundStyle(palette.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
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
                    .buttonStyle(HubActionButtonStyle(role: .primary))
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
    var shell: HubShellState

    var body: some View {
        NavigationStack {
            DeploymentView(model: model, shell: shell)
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
