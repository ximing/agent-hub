import AgentHubContract
import AgentHubUI
import Foundation
import SwiftUI

/// Native settings for the capabilities exposed by the current app models.
///
/// Prototype-only controls are intentionally represented as unavailable states;
/// this view does not persist credentials or claim that a session is deployable.
struct SettingsView: View {
    @Environment(\.hubPalette) private var palette
    @State private var selection = SettingsPane.general

    private let model: AppModel

    init(model: AppModel) {
        self.model = model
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
                devicesContent
            }
            .tabItem { Label("设备与令牌", systemImage: "laptopcomputer") }
            .tag(SettingsPane.devices)

            settingsPanel {
                localStateContent
            }
            .tabItem { Label("本地状态", systemImage: "internaldrive") }
            .tag(SettingsPane.localState)
        }
        .frame(minWidth: 660, idealWidth: 740, minHeight: 540, idealHeight: 620)
        .background(palette.background)
        .navigationTitle("设置")
    }

    @ViewBuilder
    private var generalContent: some View {
        Section("外观") {
            LabeledContent("应用外观") {
                HubBadge(
                    title: "跟随 macOS",
                    tone: .info,
                    systemImage: "circle.lefthalf.filled"
                )
            }
            Text("当前由 HubPalette 根据系统浅色或深色外观解析颜色；尚未提供独立外观偏好或持久化设置。")
                .settingsSupportingText()
        }

        Section("资产库") {
            LabeledContent("可用类型") {
                Text("Command · Skill · Prompt · Rule")
                    .foregroundStyle(palette.text)
            }
            LabeledContent("列表正文摘要") {
                HubBadge(title: "尚未接入", tone: .neutral)
            }
            Text("当前资产列表显示标题与 slug；摘要显示开关是目标能力，不能在此更改。")
                .settingsSupportingText()
        }

        Section("通知") {
            SettingsCapabilityRow(
                title: "部署与后台编译通知",
                detail: "目标能力：部署需要人工处理或后台编译失败时通知。当前不会发送系统通知，也没有可保存的通知偏好。"
            )
        }
    }

    @ViewBuilder
    private var connectionContent: some View {
        Section("连接") {
            LabeledContent("服务地址") {
                Text(HubEndpoint.baseURL().absoluteString)
                    .font(.body.monospaced())
                    .foregroundStyle(palette.text)
                    .textSelection(.enabled)
                    .multilineTextAlignment(.trailing)
            }
            Text("地址来自 AGENT_HUB_BASE_URL，未设置时使用 http://127.0.0.1:3040。当前不能在此编辑并保存地址。")
                .settingsSupportingText()

            LabeledContent("显示名") {
                TextField("显示名", text: Bindable(model.session).displayName)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                    .accessibilityLabel("显示名")
            }

            LabeledContent("密码") {
                HubBadge(
                    title: HubEndpoint.password.isEmpty ? "环境变量未设置" : "已从环境变量读取",
                    tone: HubEndpoint.password.isEmpty ? .warning : .success,
                    systemImage: HubEndpoint.password.isEmpty ? "exclamationmark.triangle" : "checkmark.circle"
                )
            }
            Text("密码只从 AGENT_HUB_PASSWORD 读取，不明文展示，也不由此界面保存。未设置时重新登录会返回现有校验错误。")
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
            HStack {
                Spacer()
                HubAction(
                    title: model.session.phase == .loading ? "正在重新登录" : "重新登录",
                    label: "使用环境变量密码重新登录",
                    enabled: model.session.phase != .loading,
                    systemImage: "arrow.clockwise"
                ) {
                    Task {
                        await model.session.signIn(
                            displayName: model.session.displayName,
                            password: HubEndpoint.password
                        )
                    }
                }
            }
        } header: {
            Text("账户")
        } footer: {
            Text("Ready 仅表示登录及账户、设备读取完成，不代表正式部署已开放。重新登录会替换当前会话并重新读取 devices。")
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
            Text("Device ID 用于标识设备，本身不是凭据。当前会话不能据此判定哪一行是此 Mac。")
        }

        Section("访问令牌") {
            SettingsCapabilityRow(
                title: "PAT 列表与吊销",
                detail: "尚未接入。当前仅显示设备返回的 credentialId，不提供 PAT 明文、预览列表或吊销操作。目标能力是按设备独立管理与吊销 PAT。"
            )
            SettingsCapabilityRow(
                title: "macOS 钥匙串",
                detail: "尚未接入。当前登录签发的访问令牌只用于现有内存会话；此设置不会把密码或令牌写入 Keychain。Keychain 持久化是目标能力。"
            )
        }
    }

    @ViewBuilder
    private var localStateContent: some View {
        Section("部署") {
            LabeledContent("正式部署") {
                HubBadge(
                    title: "尚未开放",
                    tone: .warning,
                    systemImage: "lock.fill"
                )
            }
            LabeledContent("本地门禁") {
                Text(model.deploy.localGateCode)
                    .font(.body.monospaced())
                    .foregroundStyle(palette.warning)
                    .textSelection(.enabled)
            }
            Text(model.deploy.localGateMessage)
                .settingsSupportingText()
            Text("登录 Ready、绑定记录或服务端 begin 响应都不等于正式 Agent 安装或运行时验证。")
                .settingsSupportingText()

            LabeledContent("当前本地结果") {
                Text(model.deploy.statusTitle)
                    .foregroundStyle(palette.text)
            }
            if !model.deploy.serverMessage.isEmpty {
                Text(model.deploy.serverMessage)
                    .settingsSupportingText()
            }
        }

        Section("调试沙盒") {
            LabeledContent("目标路径") {
                Text(debugSandboxPath)
                    .font(.caption.monospaced())
                    .foregroundStyle(palette.text)
                    .textSelection(.enabled)
                    .multilineTextAlignment(.trailing)
            }
            if !model.deploy.sandboxPath.isEmpty {
                LabeledContent("本次写入路径") {
                    Text(model.deploy.sandboxPath)
                        .font(.caption.monospaced())
                        .foregroundStyle(palette.text)
                        .textSelection(.enabled)
                        .multilineTextAlignment(.trailing)
                }
            }
            Text("该路径仅供显式调试部署使用。目标路径不代表目录已创建；写入调试目录也不代表已安装到已认证客户端。")
                .settingsSupportingText()
        }

        Section("恢复与后台任务") {
            SettingsCapabilityRow(
                title: "Manifest、Journal 与诊断导出",
                detail: "尚未接入统一 GUI。当前没有可据此宣称状态正常或存在冲突的数据，也不提供恢复中心、清空或诊断导出按钮；这些是目标能力。"
            )
            SettingsCapabilityRow(
                title: "登录 Helper 与后台更新",
                detail: "尚未接入 SMAppService。当前没有登录 Helper、自动检查待部署变更或对应开关；后台更新是目标能力。"
            )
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
        case .loading:
            return "正在登录"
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
        case .loading:
            return .info
        case .ready:
            return .warning
        case .failed:
            return .error
        }
    }

    private var sessionStatusImage: String {
        if model.session.phase == .loading {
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
