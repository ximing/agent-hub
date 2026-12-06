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
}

enum HubDestination: Hashable {
    case externalSource(String)
    case localAssets
    case agents
    case account
    case bindings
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
    let inventory = LocalInventoryModel()
    var destination: HubDestination = .assets(.skill)
    var showsInspector = UserDefaults.standard.object(forKey: HubLocalPreferences.showsInspector) as? Bool ?? false {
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
        installationStore: LocalInstallationStore.applicationSupport(),
        githubTokenStore: KeychainGitHubTokenStore.live()
    ) { token in
        LiveHubAPI(baseURL: HubEndpoint.baseURL(), bearerToken: token)
    }
    @State private var shell = HubShellState()

    private var defaultWindowSize: NSSize {
        let preferred = NSSize(width: 1450, height: 860)
        guard let visible = NSScreen.main?.visibleFrame else { return preferred }
        // Leave room for window chrome until HubWindowSize can measure the actual NSWindow.
        return NSSize(width: min(preferred.width, visible.width),
                      height: min(preferred.height, max(1, visible.height - 40)))
    }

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
            .flatMap(AssetKind.init(rawValue:)) ?? .skill
        model.browser.kind = kind
        shell.destination = .assets(kind)
        if !UserDefaults.standard.bool(forKey: "hub.coreWorkflow.navigation.v1") {
            shell.showsInspector = false
            UserDefaults.standard.set(true, forKey: "hub.coreWorkflow.navigation.v1")
        }
        prepareDraftTransitions(model: model, shell: shell)
    }

    public var body: some Scene {
        Window(Text("appTitle", tableName: "AgentHubAppUI", bundle: .module), id: "main") {
            RootView(model: model, shell: shell)
                .task { await model.runForegroundSync() }
                .onAppear { applicationDelegate.lifecycle = shell.closeLifecycle }
        }
        .defaultSize(width: defaultWindowSize.width, height: defaultWindowSize.height)
        .windowStyle(.hiddenTitleBar)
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
        CommandGroup(replacing: .newItem) {
            Button("新建\(kindTitle(model.browser.kind))草稿") {
                openWindow(id: "main")
                beginNewDraft(model: model, shell: shell)
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(!model.session.authenticated)
        }

        CommandGroup(replacing: .saveItem) {
            Button("保存新版本") {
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

        CommandMenu("资产") {
            Button("已安装") { shell.destination = .localAssets }
                .keyboardShortcut("5", modifiers: .command)
            Button("按 Agent 查看") { shell.destination = .agents }
                .keyboardShortcut("6", modifiers: .command)
            Divider()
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
                if shell.destination == .localAssets || shell.destination == .agents {
                    shell.inventory.searchFocusRequest += 1
                } else { focusAssetSearch(model: model, shell: shell) }
            }
            .keyboardShortcut("f", modifiers: .command)

            Button("刷新资产列表") {
                Task {
                    if shell.destination == .localAssets || shell.destination == .agents {
                        await model.installations.refreshRecords()
                        await shell.inventory.refresh()
                    } else { await model.browser.refresh() }
                }
            }
            .keyboardShortcut("r", modifiers: .command)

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

        }

        CommandMenu("安装") {
            Button("查看已安装") { shell.destination = .localAssets }
                .keyboardShortcut("d", modifiers: [.command, .shift])
            Button("检查资产更新") {
                Task { await model.installations.checkForUpdates() }
            }
            .disabled(!model.session.authenticated || model.installations.isBusy)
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

struct AuthPanelHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 400
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct RootView: View {
    @State private var didActivateApplication = false
    @State private var authPanelHeight: CGFloat = 400
    @State private var isFullScreen = false
    var model: AppModel
    var shell: HubShellState

    var body: some View {
        Group {
            MainView(model: model, shell: shell)
                .environment(\.hubUsesIntegratedTitlebar, true)
                .environment(\.hubTitlebarLeadingInset, isFullScreen ? 0 : HubLayout.trafficLightLeadingInset)
        }
        .background(HubWindowAppearance(isFullScreen: $isFullScreen))
        .background(HubWindowSize(authenticated: true, compactHeight: authPanelHeight))
        .background(DraftMainWindowAdapter(lifecycle: shell.closeLifecycle))
        .modifier(DraftTransitionPrompt(transitions: shell.draftTransitions))
        .modifier(HubAppearanceModifier())
        .onChange(of: model.session.displayName) { _, value in
            UserDefaults.standard.set(value, forKey: HubLocalPreferences.displayName)
        }
        .task { await model.session.restoreIfNeeded() }
        .frame(
            idealWidth: 1450,
            idealHeight: 860
        )
        .ignoresSafeArea(.all, edges: .top)
        .onPreferenceChange(AuthPanelHeightKey.self) { authPanelHeight = $0 }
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

/// Login and registration stay in a small window. Entering the hub restores the main size.
private struct HubWindowSize: NSViewRepresentable {
    var authenticated: Bool
    var compactHeight: CGFloat

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ nsView: NSView, context: Context) {
        let target = Target(authenticated: authenticated, compactHeight: compactHeight)
        DispatchQueue.main.async {
            guard let window = nsView.window else { return }
            guard context.coordinator.applied != target else { return }
            context.coordinator.applied = target
            let visible = (window.screen ?? NSScreen.main)?.visibleFrame
            var content = target.authenticated
                ? NSSize(width: 1711, height: 912)
                : NSSize(width: 440, height: target.compactHeight)
            if let visible {
                let available = window.contentRect(forFrameRect: NSRect(origin: .zero, size: visible.size)).size
                content.width = min(content.width, max(1, available.width))
                content.height = min(content.height, max(1, available.height))
            }
            let minimum = target.authenticated ? NSSize(width: 1100, height: 700) : NSSize(width: 400, height: 360)
            window.contentMinSize = NSSize(width: min(minimum.width, content.width), height: min(minimum.height, content.height))
            window.contentMaxSize = target.authenticated
                ? NSSize(width: 10_000, height: 10_000)
                : NSSize(width: 480, height: 640)
            var next = window.frameRect(forContentRect: NSRect(origin: .zero, size: content))
            let current = window.frame
            next.origin.x = current.midX - next.width / 2
            next.origin.y = current.midY - next.height / 2
            if let visible {
                next.origin.x = min(max(next.origin.x, visible.minX), visible.maxX - next.width)
                next.origin.y = min(max(next.origin.y, visible.minY), visible.maxY - next.height)
            }
            window.setFrame(next, display: true, animate: true)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    struct Target: Equatable {
        var authenticated: Bool
        var compactHeight: CGFloat
    }

    final class Coordinator {
        var applied: Target?
    }
}

/// Keep the accessible window name while the integrated column headers own the top bar.
private struct HubWindowAppearance: NSViewRepresentable {
    @SwiftUI.Binding var isFullScreen: Bool

    final class WindowView: NSView {
        var onFullScreenChanged: ((Bool) -> Void)?
        private weak var observedWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyWindowStyle()
            attachObservers()
        }

        func applyWindowStyle() {
            guard let window else { return }
            if !window.styleMask.contains(.fullSizeContentView) {
                window.styleMask.insert(.fullSizeContentView)
            }
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            let fullScreen = window.styleMask.contains(.fullScreen)
            DispatchQueue.main.async { [weak self] in
                self?.onFullScreenChanged?(fullScreen)
            }
        }

        private func attachObservers() {
            guard observedWindow !== window else { return }
            let center = NotificationCenter.default
            center.removeObserver(self)
            observedWindow = window
            guard let window else { return }
            let names: [NSNotification.Name] = [
                NSWindow.willEnterFullScreenNotification,
                NSWindow.didEnterFullScreenNotification,
                NSWindow.willExitFullScreenNotification,
                NSWindow.didExitFullScreenNotification,
            ]
            for name in names {
                center.addObserver(self, selector: #selector(handleFullScreenNotification(_:)), name: name, object: window)
            }
        }

        @objc private func handleFullScreenNotification(_ notification: Notification) {
            let name = notification.name
            let exiting = name == NSWindow.willExitFullScreenNotification
                || name == NSWindow.didExitFullScreenNotification
            let entering = name == NSWindow.willEnterFullScreenNotification
                || name == NSWindow.didEnterFullScreenNotification
                || (window?.styleMask.contains(.fullScreen) ?? false)
            onFullScreenChanged?(exiting ? false : entering)
        }
    }

    func makeNSView(context: Context) -> WindowView {
        let view = WindowView()
        let binding = _isFullScreen
        view.onFullScreenChanged = { value in
            if binding.wrappedValue != value { binding.wrappedValue = value }
        }
        return view
    }

    func updateNSView(_ nsView: WindowView, context: Context) {
        let binding = _isFullScreen
        nsView.onFullScreenChanged = { value in
            if binding.wrappedValue != value { binding.wrappedValue = value }
        }
        DispatchQueue.main.async {
            nsView.applyWindowStyle()
        }
    }
}

private struct SettingsRootView: View {
    var model: AppModel
    var shell: HubShellState

    var body: some View {
        SettingsView(model: model, signIn: { password in
            requestSessionChange(model: model, shell: shell) {
                await model.session.signIn(displayName: model.session.displayName, password: password)
            }
        }, logout: {
            requestSessionChange(model: model, shell: shell) { await model.session.logout() }
        })
            .modifier(HubAppearanceModifier())
    }
}
