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

enum HubDestination: Hashable {
    case assets(AssetKind)
    case editor
    case revisions
    case projects
    case `import`
    case deployment
    case activity
}

@MainActor
@Observable
final class HubShellState {
    var destination: HubDestination = .assets(.prompt)
    var showsInspector = true
    var presentsPromptUse = false
    var presentsDeployment = false
    var isSaving = false
    var saveFailure: PresentedFailure?
    var saveStatus: String?
}

@main
struct AgentHubApp: App {
    @State private var model = AppModel { token in
        LiveHubAPI(baseURL: HubEndpoint.baseURL(), bearerToken: token)
    }
    @State private var shell = HubShellState()

    var body: some Scene {
        WindowGroup("Agent Hub") {
            RootView(model: model, shell: shell)
        }
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified)
        .commands {
            HubCommands(model: model, shell: shell)
        }

        Settings {
            SettingsRootView(model: model)
        }
        .windowResizability(.contentMinSize)
    }
}

struct HubCommands: Commands {
    var model: AppModel
    var shell: HubShellState

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("登录…") {
                Task {
                    await model.session.signIn(
                        displayName: model.session.displayName,
                        password: HubEndpoint.password
                    )
                }
            }
            .keyboardShortcut("l", modifiers: .command)
            .disabled(model.session.authenticated || model.session.phase == .loading)
        }

        CommandGroup(replacing: .newItem) {
            Button("新建\(kindTitle(model.browser.kind))草稿") {
                beginNewDraft(model: model, shell: shell)
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(!model.session.authenticated)
        }

        CommandGroup(replacing: .saveItem) {
            Button("保存为新的不可变 Revision") {
                Task { await saveAssetDraft(model: model, shell: shell) }
            }
            .keyboardShortcut("s", modifiers: .command)
            .disabled(!canSaveAssetDraft(model: model, shell: shell))
        }

        CommandGroup(after: .sidebar) {
            Button(shell.showsInspector ? "隐藏检查器" : "显示检查器") {
                shell.showsInspector.toggle()
            }
            .keyboardShortcut("i", modifiers: [.command, .option])
        }

        CommandMenu("资源") {
            ForEach(AssetKind.allCases, id: \.self) { kind in
                Button(kindTitle(kind)) {
                    selectAssetKind(kind, model: model, shell: shell)
                }
                .keyboardShortcut(kindShortcut(kind), modifiers: .command)
                .disabled(!model.session.authenticated)
            }

            Divider()

            Button("搜索当前资产库") {
                focusAssetSearch(model: model, shell: shell)
            }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(!model.session.authenticated)

            Button("版本历史") {
                openRevisionHistory(model: model, shell: shell)
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(model.browser.selectedID == nil && model.prompt.assetID == nil)

            Button("填写并复制 Prompt 正文…") {
                let selectedID = model.browser.selectedID
                shell.destination = .assets(.prompt)
                shell.presentsPromptUse = true
                Task { await model.promptUse.load(assetID: selectedID) }
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(
                model.browser.kind != .prompt || model.browser.selectedID == nil ||
                    !model.session.authenticated
            )

            Button("提交绑定") {
                Task {
                    let asset = model.browser.assets.first { $0.id.raw == model.browser.selectedID }
                    await model.binding.submit(
                        assetID: model.browser.selectedID ?? model.prompt.assetID,
                        headRevisionID: asset?.headRevisionId?.raw
                    )
                }
            }
            .keyboardShortcut("b", modifiers: [.command, .shift])
            .disabled(model.browser.selectedID == nil && model.prompt.assetID == nil)
        }

        CommandMenu("部署") {
            Button("打开部署配置…") {
                shell.presentsDeployment = true
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])
            .disabled(!model.session.authenticated)

            Button("活动与恢复") {
                shell.destination = .activity
            }
            .disabled(!model.session.authenticated)
        }
    }

    private func kindShortcut(_ kind: AssetKind) -> KeyEquivalent {
        switch kind {
        case .command: "1"
        case .skill: "2"
        case .prompt: "3"
        case .rule: "4"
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
    var shell: HubShellState

    var body: some View {
        Group {
            if model.session.authenticated {
                MainView(model: model, shell: shell)
            } else {
                LoginView(model: model)
            }
        }
        .environment(\.hubPalette, HubPalette.resolve(colorScheme))
        .background(HubPalette.resolve(colorScheme).background)
        .foregroundStyle(HubPalette.resolve(colorScheme).text)
        .frame(
            minWidth: model.session.authenticated ? 1100 : 480,
            idealWidth: model.session.authenticated ? 1280 : 480,
            minHeight: model.session.authenticated ? 700 : 585,
            idealHeight: model.session.authenticated ? 820 : 585
        )
    }
}

private struct SettingsRootView: View {
    @Environment(\.colorScheme) private var colorScheme
    var model: AppModel

    var body: some View {
        SettingsView(model: model)
            .environment(\.hubPalette, HubPalette.resolve(colorScheme))
            .foregroundStyle(HubPalette.resolve(colorScheme).text)
    }
}
