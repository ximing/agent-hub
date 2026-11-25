import AgentHubContract
import AgentHubUI
import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Native settings redesigned to match the Linear/Cursor-inspired Agent Hub studio theme.
/// Session actions are supplied by the shared draft coordinator. The view shows
/// actual persistence state without exposing credentials or implying deployability.
struct SettingsView: View {
    @Environment(\.hubPalette) private var palette
    @AppStorage(HubLocalPreferences.showSummaries) private var showSummaries = true
    @AppStorage(HubLocalPreferences.defaultKind) private var defaultKind = "skill"
    @AppStorage(HubLocalPreferences.serviceURL) private var savedServiceURL = ""
    @State private var serviceURLDraft = ""
    @State private var password = ""
    @State private var githubTokenDraft = ""
    @State private var savingGitHubToken = false
    @State private var connectionMessage: String?
    @State private var exportMessage: String?
    @State private var selection = SettingsPane.general
    @AppStorage(HubAppearance.storageKey) private var appearance = HubAppearance.system

    private let model: AppModel
    private let signIn: @MainActor (String) -> Void
    private let logout: @MainActor () -> Void

    init(model: AppModel, signIn: @escaping @MainActor (String) -> Void, logout: @escaping @MainActor () -> Void) {
        self.model = model
        self.signIn = signIn
        self.logout = logout
    }

    var body: some View {
        HStack(spacing: 0) {
            settingsSidebar
                .frame(width: 204)

            Rectangle()
                .fill(palette.separator)
                .frame(width: 1)

            VStack(spacing: 0) {
                paneHeader
                HubDivider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        switch selection {
                        case .general:
                            generalContent
                        case .connection:
                            connectionContent
                        case .localState:
                            localStateContent
                        case .plugins:
                            PluginsSettingsView(model: model.plugins)
                        }
                    }
                    .padding(22)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.background)
        }
        .frame(minWidth: 740, idealWidth: 800, minHeight: 560, idealHeight: 620)
        .background(palette.background)
        .navigationTitle("设置")
        .onAppear { serviceURLDraft = savedServiceURL.isEmpty ? HubEndpoint.baseURL().absoluteString : savedServiceURL }
        .task { await model.githubSync.refreshTokenStatus() }
        .onChange(of: model.session.authenticated) { _, loggedIn in
            if loggedIn { password = "" }
        }
    }

    // MARK: - Sidebar

    private var settingsSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                HubBrandMark(size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text("设置")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(palette.text)
                    Text("Agent Hub \(appVersionText)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.tertiaryText)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .frame(height: HubLayout.topBarHeight)

            HubDivider()

            VStack(alignment: .leading, spacing: 4) {
                sidebarButton(title: "通用", systemImage: "gearshape", pane: .general)
                sidebarButton(title: "连接与账户", systemImage: "person.crop.circle", pane: .connection)
                sidebarButton(title: "更新与诊断", systemImage: "arrow.triangle.2.circlepath", pane: .localState)
                sidebarButton(title: "插件", systemImage: "shippingbox", pane: .plugins)
            }
            .padding(10)

            Spacer()

            HStack(spacing: 8) {
                Circle()
                    .fill(model.session.authenticated ? palette.success : palette.tertiaryText)
                    .frame(width: 7, height: 7)
                Text(sessionStatusTitle)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(palette.surface.opacity(palette.isDark ? 0.65 : 0.9), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(palette.separator, lineWidth: 1)
            }
            .padding(10)
        }
        .background(palette.source)
    }

    private func sidebarButton(title: String, systemImage: String, pane: SettingsPane) -> some View {
        let isSelected = selection == pane
        return Button {
            selection = pane
        } label: {
            HStack(spacing: 9) {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? palette.accent : palette.secondaryText)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? palette.text : palette.secondaryText)
                Spacer()
            }
            .padding(.horizontal, 10)
            .frame(height: 33)
        }
        .buttonStyle(HubSelectableRowStyle(isSelected: isSelected))
    }

    private var paneHeader: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(paneTitle)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(palette.text)
                Text(paneSubtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.secondaryText)
            }
            Spacer()
        }
        .padding(.horizontal, 22)
        .frame(height: HubLayout.topBarHeight)
        .background(palette.surface)
    }

    private var paneTitle: String {
        switch selection {
        case .general: "通用"
        case .connection: "连接与账户"
        case .localState: "更新与诊断"
        case .plugins: "插件"
        }
    }

    private var paneSubtitle: String {
        switch selection {
        case .general: "外观主题、列表展示密度与启动默认视图"
        case .connection: "服务端地址、当前会话状态与凭据登录管理"
        case .localState: "自动更新策略、本机设备凭据与诊断导出"
        case .plugins: "管理此 Mac 上的外部技能源、配置和连接"
        }
    }

    private var appVersionText: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }

    // MARK: - General Pane

    @ViewBuilder
    private var generalContent: some View {
        HubSection(title: "外观主题", label: "应用外观设置", systemImage: "paintbrush") {
            HStack(spacing: 12) {
                ForEach(HubAppearance.allCases) { option in
                    appearanceCard(option)
                }
            }
            .accessibilityLabel("应用外观")

            Text("外观将即时应用到所有窗口和面板；选择「跟随系统」时会随 macOS 外观自动切换。")
                .settingsSupportingText()
        }

        HubSection(title: "资产库偏好", label: "资产库显示设置", systemImage: "square.stack.3d.up") {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("显示列表摘要")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(palette.text)
                        Text("在中栏资产列表中展示资产描述预览")
                            .settingsSupportingText()
                    }
                    Spacer()
                    Toggle("显示列表摘要", isOn: $showSummaries)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }

                HubDivider(opacity: 0.7)

                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("启动时打开")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(palette.text)
                        Text("下次启动应用时默认进入的资产类型")
                            .settingsSupportingText()
                    }
                    Spacer()
                    HubSelect(
                        title: "启动时打开",
                        selection: $defaultKind,
                        options: AssetKind.allCases.map { (kindTitle($0), $0.rawValue) },
                        showsTitle: false
                    )
                    .frame(width: 180)
                }

                HubDivider(opacity: 0.7)

                HStack {
                    Text("支持的资产类型")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.secondaryText)
                    Spacer()
                    HStack(spacing: 6) {
                        ForEach(AssetKind.allCases, id: \.self) { kind in
                            HubBadge(title: kindShortTitle(kind), tone: .neutral, showsDot: false)
                        }
                    }
                }
            }
        }
    }

    private func appearanceCard(_ option: HubAppearance) -> some View {
        let isSelected = appearance == option
        return Button {
            appearance = option
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                appearanceThumbnail(option)
                    .frame(height: 62)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(palette.separator, lineWidth: 1)
                    }

                HStack(spacing: 6) {
                    Text(option.title)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(palette.text)
                    Spacer()
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.accent)
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(
                isSelected ? (palette.isDark ? palette.elevatedSurface : palette.surface) : palette.background,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(isSelected ? palette.accent : palette.separator, lineWidth: isSelected ? 1.5 : 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func appearanceThumbnail(_ option: HubAppearance) -> some View {
        switch option {
        case .light:
            miniWindowPreview(sidebar: Color(hubHex: 0xF1F2F5), canvas: Color(hubHex: 0xFFFFFF), accent: Color(hubHex: 0x5558D9), line: Color.black.opacity(0.08))
        case .dark:
            miniWindowPreview(sidebar: Color(hubHex: 0x111216), canvas: Color(hubHex: 0x1C1E24), accent: Color(hubHex: 0x666DF2), line: Color.white.opacity(0.10))
        case .system:
            HStack(spacing: 0) {
                miniWindowPreview(sidebar: Color(hubHex: 0xF1F2F5), canvas: Color(hubHex: 0xFFFFFF), accent: Color(hubHex: 0x5558D9), line: Color.black.opacity(0.08))
                miniWindowPreview(sidebar: Color(hubHex: 0x111216), canvas: Color(hubHex: 0x1C1E24), accent: Color(hubHex: 0x666DF2), line: Color.white.opacity(0.10))
            }
        }
    }

    private func miniWindowPreview(sidebar: Color, canvas: Color, accent: Color, line: Color) -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                RoundedRectangle(cornerRadius: 2).fill(accent).frame(width: 16, height: 5)
                RoundedRectangle(cornerRadius: 2).fill(line).frame(height: 4)
                RoundedRectangle(cornerRadius: 2).fill(line).frame(width: 22, height: 4)
                Spacer()
            }
            .padding(7)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(sidebar)

            Rectangle().fill(line).frame(width: 1)

            VStack(alignment: .leading, spacing: 5) {
                RoundedRectangle(cornerRadius: 3).fill(line).frame(height: 8)
                RoundedRectangle(cornerRadius: 3).fill(line).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(7)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(canvas)
        }
    }

    // MARK: - Connection & Account Pane

    @ViewBuilder
    private var connectionContent: some View {
        HubSection(title: "当前账户与会话", label: "当前账户信息", systemImage: "person.crop.circle") {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(palette.subtleSurface)
                    Text(String((model.session.accountName ?? model.session.displayName).prefix(1)).uppercased())
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(palette.text)
                }
                .frame(width: 38, height: 38)
                .overlay { Circle().stroke(palette.separator, lineWidth: 1) }

                VStack(alignment: .leading, spacing: 3) {
                    Text(model.session.accountName ?? "尚未登录")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.text)
                        .textSelection(.enabled)
                    Text(HubEndpoint.baseURL().absoluteString)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(palette.secondaryText)
                }

                Spacer()

                HubBadge(
                    title: sessionStatusTitle,
                    tone: sessionStatusTone,
                    systemImage: sessionStatusImage
                )
            }

            if let failure = model.session.failure {
                HubErrorBanner(failure: failure)
            }

            SessionControls(session: model.session)

            if let detail = model.session.credentialFailureDetail {
                VStack(alignment: .leading, spacing: 6) {
                    Text(detail.diagnosticText)
                        .font(.caption.monospaced())
                        .foregroundStyle(palette.secondaryText)
                        .textSelection(.enabled)
                    Button("复制凭据诊断") {
                        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "development"
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(detail.diagnosticText + "; build=" + build, forType: .string)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }

        HubSection(title: "重新登录或切换账户", label: "账户登录操作", systemImage: "key") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    HubInput("显示名", text: Bindable(model.session).displayName)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("密码")
                            .font(HubControlMetrics.labelFont.weight(.medium))
                            .foregroundStyle(palette.secondaryText)
                        SecureField("密码", text: $password)
                            .textFieldStyle(HubInputStyle())
                            .textContentType(.password)
                            .accessibilityLabel("密码")
                    }
                }

                Text("密码不写入设置。本地退出后，已安装的文件会保留；重新登录或退出前会先处理未保存的草稿。")
                    .settingsSupportingText()

                HStack {
                    HubAction(
                        title: "本地退出",
                        label: "本地退出登录",
                        enabled: !model.session.isBusy && model.session.authenticated,
                        role: .destructive
                    ) {
                        logout()
                    }
                    Spacer()
                    HubAction(
                        title: model.session.phase == .loading ? "正在重新登录…" : "重新登录",
                        label: "使用显示名和密码重新登录",
                        enabled: !model.session.isBusy,
                        systemImage: "arrow.clockwise"
                    ) {
                        let entered = password
                        signIn(entered)
                    }
                }
            }
        }

        HubSection(title: "服务连接地址", label: "服务地址配置", systemImage: "link") {
            HubInput("服务地址", text: $serviceURLDraft)
                .accessibilityLabel("服务地址")

            if HubLocalPreferences.validatedServiceURL(serviceURLDraft) == nil {
                Text("请输入有效的 HTTP 或 HTTPS 地址，不能包含用户名、密码、查询参数或片段。")
                    .foregroundStyle(palette.error)
                    .font(.caption)
            }

            HStack(spacing: 8) {
                Button("保存连接地址") {
                    guard let url = HubLocalPreferences.validatedServiceURL(serviceURLDraft) else { return }
                    savedServiceURL = url.absoluteString
                    connectionMessage = "已保存，重启应用后连接新地址。"
                }
                .disabled(HubLocalPreferences.validatedServiceURL(serviceURLDraft) == nil)

                Button("恢复默认地址") {
                    savedServiceURL = ""
                    serviceURLDraft = ProcessInfo.processInfo.environment["AGENT_HUB_BASE_URL"] ?? "http://127.0.0.1:3040"
                    connectionMessage = "已恢复默认地址，重启应用后生效。"
                }
                Spacer()
            }

            if let connectionMessage {
                Text(connectionMessage)
                    .font(.caption)
                    .foregroundStyle(palette.success)
            }
            Text("当前连接：\(HubEndpoint.baseURL().absoluteString)。保存的地址优先于环境变量，下次启动时生效。")
                .settingsSupportingText()
        }
    }

    // MARK: - Local State, Updates & Diagnostics Pane

    @ViewBuilder
    private var localStateContent: some View {
        HubSection(title: "GitHub 技能自动同步", label: "GitHub 上游自动同步设置", systemImage: "arrow.triangle.branch") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("定时拉取 GitHub 技能并同步到服务端")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(palette.text)
                        Text("应用运行期间由客户端检查已关联 GitHub 链接的 Skill；文件变化时自动发布新版本到服务端，本机开启自动更新的 Agent 随之自动更新。")
                            .settingsSupportingText()
                    }
                    Spacer()
                    Toggle("启用 GitHub 自动同步", isOn: Bindable(model.githubSync).enabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }

                HubDivider(opacity: 0.7)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("检查周期")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(palette.text)
                        Text("周期不宜过短，避免触发 GitHub 匿名 API 速率限制")
                            .settingsSupportingText()
                    }
                    Spacer()
                    HubSelect(
                        title: "GitHub 检查周期",
                        selection: Bindable(model.githubSync).intervalMinutes,
                        options: [
                            ("每 15 分钟", 15),
                            ("每 30 分钟", 30),
                            ("每 1 小时", 60),
                            ("每 3 小时", 180),
                        ],
                        showsTitle: false
                    )
                    .frame(width: 150)
                    .disabled(!model.githubSync.enabled)
                }

                HStack(spacing: 10) {
                    HubAction(
                        title: model.githubSync.isSyncing ? "正在同步…" : "立即同步 GitHub 技能",
                        label: "立即检查所有已关联 GitHub 的 Skill",
                        enabled: model.session.authenticated && !model.githubSync.isSyncing,
                        role: .secondary,
                        systemImage: "arrow.triangle.2.circlepath"
                    ) {
                        Task { await model.githubSync.syncAllTrackedSkills() }
                    }
                    if !model.githubSync.summaryStatus.isEmpty {
                        Text(model.githubSync.summaryStatus)
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(2)
                    } else if let checkedAt = model.githubSync.lastCheckedAt {
                        Text("上次检查：\(checkedAt.formatted(date: .omitted, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(palette.tertiaryText)
                    }
                    Spacer()
                }

                HubDivider(opacity: 0.7)

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("GitHub 访问令牌（支持私有仓库）")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(palette.text)
                            Text("可选。使用 Fine-grained PAT（仅需目标仓库 Contents: Read-only 权限），可拉取私有仓库并将 API 限额提升至 5,000 次/小时。")
                                .settingsSupportingText()
                        }
                        Spacer()
                        if model.githubSync.hasGitHubToken {
                            HubBadge(
                                title: model.githubSync.githubTokenPreview ?? "已配置",
                                tone: .success,
                                systemImage: "key.fill"
                            )
                        } else {
                            HubBadge(title: "仅公开仓库", tone: .neutral, showsDot: false)
                        }
                    }

                    HStack(spacing: 8) {
                        SecureField("粘贴 GitHub Personal Access Token (ghp_ / github_pat_)", text: $githubTokenDraft)
                            .textFieldStyle(HubInputStyle())
                            .accessibilityLabel("GitHub 访问令牌")

                        HubAction(
                            title: savingGitHubToken ? "保存中…" : "保存到钥匙串",
                            label: "将 GitHub 令牌保存到 macOS 钥匙串",
                            enabled: !savingGitHubToken && !githubTokenDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                            role: .secondary,
                            systemImage: "key"
                        ) {
                            savingGitHubToken = true
                            let draft = githubTokenDraft
                            Task {
                                defer { savingGitHubToken = false }
                                if await model.githubSync.saveGitHubToken(draft) {
                                    githubTokenDraft = ""
                                }
                            }
                        }

                        if model.githubSync.hasGitHubToken {
                            HubAction(
                                title: "移除",
                                label: "从钥匙串移除 GitHub 令牌",
                                enabled: !savingGitHubToken,
                                role: .destructive
                            ) {
                                savingGitHubToken = true
                                Task {
                                    defer { savingGitHubToken = false }
                                    await model.githubSync.clearGitHubToken()
                                }
                            }
                        }
                    }

                    if let error = model.githubSync.tokenErrorMessage {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(palette.error)
                    } else if let msg = model.githubSync.tokenStatusMessage {
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(palette.success)
                    }

                    Text("令牌仅保存在本机 macOS 钥匙串，仅发送至 https://api.github.com，绝不上传至 Agent Hub 服务端或重定向至其他域名。")
                        .settingsSupportingText()
                }
            }
        }

        HubSection(title: "本机 Agent 自动更新", label: "自动更新设置", systemImage: "arrow.triangle.2.circlepath") {
            Text("安装时默认开启自动更新；在「已安装」页面可单独关闭，为指定安装固定版本。应用运行并连接服务时自动检查更新，退出应用后不在后台运行。")
                .settingsSupportingText()

            HStack(spacing: 10) {
                HubAction(
                    title: model.installations.isBusy ? "正在检查…" : "现在检查更新",
                    label: "立即检查已安装资产更新",
                    enabled: model.session.authenticated && !model.installations.isBusy,
                    role: .secondary,
                    systemImage: "arrow.clockwise"
                ) {
                    Task { await model.installations.checkForUpdates() }
                }
                if !model.installations.status.isEmpty {
                    Text(model.installations.status)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer()
            }
        }

        HubSection(title: "此 Mac 与设备凭据", label: "设备与凭据信息", systemImage: "macbook") {
            Text("登录后自动维护此 Mac 的设备身份，用于区分多台电脑的安装记录与更新；项目路径仅保存在本机。")
                .settingsSupportingText()

            if let deviceID = model.session.thisDeviceID {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("本机 Device ID")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                        Text(deviceID)
                            .font(.caption.monospaced())
                            .foregroundStyle(palette.text)
                            .textSelection(.enabled)
                    }
                    Spacer()
                    HubAction(title: "吊销本机凭据", label: "吊销此 Mac 的凭据", role: .destructive) {
                        Task { await model.session.revokeThisDeviceCredential() }
                    }
                }
                .padding(11)
                .background(palette.subtleSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }

            DisclosureGroup("查看账户下全部设备 (\(model.session.devices.count))") {
                VStack(alignment: .leading, spacing: 10) {
                    if model.session.devices.isEmpty {
                        Text("当前没有可显示的设备。登录后仅展示 /me 实际返回的设备列表。")
                            .settingsSupportingText()
                    } else {
                        ForEach(model.session.devices, id: \.id.raw) { device in
                            SettingsDeviceRow(device: device)
                        }
                    }
                }
                .padding(.top, 8)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(palette.secondaryText)
            .tint(palette.accent)
        }

        HubSection(title: "诊断导出", label: "导出本机诊断", systemImage: "stethoscope") {
            Text("导出包含应用版本、连接状态、资产计数与错误码的脱敏 JSON 文件，不包含访问令牌、资产正文或本机路径。")
                .settingsSupportingText()

            HStack(spacing: 10) {
                HubAction(title: "导出本机诊断…", label: "导出诊断 JSON 文件", role: .secondary, systemImage: "square.and.arrow.up") {
                    exportDiagnostics()
                }
                if let exportMessage {
                    Text(exportMessage)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer()
            }
        }
    }

    // MARK: - Helpers

    private func exportDiagnostics() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "AgentHub-diagnostics.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let report: [String: Any] = [
            "formatVersion": 1,
            "createdAt": ISO8601DateFormatter().string(from: Date()),
            "appVersion": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "development",
            "systemVersion": ProcessInfo.processInfo.operatingSystemVersionString,
            "sessionState": sessionStatusTitle,
            "assetKind": model.browser.kind.rawValue,
            "loadedAssets": model.browser.assets.count,
            "devices": model.session.devices.count,
            "activity": model.activity.events.map { event in
                ["action": event.action, "outcome": event.outcome.rawValue,
                 "errorCode": event.failure?.code ?? ""]
            },
        ]
        do {
            let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: url, options: .atomic)
            exportMessage = "诊断文件已导出。"
        } catch {
            exportMessage = "导出失败：\(error.localizedDescription)"
        }
    }

    private var sessionStatusTitle: String {
        if model.session.phase == .loading { return "正在登录" }
        if model.session.phase == .ready, model.session.authenticated { return "已连接" }
        switch model.session.phase {
        case .signedOut: return "未登录"
        case .loading: return "正在登录"
        case .readingCredential: return "正在读取钥匙串"
        case .validatingMe: return "正在验证账户"
        case .ready: return "会话未认证"
        case .failed: return "登录失败"
        }
    }

    private var sessionStatusTone: HubBadgeTone {
        if model.session.phase == .ready, model.session.authenticated { return .success }
        switch model.session.phase {
        case .signedOut: return .neutral
        case .loading, .readingCredential, .validatingMe: return .info
        case .ready: return .warning
        case .failed: return .error
        }
    }

    private var sessionStatusImage: String {
        if model.session.isBusy { return "arrow.triangle.2.circlepath" }
        if model.session.phase == .ready, model.session.authenticated { return "checkmark.circle.fill" }
        return model.session.phase == .failed ? "exclamationmark.circle.fill" : "circle"
    }
}

private enum SettingsPane: Hashable {
    case plugins
    case general
    case connection
    case localState
}

private struct SettingsDeviceRow: View {
    @Environment(\.hubPalette) private var palette
    let device: Device

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(device.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.text)
                Spacer()
                HubBadge(
                    title: device.credentialId == nil ? "无凭据" : "已关联凭据",
                    tone: device.credentialId == nil ? .neutral : .info
                )
            }
            Text(device.id.raw)
                .font(.caption.monospaced())
                .foregroundStyle(palette.secondaryText)
                .textSelection(.enabled)
            HStack(spacing: 14) {
                Text("最近在线：\(device.lastSeenAt?.raw ?? "尚无记录")")
                Text("创建于：\(device.createdAt.raw)")
            }
            .font(.caption2)
            .foregroundStyle(palette.tertiaryText)
        }
        .padding(10)
        .background(palette.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("设备 \(device.name)，ID \(device.id.raw)")
    }
}

private extension View {
    func settingsSupportingText() -> some View {
        modifier(SettingsSupportingText())
    }
}

private struct SettingsSupportingText: ViewModifier {
    @Environment(\.hubPalette) private var palette

    func body(content: Content) -> some View {
        content
            .font(.caption)
            .foregroundStyle(palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}
