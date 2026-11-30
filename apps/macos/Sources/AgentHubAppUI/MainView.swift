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

func kindShortTitle(_ kind: AssetKind) -> String {
    switch kind {
    case .command: return "Command"
    case .skill: return "Skill"
    case .prompt: return "Prompt"
    case .rule: return "Rule"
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
        shell.saveFailure = model.editor.failure
    }
}

struct MainView: View {
    @Environment(\.hubPalette) private var palette
    @Environment(\.hubTitlebarLeadingInset) private var titlebarLeadingInset
    @Environment(\.openSettings) private var openSettings
    @FocusState private var searchFocus: HubFieldFocus?
    @AppStorage(HubLocalPreferences.showsSidebar) private var showsSidebar = true
    @State private var assetFilter = AssetContextFilter.all

    var model: AppModel
    var shell: HubShellState

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                if showsSidebar {
                    sourceList
                        .modifier(HubIntegratedTitlebarTopEdge())
                        .frame(minWidth: 224, idealWidth: 234, maxWidth: 268)
                }
                if case .externalSource(let id) = shell.destination {
                    if let plugin = model.plugins.searchablePlugins.first(where: { $0.id == id }) {
                        ExternalSourceView(
                            app: model,
                            plugin: plugin,
                            showsSidebar: showsSidebar,
                            onToggleSidebar: { showsSidebar.toggle() }
                        )
                        .id(plugin.id)
                        .modifier(HubIntegratedTitlebarTopEdge())
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ContentUnavailableView("插件未启用", systemImage: "shippingbox", description: Text("请在设置 → 插件中安装或启用来源。"))
                            .modifier(HubIntegratedTitlebarTopEdge())
                    }
                } else if isLocalDestination {
                    InstalledAssetsView(
                        model: model,
                        inventory: shell.inventory,
                        initialAgentView: shell.destination == .agents,
                        showsSidebar: showsSidebar,
                        onToggleSidebar: { showsSidebar.toggle() },
                        openLibrary: { selectAssetKind(.skill, model: model, shell: shell) },
                        onSelectAgentView: { isAgents in
                            let target: HubDestination = isAgents ? .agents : .localAssets
                            if shell.destination != target {
                                shell.destination = target
                            }
                        }
                    )
                    .modifier(HubIntegratedTitlebarTopEdge())
                    .frame(minWidth: 850, maxWidth: .infinity)
                } else if shell.destination == .account || !model.session.authenticated {
                    accountContent
                        .modifier(HubIntegratedTitlebarTopEdge())
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    contextColumn
                        .modifier(HubIntegratedTitlebarTopEdge())
                        .frame(minWidth: 292, idealWidth: 304, maxWidth: 390)
                    detailColumn
                        .modifier(HubIntegratedTitlebarTopEdge())
                        .frame(minWidth: 420, maxWidth: .infinity)
                        .layoutPriority(1)
                    if shell.showsInspector {
                        inspectorContent
                            .modifier(HubIntegratedTitlebarTopEdge())
                            .frame(minWidth: 272, idealWidth: 280, maxWidth: 360)
                    }
                }
            }
            .modifier(HubIntegratedTitlebarTopEdge())
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .layoutPriority(1)

            if model.session.authenticated, model.session.persistence == .notPersisted {
                HStack(spacing: 12) {
                    Image(systemName: "key.horizontal.fill")
                        .foregroundStyle(palette.warning)
                    Text("本次登录可用，尚未保存登录状态。")
                        .font(.callout)
                    Spacer()
                    Button("重试保存") { Task { await model.session.retryCredentialSave() } }
                        .disabled(!model.session.canRetryCredentialSave)
                    Button("连接与账户…") { openSettings() }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(palette.warningSurface)
                .overlay(alignment: .top) { Divider().overlay(palette.separator) }
            }

            statusBar
        }
        .modifier(HubIntegratedTitlebarTopEdge())
        .tint(palette.accent)
        .sheet(isPresented: Bindable(shell).presentsPromptUse) {
            PromptUseSheet(model: model)
        }
        .sheet(isPresented: Bindable(shell).presentsDeployment) {
            DeploymentConfigurationSheet(model: model, shell: shell)
        }
        .task {
            await model.plugins.refresh()
            await model.externalInstallations.refresh()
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
        .task(id: ObjectIdentifier(model.githubSync)) {
            await model.githubSync.refreshTokenStatus()
            await model.githubSync.runPeriodicSync()
        }
        .task(id: skillCheckoutTrigger) {
            guard !skillCheckoutTrigger.isEmpty else { return }
            await model.skillCheckouts.syncAll()
        }
        .task(id: ObjectIdentifier(model.externalInstallations)) {
            model.externalInstallations.onChange = { Task { await shell.inventory.refresh() } }
            await model.plugins.refresh()
            await model.externalInstallations.runAutomaticUpdates(plugins: model.plugins)
        }
        .task(id: model.installations.successStatus?.id) {
            guard let id = model.installations.successStatus?.id else { return }
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            model.installations.dismissSuccess(id: id)
        }
        .task(id: model.externalInstallations.successStatus?.id) {
            guard let id = model.externalInstallations.successStatus?.id else { return }
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            model.externalInstallations.dismissSuccess(id: id)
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

    private var installedAssetIDs: Set<String> {
        Set(model.installations.records.map(\.assetID) + model.externalInstallations.records.compactMap(\.externalHubAssetID))
    }

    // MARK: - Account Content

    @ViewBuilder private var accountContent: some View {
        ZStack {
            palette.background
            if model.session.authenticated {
                VStack(spacing: 16) {
                    HubBrandMark(size: 52)
                    Text(model.session.accountName ?? "已登录")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(palette.text)
                    Text(endpointHost)
                        .font(.caption.monospaced())
                        .foregroundStyle(palette.secondaryText)
                    HubAction(title: "账户与连接设置", label: "打开账户设置", role: .secondary, systemImage: "gearshape") {
                        openSettings()
                    }
                }
                .padding(32)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(palette.separator, lineWidth: 1)
                }
            } else {
                VStack(spacing: 16) {
                    LoginView(model: model)
                        .frame(width: 420)
                        .background(palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(palette.separator, lineWidth: 1)
                        }
                        .shadow(color: Color.black.opacity(palette.isDark ? 0.35 : 0.08), radius: 20, y: 8)
                    Button {
                        shell.destination = .localAssets
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "internaldrive")
                            Text("暂不登录，查看此 Mac 上的本机资产")
                        }
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .overlay(alignment: .top) {
            HStack(spacing: 8) {
                if !showsSidebar {
                    sidebarToggleButton
                }
                Spacer()
            }
            .padding(.leading, !showsSidebar ? leadingInsetForTrafficLights : 14)
            .padding(.trailing, 14)
            .frame(height: HubLayout.topBarHeight)
            .background { HubWindowDragArea() }
        }
    }

    // MARK: - Sidebar (Source List)

    private var leadingInsetForTrafficLights: CGFloat {
        titlebarLeadingInset > 0 ? titlebarLeadingInset : 12
    }

    private var sidebarToggleButton: some View {
        Button {
            showsSidebar.toggle()
        } label: {
            Image(systemName: "sidebar.left")
                .font(.system(size: 13.5, weight: .medium))
        }
        .buttonStyle(HubToolbarButtonStyle())
        .help(showsSidebar ? "隐藏侧边栏" : "显示侧边栏")
        .accessibilityLabel("显示或隐藏 Source List")
    }

    private var inspectorToggleButton: some View {
        Button {
            shell.showsInspector.toggle()
        } label: {
            Image(systemName: "sidebar.right")
                .font(.system(size: 13.5, weight: .medium))
        }
        .buttonStyle(HubToolbarButtonStyle())
        .help(shell.showsInspector ? "隐藏检查器" : "显示检查器")
        .accessibilityLabel(shell.showsInspector ? "隐藏检查器" : "显示检查器")
    }

    private var sourceList: some View {
        VStack(spacing: 0) {
            sidebarBrandHeader
            HubDivider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    assetSourceSection
                    localSourceSection
                    if !model.plugins.searchablePlugins.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            sourceHeading("外部来源")
                            ForEach(model.plugins.searchablePlugins) { plugin in
                                sourceItem(plugin.manifest.displayName, systemImage: "shippingbox", destination: .externalSource(plugin.id), tint: palette.info)
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 12)
                .padding(.bottom, 16)
            }

            BackgroundActivityCard(snapshot: model.backgroundActivitySnapshot)
            sidebarAccountFooter
        }
        .background(palette.source)
    }

    private var sidebarBrandHeader: some View {
        HStack(spacing: 6) {
            HubBrandMark(size: 20)
            Text("Agent Hub")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(palette.text)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 4)
            sidebarToggleButton
        }
        .padding(.leading, leadingInsetForTrafficLights)
        .padding(.trailing, 8)
        .frame(height: HubLayout.topBarHeight)
        .background { HubWindowDragArea() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agent Hub")
    }

    private var assetSourceSection: some View {
        VStack(alignment: .leading, spacing: 3) {
            sourceHeading("资产库")
            ForEach(AssetKind.allCases, id: \.self) { kind in
                Button {
                    selectAssetKind(kind, model: model, shell: shell)
                } label: {
                    assetSourceRow(kind)
                }
                .buttonStyle(
                    HubSelectableRowStyle(
                        isSelected: selectedSourceAssetKind == kind,
                        accentTint: palette.kindTint(kind)
                    )
                )
                .accessibilityLabel(kindTitle(kind))
            }
            sourceItem("发现与导入", systemImage: "square.and.arrow.down", destination: .import, tint: palette.accent)
                .padding(.top, 2)
        }
    }

    private var localSourceSection: some View {
        VStack(alignment: .leading, spacing: 3) {
            sourceHeading("此 Mac")
            sourceItem(
                "已安装",
                systemImage: "internaldrive",
                destination: .localAssets,
                tint: palette.success,
                count: model.installations.records.count + model.externalInstallations.records.count
            )
            sourceItem(
                "按 Agent 查看",
                systemImage: "cpu",
                destination: .agents,
                tint: palette.info,
                count: shell.inventory.profiles.isEmpty ? nil : shell.inventory.profiles.count
            )
            if !model.session.authenticated {
                sourceItem("登录云端账户", systemImage: "person.crop.circle", destination: .account, tint: palette.accent)
            }
        }
    }

    private var sidebarAccountFooter: some View {
        HStack(spacing: 8) {
            Button {
                openSettings()
            } label: {
                HStack(spacing: 9) {
                    ZStack {
                        Circle()
                            .fill(
                                model.session.authenticated
                                    ? palette.accent.opacity(palette.isDark ? 0.24 : 0.14)
                                    : palette.subtleSurface
                            )
                        Text(accountInitial)
                            .font(.system(size: 11.5, weight: .bold, design: .rounded))
                            .foregroundStyle(model.session.authenticated ? palette.selectionText : palette.secondaryText)
                    }
                    .frame(width: 28, height: 28)
                    .overlay(alignment: .bottomTrailing) {
                        Circle()
                            .fill(model.session.authenticated ? palette.success : palette.tertiaryText)
                            .frame(width: 8, height: 8)
                            .overlay {
                                Circle().stroke(palette.source, lineWidth: 1.5)
                            }
                            .accessibilityLabel(model.session.authenticated ? "已连接" : "未登录")
                    }

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(model.session.accountName ?? (model.session.authenticated ? model.session.displayName : "未登录账户"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.text)
                            .lineLimit(1)
                        Text(endpointHost)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(palette.tertiaryText)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "gearshape")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.secondaryText)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(palette.surface.opacity(palette.isDark ? 0.7 : 0.9), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(palette.separator, lineWidth: 1)
                }
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("打开设置 (Command-,)")
            .accessibilityLabel("账户与连接设置")
        }
        .padding(10)
    }

    private var accountInitial: String {
        let raw = (model.session.accountName ?? model.session.displayName).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = raw.first else { return "A" }
        return String(first).uppercased()
    }

    private var endpointHost: String {
        let url = HubEndpoint.baseURL()
        if let host = url.host {
            if let port = url.port {
                return "\(host):\(port)"
            }
            return host
        }
        return url.absoluteString
    }

    private var selectedSourceAssetKind: AssetKind? {
        switch shell.destination {
        case let .assets(kind):
            kind
        case .editor, .revisions:
            model.browser.kind
        case .projects, .import, .deployment, .activity, .localAssets, .agents, .account, .bindings, .externalSource:
            nil
        }
    }

    private func assetSourceRow(_ kind: AssetKind) -> some View {
        let isSelected = selectedSourceAssetKind == kind
        return HStack(spacing: 9) {
            Image(systemName: kindSystemImage(kind))
                .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? palette.accent : palette.secondaryText)
                .frame(width: 18)
            Text(kindTitle(kind))
                .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? palette.text : palette.secondaryText)
                .lineLimit(1)
            Spacer(minLength: 4)
            if model.browser.kind == kind, !model.browser.assets.isEmpty {
                Text("\(model.browser.assets.count)")
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundStyle(isSelected ? palette.text : palette.tertiaryText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(palette.subtleSurface, in: Capsule())
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 32)
    }

    private func sourceHeading(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10.5, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(palette.tertiaryText)
            .padding(.horizontal, 9)
            .padding(.bottom, 4)
    }

    private func sourceItem(
        _ title: String,
        systemImage: String,
        destination: HubDestination,
        tint: Color? = nil,
        count: Int? = nil
    ) -> some View {
        let isSelected = shell.destination == destination
        let _ = tint
        return Button {
            shell.destination = destination
        } label: {
            HStack(spacing: 9) {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? palette.accent : palette.secondaryText)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? palette.text : palette.secondaryText)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let count, count > 0 {
                    Text("\(count)")
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .foregroundStyle(isSelected ? palette.text : palette.tertiaryText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(palette.subtleSurface, in: Capsule())
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 32)
        }
        .buttonStyle(HubSelectableRowStyle(isSelected: isSelected))
    }

    // MARK: - Context Column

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
        case .localAssets, .agents, .account, .bindings, .externalSource:
            EmptyView()
        }
    }

    private var assetContext: some View {
        let favoriteCount = model.browser.assets.filter(\.favorite).count
        return VStack(spacing: 0) {
            // Single integrated top bar aligned pixel-for-pixel with sidebar and detail header
            HStack(spacing: 8) {
                if !showsSidebar {
                    sidebarToggleButton
                }
                HStack(spacing: 7) {
                    Text(kindTitle(model.browser.kind))
                        .font(.system(size: 14.5, weight: .bold))
                        .foregroundStyle(palette.text)
                        .lineLimit(1)
                    Text("\(model.browser.assets.count)")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(palette.secondaryText)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 1.5)
                        .background(palette.subtleSurface, in: Capsule())
                }
                Spacer(minLength: 4)
                if model.browser.phase == .loading {
                    ProgressView().controlSize(.small)
                }
                Button {
                    Task { await model.browser.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .buttonStyle(HubToolbarButtonStyle())
                .disabled(model.browser.phase == .loading)
                .help("刷新资产列表 (Command-R)")
                .accessibilityLabel("刷新资产列表")

                if showsSidebar {
                    HubAction(
                        title: "新建",
                        label: "新建\(kindTitle(model.browser.kind))草稿",
                        systemImage: "plus"
                    ) {
                        beginNewDraft(model: model, shell: shell)
                    }
                    .labelStyle(.titleAndIcon)
                    .fixedSize()
                    .help("新建\(kindTitle(model.browser.kind))草稿 (Command-N)")
                } else {
                    Button {
                        beginNewDraft(model: model, shell: shell)
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .buttonStyle(HubActionButtonStyle(role: .primary))
                    .help("新建\(kindTitle(model.browser.kind))草稿 (Command-N)")
                    .accessibilityLabel("新建\(kindTitle(model.browser.kind))草稿")
                }
            }
            .padding(.leading, showsSidebar ? 14 : leadingInsetForTrafficLights)
            .padding(.trailing, 12)
            .frame(height: HubLayout.topBarHeight)
            .background {
                ZStack {
                    palette.surface
                    HubWindowDragArea()
                }
            }

            HubDivider()

            // Integrated search + filter strip directly above the asset list it filters
            VStack(spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(searchFocus == .search ? palette.accent : palette.tertiaryText)
                        .accessibilityHidden(true)
                    TextField("搜索标题、描述和正文", text: Bindable(model.browser).query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .focused($searchFocus, equals: .search)
                        .onSubmit(submitSearch)
                        .accessibilityLabel("搜索当前资产库")
                    if !model.browser.query.isEmpty {
                        Button {
                            model.browser.query = ""
                            submitSearch()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(palette.tertiaryText)
                        .accessibilityLabel("清除搜索")
                    } else if searchFocus != .search {
                        Text("⌘F")
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .foregroundStyle(palette.tertiaryText)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(palette.subtleSurface, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .stroke(palette.separator, lineWidth: 1)
                            }
                    }
                }
                .padding(.horizontal, 9)
                .frame(height: 30)
                .background(palette.field, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(searchFocus == .search ? palette.focus : palette.separator, lineWidth: 1)
                }

                HStack(spacing: 6) {
                    HubFilterChip(
                        title: "全部",
                        isSelected: assetFilter == .all,
                        count: model.browser.assets.count
                    ) {
                        assetFilter = .all
                    }
                    HubFilterChip(
                        title: "收藏",
                        isSelected: assetFilter == .favorites,
                        dotColor: palette.warning,
                        systemImage: "star.fill",
                        count: favoriteCount
                    ) {
                        assetFilter = .favorites
                    }
                    Spacer()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(palette.background)

            HubDivider(opacity: 0.7)

            if let failure = model.browser.failure {
                HubErrorBanner(failure: failure)
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
            }

            HubAssetContextList(
                assets: filteredAssets,
                installedAssetIDs: installedAssetIDs,
                selection: assetListSelection,
                skillMarkdownPath: { asset in
                    _ = model.skillCheckouts.revisionByAssetID
                    _ = model.externalInstallations.checkoutRevision
                    guard case .known(.skill) = asset.kind else { return nil }
                    if let reference = asset.externalReference {
                        return model.externalInstallations.externalCheckoutPath(
                            pluginID: reference.pluginId, externalID: reference.externalId, slug: asset.slug)?.path
                    }
                    guard asset.headRevisionId != nil, let accountID = model.session.accountID else { return nil }
                    return model.skillCheckouts.displayedMarkdownURL(accountID: accountID, assetID: asset.id.raw, slug: asset.slug)?.path
                },
                skillMarkdownReady: { asset in
                    _ = model.skillCheckouts.revisionByAssetID
                    _ = model.externalInstallations.checkoutRevision
                    guard case .known(.skill) = asset.kind else { return false }
                    if let reference = asset.externalReference {
                        return model.externalInstallations.externalCheckoutPath(
                            pluginID: reference.pluginId, externalID: reference.externalId, slug: asset.slug)?.ready == true
                    }
                    guard let accountID = model.session.accountID else { return false }
                    return model.skillCheckouts.ownedMarkdownURL(accountID: accountID, assetID: asset.id.raw, slug: asset.slug) != nil
                }
            )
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
                    role: .secondary,
                    fillsWidth: true
                ) {
                    Task { await model.browser.loadMore() }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        }
        .background(palette.background)
    }

    private func simpleContextTopBar(title: String, subtitle: String? = nil, icon: String? = nil) -> some View {
        HStack(spacing: 8) {
            if !showsSidebar {
                sidebarToggleButton
            }
            if let icon {
                HubKindIcon(
                    systemImage: icon,
                    tint: palette.accent,
                    surface: palette.selection,
                    size: 28
                )
            }
            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .font(.system(size: 14.5, weight: .bold))
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                }
            }
            Spacer()
        }
        .padding(.leading, showsSidebar ? 14 : leadingInsetForTrafficLights)
        .padding(.trailing, 14)
        .frame(height: HubLayout.topBarHeight)
        .background {
            ZStack {
                palette.surface
                HubWindowDragArea()
            }
        }
    }

    private var projectsContext: some View {
        VStack(spacing: 0) {
            simpleContextTopBar(title: "项目与 Agents")
            HubDivider()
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
        }
        .navigationTitle("项目与 Agents")
    }

    private var importContext: some View {
        VStack(spacing: 0) {
            simpleContextTopBar(
                title: "发现与导入",
                subtitle: "从本地目录导入技能包",
                icon: "square.and.arrow.down"
            )

            HubDivider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HubSection(title: "授权边界", label: "目录授权边界", systemImage: "folder.badge.questionmark") {
                        Text("目录访问由 macOS 明确授权。Shell 不推断已授权路径；扫描本身不会自动上传。")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HubSection(title: "状态区分", label: "导入状态边界", systemImage: "checkmark.shield") {
                        Text("本地发现、上传校验、Revision 发布和本机安装彼此独立，界面逐一展示真实状态。")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(14)
            }
        }
        .background(palette.background)
        .navigationTitle("发现与导入")
    }

    private var deploymentContext: some View {
        VStack(spacing: 0) {
            simpleContextTopBar(title: "部署与同步")
            HubDivider()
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
        }
        .navigationTitle("部署与同步")
    }

    private var activityContext: some View {
        VStack(spacing: 0) {
            simpleContextTopBar(title: "活动与恢复")
            HubDivider()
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
        }
        .navigationTitle("活动与恢复")
    }

    // MARK: - Detail Column

    private var detailColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            if shell.destination == .editor || shell.destination == .revisions {
                HStack(spacing: 10) {
                    HubPillTabs(
                        selection: assetDetailSelection,
                        items: [
                            ("正文", .assets(model.browser.kind), nil, "doc.text"),
                            ("编辑", .editor, nil, "square.and.pencil"),
                            ("版本历史", .revisions, nil, "clock.arrow.circlepath"),
                        ]
                    )
                    Spacer()
                    primaryDetailAction
                    inspectorToggleButton
                }
                .padding(.horizontal, 20)
                .frame(height: HubLayout.topBarHeight)
                .background {
                    ZStack {
                        palette.surface
                        HubWindowDragArea()
                    }
                }
                HubDivider()
            }
            if let failure = shell.saveFailure {
                HubErrorBanner(failure: failure)
                    .padding(12)
            }
            destinationDetail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(palette.background)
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
            ImportView(
                model: model,
                showsInspector: shell.showsInspector,
                onToggleInspector: { shell.showsInspector.toggle() }
            )
        case .deployment:
            DeploymentView(model: model, shell: shell)
        case .activity:
            ActivityView(model: model)
        case .bindings:
            ScrollView { BindingManagementView(model: model).padding(18) }
        case .localAssets, .agents, .account, .externalSource:
            EmptyView()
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
    private var primaryDetailAction: some View {
        switch shell.destination {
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
            HubAction(
                title: "编辑资产",
                label: "编辑当前资产",
                enabled: model.browser.selectedID != nil,
                role: .secondary,
                systemImage: "square.and.pencil"
            ) {
                if let id = model.browser.selectedID {
                    openAssetEditor(id, model: model, shell: shell)
                }
            }
        default:
            EmptyView()
        }
    }

    // MARK: - Inspector

    private var inspectorHeaderTitle: String {
        switch shell.destination {
        case .assets, .revisions: "资产检查器"
        case .editor: "草稿信息"
        case .projects: "当前 Mac 环境"
        case .import: "导入摘要"
        case .deployment: "部署摘要"
        case .activity: "恢复决定"
        case .localAssets, .agents, .account, .bindings, .externalSource: "检查器"
        }
    }

    @ViewBuilder
    private var inspectorContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(inspectorHeaderTitle)
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    shell.showsInspector = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(HubToolbarButtonStyle())
                .help("关闭检查器")
                .accessibilityLabel("隐藏检查器")
            }
            .padding(.horizontal, 14)
            .frame(height: HubLayout.topBarHeight)
            .background {
                ZStack {
                    palette.source
                    HubWindowDragArea()
                }
            }

            HubDivider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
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
                    case .localAssets, .agents, .account, .bindings, .externalSource:
                        EmptyView()
                    }
                }
                .padding(14)
            }
        }
        .background(palette.source)
    }

    @ViewBuilder
    private var assetInspector: some View {
        if let asset = selectedAsset {
            inspectorSection("基本信息") {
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
                if records.isEmpty {
                    Text("尚未安装到此 Mac。")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                } else {
                    ForEach(records) { record in
                        HStack(spacing: 6) {
                            HubAgentChip(product: record.product, compact: true)
                            Spacer()
                            HubScopeChip(projectName: record.projectDirectory?.lastPathComponent)
                        }
                    }
                }
                Button("查看安装和更新") { shell.destination = .localAssets }
                    .frame(maxWidth: .infinity)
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
            HStack(spacing: 8) {
                Button("编辑") { openAssetEditor(asset.id.raw, model: model, shell: shell) }
                    .frame(maxWidth: .infinity)
                Button("版本") { openRevisionHistory(model: model, shell: shell) }
                    .frame(maxWidth: .infinity)
            }
        } else {
            HubEmptyState(
                systemImage: "sidebar.right",
                title: "未选择资产",
                message: "选择左侧任意资产后，在此查看详细元数据、安装记录和当前版本。"
            )
        }
    }

    private var editorInspector: some View {
        Group {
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
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(palette.separator, lineWidth: 1)
        }
    }

    // MARK: - Status Bar

    private var statusBar: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(isLocalDestination ? palette.info : (model.session.authenticated ? palette.success : palette.tertiaryText))
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(isLocalDestination ? "此 Mac" : (model.session.authenticated ? "云端已连接" : "未登录"))
                .fontWeight(.medium)
            Text("·")
                .foregroundStyle(palette.tertiaryText)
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
                Text("\(model.installations.records.count) 份托管安装")
            } else if let asset = selectedAsset {
                Text("Head \(asset.headRevisionId.map { shortIdentifier($0.raw) } ?? "尚无")")
                    .font(.system(size: 10.5, design: .monospaced))
            } else {
                Text("未选择资产")
                    .foregroundStyle(palette.tertiaryText)
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(palette.secondaryText)
        .padding(.horizontal, 14)
        .frame(height: 28)
        .background(palette.source)
        .overlay(alignment: .top) {
            HubDivider()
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
                    openAssetEditor(id, model: model, shell: shell)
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
        return "暂无资产"
    }

    private var assetListEmptyMessage: String {
        if model.browser.phase == .failed {
            return "读取失败与空结果分开显示；请根据错误码处理连接或请求。"
        }
        if assetFilter == .favorites, !model.browser.assets.isEmpty {
            return "收藏筛选只作用于当前已加载资产；切回全部可查看当前页。"
        }
        return "当前查询没有返回资产。点击右上角新建或通过导入添加。"
    }

    private var skillCheckoutTrigger: String {
        guard model.session.authenticated, case .assets(.skill) = shell.destination else { return "" }
        return model.session.accountID ?? ""
    }

    private var destinationTitle: String {
        switch shell.destination {
        case .externalSource(let id): model.plugins.plugins.first(where: { $0.id == id })?.manifest.displayName ?? "外部来源"
        case .localAssets: "已安装"
        case .agents: "按 Agent 查看"
        case .account: "云端账户"
        case .bindings: "云端绑定设置"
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
        HubKindIcon.glyph(for: kind)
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

    private func inspectorSection<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(palette.secondaryText)
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(palette.separator, lineWidth: 1)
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
/// scrolling. Custom card surface replaces AppKit's harsh neon-blue highlight.
struct HubAssetContextList: View {
    var assets: [Asset]
    var installedAssetIDs: Set<String> = []
    @SwiftUI.Binding var selection: String?
    var skillMarkdownPath: (Asset) -> String? = { _ in nil }
    var skillMarkdownReady: (Asset) -> Bool = { _ in false }

    var body: some View {
        List(selection: $selection) {
            ForEach(assets, id: \.id.raw) { asset in
                AssetContextRow(
                    asset: asset,
                    isInstalled: installedAssetIDs.contains(asset.id.raw),
                    isSelected: selection == asset.id.raw,
                    skillMarkdownPath: skillMarkdownPath(asset),
                    skillMarkdownReady: skillMarkdownReady(asset)
                )
                .tag(asset.id.raw)
                .listRowInsets(EdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .background(HubClearTableSelectionHighlight())
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .padding(.top, 4)
        .accessibilityLabel("资产列表")
        .accessibilityHint("使用上下箭头选择资产")
    }
}

private struct AssetContextRow: View {
    @AppStorage(HubLocalPreferences.showSummaries) private var showSummaries = true
    @Environment(\.hubPalette) private var palette
    @State private var hovered = false
    @State private var copiedSkillPath = false
    let asset: Asset
    var isInstalled: Bool = false
    var isSelected: Bool = false
    var skillMarkdownPath: String? = nil
    var skillMarkdownReady = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            kindBadge

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(asset.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.text)
                        .lineLimit(1)
                    if asset.externalReference != nil {
                        Text("外部引用").font(.caption2).foregroundStyle(palette.info)
                    }
                    Spacer(minLength: 4)
                    if isInstalled {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.success)
                            .help("已安装到此 Mac")
                    }
                    if asset.favorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.warning)
                            .accessibilityLabel("已收藏")
                    }
                }

                if asset.slug.caseInsensitiveCompare(asset.title) != .orderedSame {
                    Text(asset.slug)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                }

                if let skillMarkdownPath {
                    HStack(spacing: 6) {
                        Text(abbreviatedHomePath(skillMarkdownPath))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(palette.tertiaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(skillMarkdownPath)
                        Button {
                            pasteCopiedText(skillMarkdownPath)
                            copiedSkillPath = true
                            Task {
                                try? await Task.sleep(for: .seconds(1.5))
                                copiedSkillPath = false
                            }
                        } label: {
                            Image(systemName: copiedSkillPath ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 10))
                                .foregroundStyle(copiedSkillPath ? palette.success : palette.secondaryText)
                        }
                        .buttonStyle(.plain)
                        .disabled(!skillMarkdownReady)
                        .help(skillMarkdownReady ? "复制 SKILL.md 绝对路径" : "本地 SKILL.md 还没写好")
                        .accessibilityLabel("复制 \(asset.title) 的 SKILL.md 路径")
                    }
                }

                if showSummaries, let description = asset.description, !description.isEmpty {
                    Text(description)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(2)
                        .lineSpacing(1.5)
                }

                HStack(spacing: 6) {
                    if let head = asset.headRevisionId {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(palette.success)
                                .frame(width: 5, height: 5)
                                .accessibilityHidden(true)
                            Text(shortIdentifier(head.raw))
                                .font(.system(size: 10, design: .monospaced))
                        }
                    } else {
                        Text("无版本")
                            .font(.system(size: 10))
                    }
                    Text("·")
                    Text(relativeTimestamp(asset.updatedAt.raw))
                        .font(.system(size: 10))
                    if isInstalled {
                        Spacer(minLength: 2)
                        Text("已安装")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(palette.success)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(palette.successSurface, in: Capsule())
                    }
                }
                .foregroundStyle(palette.tertiaryText)
                .lineLimit(1)
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(
                    isSelected
                        ? (palette.isDark ? palette.elevatedSurface : palette.surface)
                        : (hovered ? palette.subtleSurface.opacity(0.6) : Color.clear)
                )
                .shadow(
                    color: isSelected && !palette.isDark ? Color.black.opacity(0.06) : .clear,
                    radius: 3,
                    y: 1
                )
        }
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(palette.accent.opacity(palette.isDark ? 0.55 : 0.45), lineWidth: 1.5)
            } else if hovered {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(palette.separator, lineWidth: 1)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { hovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(asset.kind.raw) \(asset.title)，标识 \(asset.slug)")
    }

    @ViewBuilder
    private var kindBadge: some View {
        switch asset.kind {
        case let .known(kind):
            HubKindIcon(kind: kind, size: 30)
        case .unknown:
            HubKindIcon(systemImage: "doc.text", tint: palette.secondaryText, surface: palette.subtleSurface, size: 30)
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
                                .background(palette.field, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(palette.separator)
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
