import AgentHubContract
import AgentHubUI
import AppKit
import UniformTypeIdentifiers
import Foundation
import SwiftUI

/// Native settings for the capabilities exposed by the current app models.
///
/// Session actions are supplied by the shared draft coordinator. The view shows
/// actual persistence state without exposing credentials or implying deployability.
struct SettingsView: View {
    @Environment(\.hubPalette) private var palette
    @AppStorage(HubLocalPreferences.showSummaries) private var showSummaries = true
    @AppStorage(HubLocalPreferences.defaultKind) private var defaultKind = "skill"
    @AppStorage(HubLocalPreferences.serviceURL) private var savedServiceURL = ""
    @State private var serviceURLDraft = ""
    @State private var password = ""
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
        TabView(selection: $selection) {
            settingsPanel {
                generalContent
            }
            .tabItem { Label("通用", systemImage: "gearshape") }
            .tag(SettingsPane.general)

            settingsPanel {
                connectionContent
            }
            .tabItem { Label("连接与账户", systemImage: "link") }
            .tag(SettingsPane.connection)

            settingsPanel {
                localStateContent
            }
            .tabItem { Label("更新与诊断", systemImage: "arrow.triangle.2.circlepath") }
            .tag(SettingsPane.localState)
        }
        .frame(minWidth: 660, idealWidth: 740, minHeight: 540, idealHeight: 620)
        .background(palette.background)
        .navigationTitle("设置")
        .onAppear { serviceURLDraft = savedServiceURL.isEmpty ? HubEndpoint.baseURL().absoluteString : savedServiceURL }
        .onChange(of: model.session.authenticated) { _, loggedIn in
            if loggedIn { password = "" }
        }
    }

    @ViewBuilder
    private var generalContent: some View {
        Section("外观") {
            LabeledContent("应用外观") {
                HubRadioGroup(title: "应用外观", selection: $appearance,
                    options: HubAppearance.allCases.map { ($0.title, $0) })
            }
            .accessibilityLabel("应用外观")
            Text("外观立即应用到所有窗口，并在下次启动时保留。选择“跟随系统”将随 macOS 外观自动切换。")
                .settingsSupportingText()
        }

        Section("资产库") {
            LabeledContent("可用类型") {
                Text("Command · Skill · Prompt · Rule")
                    .foregroundStyle(palette.text)
            }
            Toggle("显示列表摘要", isOn: $showSummaries)
            HubSelect(title: "启动时打开", selection: $defaultKind,
                options: AssetKind.allCases.map { (kindTitle($0), $0.rawValue) })
            Text("摘要和窗口显示状态自动保存；启动资源类型在下次启动时应用。")
                .settingsSupportingText()
        }


    }

    @ViewBuilder
    private var connectionContent: some View {
        Section("连接") {
            HubInput("服务地址", text: $serviceURLDraft)
                .textFieldStyle(HubInputStyle())
                .accessibilityLabel("服务地址")
            HStack {
                Button("保存连接地址") {
                    guard let url = HubLocalPreferences.validatedServiceURL(serviceURLDraft) else { return }
                    savedServiceURL = url.absoluteString
                    connectionMessage = "已保存，重启应用后连接新地址。"
                }
                .disabled(HubLocalPreferences.validatedServiceURL(serviceURLDraft) == nil)
                Button("使用默认地址") {
                    savedServiceURL = ""
                    serviceURLDraft = ProcessInfo.processInfo.environment["AGENT_HUB_BASE_URL"] ?? "http://127.0.0.1:3040"
                    connectionMessage = "已恢复默认地址，重启应用后生效。"
                }
            }
            if HubLocalPreferences.validatedServiceURL(serviceURLDraft) == nil {
                Text("请输入有效的 HTTP 或 HTTPS 地址，不能包含用户名、密码、查询参数或片段。")
                    .foregroundStyle(palette.error)
                    .font(.caption)
            }
            if let connectionMessage { Text(connectionMessage).settingsSupportingText() }
            Text("当前连接：\(HubEndpoint.baseURL().absoluteString)。保存的地址优先于环境变量，下次启动时生效。")
                .settingsSupportingText()

            LabeledContent("显示名") {
                HubInput("显示名", text: Bindable(model.session).displayName, showsTitle: false)
                    .labelsHidden()
                    .textFieldStyle(HubInputStyle())
                    .frame(maxWidth: 260)
                    .accessibilityLabel("显示名")
            }

            LabeledContent("密码") {
                SecureField("密码", text: $password)
                    .textFieldStyle(HubInputStyle())
                    .textContentType(.password)
                    .frame(maxWidth: 260)
                    .accessibilityLabel("密码")
            }
            Text("重新登录使用上面的显示名和这里输入的密码。密码不写入设置。")
                .settingsSupportingText()
        }

        Section {
            LabeledContent("当前账户") {
                Text(model.session.accountName ?? "尚未登录")
                    .foregroundStyle(palette.text)
                    .textSelection(.enabled)
            }
            LabeledContent("会话状态") {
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
                Text(detail.diagnosticText)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                Button("复制凭据诊断") {
                    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "development"
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(detail.diagnosticText + "; build=" + build, forType: .string)
                }
            }
            HStack {
                Button("本地退出", action: logout)
                    .disabled(model.session.isBusy || !model.session.authenticated)
                Spacer()
                HubAction(
                    title: model.session.phase == .loading ? "正在重新登录" : "重新登录",
                    label: "使用显示名和密码重新登录",
                    enabled: !model.session.isBusy,
                    systemImage: "arrow.clockwise"
                ) {
                    let entered = password
                    signIn(entered)
                }
            }
        } header: {
            Text("账户")
        } footer: {
            Text("登录后可管理服务端资产并安装到此 Mac。本地退出后，已经安装的文件会保留；重新登录或退出前会先处理未保存的草稿。")
        }
    }

    @ViewBuilder
    private var devicesContent: some View {
        Section {
            if model.session.devices.isEmpty {
                Text("当前没有可显示的设备。登录后，这里仅展示 /me 实际返回的 devices。")
                    .settingsSupportingText()
            } else {
                ForEach(model.session.devices, id: \.id.raw) { device in
                    SettingsDeviceRow(device: device)
                }
            }
        } header: {
            Text("已有设备")
        } footer: {
            if let deviceID = model.session.thisDeviceID {
                Text("此 Mac 的 Device ID 已记在本机：\(deviceID)。它不是凭据。")
                    .settingsSupportingText()
                Button("吊销此 Mac 的凭据") {
                    Task { await model.session.revokeThisDeviceCredential() }
                }
                Text("吊销后这条设备还在，当前 PAT 失效，本机退出登录。下次登录会为同一 Device ID 签发新 PAT。")
                    .settingsSupportingText()
            }
            Text("Device ID 用于标识设备，本身不是凭据。没有本机记录时，不能把账户下的某一行当成此 Mac。")
        }

        Section("访问令牌") {
            SettingsCapabilityRow(
                title: "PAT 列表与吊销",
                detail: "此 Mac 可以吊销当前 credentialId。账户下其他设备的 PAT 列表仍未接入，界面不显示令牌明文。"
            )
            Text("登录凭据保存在系统钥匙串。开发与正式应用相互隔离，不与 CLI 或 Helper 共享。")
                .settingsSupportingText()
        }
    }

    @ViewBuilder
    private var localStateContent: some View {
        Section("资产更新") {
            Text("安装时默认开启自动更新；在“已安装”中可单独关闭，为该安装固定版本。")
                .settingsSupportingText()
            Text("应用运行并连接服务时检查更新，重新打开后会继续检查。退出应用后不运行更新任务。")
                .settingsSupportingText()
            Button("现在检查更新") { Task { await model.installations.checkForUpdates() } }
                .disabled(!model.session.authenticated || model.installations.isBusy)
            if !model.installations.status.isEmpty {
                Text(model.installations.status).settingsSupportingText()
            }
        }
        Section("此 Mac") {
            Text("登录后自动维护电脑身份，用于区分多台电脑的安装和更新。项目路径只保存在本机。")
                .settingsSupportingText()
            DisclosureGroup("设备与凭据详情") { devicesContent }
        }
        Section("诊断") {
            Button("导出本机诊断…", action: exportDiagnostics)
            Text("包含版本、连接状态、数量和错误码，不包含凭据、资产正文或本机目录路径。")
                .settingsSupportingText()
            if let exportMessage { Text(exportMessage).settingsSupportingText() }
        }
    }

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
        if model.session.phase == .loading {
            return "正在登录"
        }
        if model.session.phase == .ready, model.session.authenticated {
            return "已连接"
        }
        switch model.session.phase {
        case .signedOut:
            return "未登录"
        case .loading: return "正在登录"
        case .readingCredential: return "正在读取钥匙串"
        case .validatingMe: return "正在验证账户"
        case .ready:
            return "会话未认证"
        case .failed:
            return "登录失败"
        }
    }

    private var sessionStatusTone: HubBadgeTone {
        if model.session.phase == .ready, model.session.authenticated {
            return .success
        }
        switch model.session.phase {
        case .signedOut:
            return .neutral
        case .loading, .readingCredential, .validatingMe:
            return .info
        case .ready:
            return .warning
        case .failed:
            return .error
        }
    }

    private var sessionStatusImage: String {
        if model.session.isBusy {
            return "arrow.triangle.2.circlepath"
        }
        if model.session.phase == .ready, model.session.authenticated {
            return "checkmark.circle.fill"
        }
        return model.session.phase == .failed ? "exclamationmark.circle.fill" : "circle"
    }

    private var debugSandboxPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AgentHub/debug-sandbox", isDirectory: true)
            .path
    }

    private func settingsPanel<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        Form(content: content)
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .background(palette.background)
            .foregroundStyle(palette.text)
    }
}

private enum SettingsPane: Hashable {
    case general
    case connection
    case devices
    case localState
}

private struct SettingsDeviceRow: View {
    @Environment(\.hubPalette) private var palette

    let device: Device

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(device.name)
                    .font(.headline)
                    .foregroundStyle(palette.text)
                Spacer()
                HubBadge(
                    title: device.credentialId == nil ? "无 credentialId" : "有 credentialId",
                    tone: device.credentialId == nil ? .neutral : .info
                )
            }

            Text(device.id.raw)
                .font(.caption.monospaced())
                .foregroundStyle(palette.secondaryText)
                .textSelection(.enabled)

            if let credentialID = device.credentialId?.raw {
                Text("credentialId：\(credentialID)")
                    .font(.caption.monospaced())
                    .foregroundStyle(palette.secondaryText)
                    .textSelection(.enabled)
            }

            HStack(spacing: 16) {
                Text("最近在线：\(device.lastSeenAt?.raw ?? "尚无记录")")
                Text("创建于：\(device.createdAt.raw)")
            }
            .font(.caption)
            .foregroundStyle(palette.secondaryText)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("设备 \(device.name)，ID \(device.id.raw)")
    }
}

private struct SettingsCapabilityRow: View {
    @Environment(\.hubPalette) private var palette

    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .foregroundStyle(palette.text)
                Spacer()
                HubBadge(title: "尚未接入", tone: .neutral, systemImage: "minus.circle")
            }
            Text(detail)
                .settingsSupportingText()
        }
        .padding(.vertical, 3)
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
