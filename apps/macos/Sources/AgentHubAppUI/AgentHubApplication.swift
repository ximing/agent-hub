import AgentHubContract
import AgentHubCore
import AgentHubUI
import AppKit
import SwiftUI

enum HubEndpoint {
    // Fixed for the lifetime of the process: an existing token is never sent to
    // a newly saved endpoint. Connection changes take effect on next launch.
    private static let currentURL: URL = {
        let saved = UserDefaults.standard.string(forKey: HubLocalPreferences.serviceURL)
        let environment = ProcessInfo.processInfo.environment["AGENT_HUB_BASE_URL"]
        return saved.flatMap(HubLocalPreferences.validatedServiceURL)
            ?? environment.flatMap(HubLocalPreferences.validatedServiceURL)
            ?? URL(string: "http://127.0.0.1:3040")!
    }()

    static func baseURL() -> URL { currentURL }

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
    let draftTransitions = DraftTransitionCoordinator()
    @ObservationIgnored var didConfigureDraftTransitions = false
    @ObservationIgnored private(set) lazy var closeLifecycle = DraftCloseLifecycle(transitions: draftTransitions)
    var editorRequest: AssetEditorRequest?
    var destination: HubDestination = .assets(.prompt)
    var showsInspector = UserDefaults.standard.object(forKey: HubLocalPreferences.showsInspector) as? Bool ?? true {
        didSet { UserDefaults.standard.set(showsInspector, forKey: HubLocalPreferences.showsInspector) }
    }
    var presentsPromptUse = false
    var presentsDeployment = false
    var isSaving = false
    var isChangingSession = false
    var saveFailure: PresentedFailure?
    var saveStatus: String?
}

/// Shared scenes and composition for the SwiftPM and native Xcode entry points.
public struct AgentHubApplication: App {
    @NSApplicationDelegateAdaptor(HubApplicationDelegate.self) private var applicationDelegate
    @State private var model = AppModel(
        credentials: GUISessionConfiguration.live(serviceURL: HubEndpoint.baseURL()),
        installationStore: LocalInstallationStore.applicationSupport()
    ) { token in
        LiveHubAPI(baseURL: HubEndpoint.baseURL(), bearerToken: token)
    }
    @State private var shell = HubShellState()

    public init() {
        // SwiftPM executables do not inherit the activation policy from an app
        // bundle's Info.plist, so opt in before SwiftUI presents the first window.
        NSApplication.shared.setActivationPolicy(.regular)
        // Native bundles use Info.plist; unbundled SwiftPM runs need an explicit Dock icon.
        if Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") == nil,
           let iconURL = Bundle.module.url(forResource: "AgentHub", withExtension: "icns"),
           let icon = NSImage(contentsOf: iconURL) {
            NSApplication.shared.applicationIconImage = icon
        }
        model.session.displayName = UserDefaults.standard.string(forKey: HubLocalPreferences.displayName) ?? "agent-hub"
        let kind = UserDefaults.standard.string(forKey: HubLocalPreferences.defaultKind)
            .flatMap(AssetKind.init(rawValue:)) ?? .prompt
        model.browser.kind = kind
        shell.destination = .assets(kind)
        prepareDraftTransitions(model: model, shell: shell)
    }

    public var body: some Scene {
        Window(Text("appTitle", tableName: "AgentHubAppUI", bundle: .module), id: "main") {
            RootView(model: model, shell: shell)
                .task { await model.runForegroundSync() }
                .onAppear { applicationDelegate.lifecycle = shell.closeLifecycle }
        }
        .defaultSize(width: 1711, height: 912)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified)
        .commands {
            HubCommands(model: model, shell: shell)
        }

        Settings {
            SettingsRootView(model: model, shell: shell)
        }
        .windowResizability(.contentMinSize)
    }
}

struct HubCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    var model: AppModel
    var shell: HubShellState

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("登录…") {
                requestSessionChange(model: model, shell: shell) {
                    await model.session.signIn(
                        displayName: model.session.displayName,
                        password: HubEndpoint.password
                    )
                }
            }
            .keyboardShortcut("l", modifiers: .command)
            .disabled(model.session.authenticated || model.session.isBusy || shell.draftTransitions.isPending)
        }

        CommandGroup(replacing: .newItem) {
            Button("新建\(kindTitle(model.browser.kind))草稿") {
                openWindow(id: "main")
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
                    openWindow(id: "main")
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

            Button("刷新资产列表") {
                Task { await model.browser.refresh() }
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(!model.session.authenticated || model.browser.phase == .loading)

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
    @State private var didActivateApplication = false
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
        .background(HubWindowAppearance())
        .background(DraftMainWindowAdapter(lifecycle: shell.closeLifecycle))
        .modifier(DraftTransitionPrompt(transitions: shell.draftTransitions))
        .sheet(item: SwiftUI.Binding(
            get: { shell.editorRequest },
            set: { request in
                if request == nil { closeAssetDraftSheet(model: model, shell: shell) }
            }
        )) { request in
            AssetEditorView(model: model, shell: shell, request: request)
                .interactiveDismissDisabled()
        }
        .modifier(HubAppearanceModifier())
        .onChange(of: model.session.displayName) { _, value in
            UserDefaults.standard.set(value, forKey: HubLocalPreferences.displayName)
        }
        .task { await model.session.restoreIfNeeded() }
        .frame(
            minWidth: model.session.authenticated ? 1100 : 480,
            idealWidth: model.session.authenticated ? 1280 : 480,
            minHeight: model.session.authenticated ? 700 : 585,
            idealHeight: model.session.authenticated ? 820 : 585
        )
        .onAppear {
            guard !didActivateApplication else { return }
            didActivateApplication = true
            // Wait until SwiftUI has installed the window, then activate once;
            // subsequent root-view updates must not repeatedly steal focus.
            DispatchQueue.main.async {
                NSApplication.shared.activate(ignoringOtherApps: true)
            }
        }
    }
}

/// Keep the accessible window name while the toolbar owns the visible brand.
private struct HubWindowAppearance: NSViewRepresentable {
    final class WindowView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.titleVisibility = .hidden
            window?.titlebarAppearsTransparent = true
        }
    }

    func makeNSView(context: Context) -> WindowView { WindowView() }
    func updateNSView(_ nsView: WindowView, context: Context) {
        DispatchQueue.main.async {
            nsView.window?.titleVisibility = .hidden
            nsView.window?.titlebarAppearsTransparent = true
        }
    }
}

private struct SettingsRootView: View {
    var model: AppModel
    var shell: HubShellState

    var body: some View {
        SettingsView(model: model, signIn: {
            requestSessionChange(model: model, shell: shell) {
                await model.session.signIn(displayName: model.session.displayName, password: HubEndpoint.password)
            }
        }, logout: {
            requestSessionChange(model: model, shell: shell) { await model.session.logout() }
        })
            .modifier(HubAppearanceModifier())
    }
}
