import AgentHubContract
import AgentHubUI
import AppKit
import SwiftUI

enum HubEndpoint {
    static func baseURL() -> URL {
        let raw = ProcessInfo.processInfo.environment["AGENT_HUB_BASE_URL"] ?? "http://127.0.0.1:3040"
        return URL(string: raw) ?? URL(string: "http://127.0.0.1:3040")!
    }

    static var password: String {
        ProcessInfo.processInfo.environment["AGENT_HUB_PASSWORD"] ?? ""
    }
}

@main
struct AgentHubApp: App {
    @State private var model = AppModel { token in
        LiveHubAPI(baseURL: HubEndpoint.baseURL(), bearerToken: token)
    }

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
        }
        .commands {
            HubCommands(model: model)
        }
    }
}

struct HubCommands: Commands {
    var model: AppModel

    var body: some Commands {
        CommandMenu("管理") {
            Button("登录") {
                Task { await model.session.signIn(displayName: model.session.displayName, password: HubEndpoint.password) }
            }
            .keyboardShortcut("l", modifiers: .command)
            .accessibilityLabel("登录")

            Button("Command 命令") { Task { await model.reloadKind(.command) } }
                .keyboardShortcut("1", modifiers: .command)
                .accessibilityLabel("列出 Command")
            Button("Skill 技能") { Task { await model.reloadKind(.skill) } }
                .keyboardShortcut("2", modifiers: .command)
                .accessibilityLabel("列出 Skill")
            Button("Prompt 提示") { Task { await model.reloadKind(.prompt) } }
                .keyboardShortcut("3", modifiers: .command)
                .accessibilityLabel("列出 Prompt")
            Button("Rule 规则") { Task { await model.reloadKind(.rule) } }
                .keyboardShortcut("4", modifiers: .command)
                .accessibilityLabel("列出 Rule")
            Button("搜索") { model.requestFocus(.search) }
                .keyboardShortcut("f", modifiers: .command)
                .accessibilityLabel("搜索当前类型")
            Button("新建 Prompt") { Task { await model.createPrompt() } }
                .keyboardShortcut("n", modifiers: .command)
                .accessibilityLabel("新建 Prompt")
            Button("版本列表") {
                model.revisions.open(assetID: model.browser.selectedID ?? model.prompt.assetID)
                model.requestFocus(.revisionList)
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .accessibilityLabel("打开版本列表")
            Button("复制填写后的正文") {
                model.prompt.requestCopy()
                pasteCopiedText(model.prompt.copyText)
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .accessibilityLabel("复制填写后的 Prompt 正文")
            Button("提交绑定") {
                Task { await model.binding.submit(assetID: model.browser.selectedID ?? model.prompt.assetID) }
            }
            .keyboardShortcut("b", modifiers: [.command, .shift])
            .accessibilityLabel("提交绑定")
            Button("请求部署") { Task { await model.deploy.attempt() } }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .accessibilityLabel("请求部署，不会写入本机配置")
        }
    }
}

func pasteCopiedText(_ text: String?) {
    guard let text else { return }
    let board = NSPasteboard.general
    board.clearContents()
    board.setString(text, forType: .string)
}

struct RootView: View {
    @Environment(\.colorScheme) private var colorScheme
    var model: AppModel

    var body: some View {
        Group {
            if model.session.authenticated {
                MainView(model: model)
            } else {
                LoginView(model: model)
            }
        }
        .environment(\.hubPalette, HubPalette.resolve(colorScheme))
        .background(HubPalette.resolve(colorScheme).background)
        .foregroundStyle(HubPalette.resolve(colorScheme).text)
        .frame(minWidth: 980, minHeight: 680)
    }
}

struct LoginView: View {
    @Environment(\.hubPalette) private var palette
    @FocusState private var focus: HubFieldFocus?
    var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Agent Hub")
                .font(.largeTitle.weight(.semibold))
                .foregroundStyle(palette.text)
                .accessibilityAddTraits(.isHeader)
            Text("管理面连接到 \(HubEndpoint.baseURL().absoluteString)。密码只从环境变量 AGENT_HUB_PASSWORD 读取，不会写入界面或仓库。")
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            HubField(
                title: "显示名",
                text: Bindable(model.session).displayName,
                focus: $focus,
                target: .displayName
            )
            if HubEndpoint.password.isEmpty {
                Text("未设置 AGENT_HUB_PASSWORD。登录不会发送。")
                    .foregroundStyle(palette.warning)
                    .accessibilityLabel("未设置环境变量 AGENT_HUB_PASSWORD")
            } else {
                Text("已从环境变量读到密码，不在界面显示。")
                    .foregroundStyle(palette.secondaryText)
                    .accessibilityLabel("密码已从环境变量读取")
            }
            if let failure = model.session.failure {
                HubErrorBanner(failure: failure)
            }
            HubAction(title: model.session.phase == .loading ? "正在登录" : "登录", label: "登录", enabled: model.session.phase != .loading) {
                Task { await model.session.signIn(displayName: model.session.displayName, password: HubEndpoint.password) }
            }
            .keyboardShortcut(.defaultAction)
            Text("键盘：Tab 到显示名，Return 登录，或按 Command-L。")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .accessibilityLabel("键盘路径：Tab 到显示名，Return 登录，或按 Command-L")
            Spacer()
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { focus = .displayName }
    }
}
