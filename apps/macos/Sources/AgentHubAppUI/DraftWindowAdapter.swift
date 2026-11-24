import AppKit
import AgentHubUI
import SwiftUI

@MainActor
final class HubApplicationDelegate: NSObject, NSApplicationDelegate {
    var lifecycle: DraftCloseLifecycle?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let lifecycle else { return .terminateNow }
        lifecycle.requestTermination { sender.reply(toApplicationShouldTerminate: $0) }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

/// A single presenter anchored to the main window. If a business sheet is open,
/// attach the disposition alert to its topmost sheet rather than losing a
/// SwiftUI alert underneath it, or accidentally presenting on Settings.
struct DraftTransitionAlertHost: NSViewRepresentable {
    let transitions: DraftTransitionCoordinator
    let phase: DraftTransitionCoordinator.Phase

    final class AlertView: NSView {
        var transitions: DraftTransitionCoordinator?
        private var presenting = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            presentIfNeeded()
        }

        func presentIfNeeded() {
            guard !presenting, window != nil, let transitions,
                  case .choosing = transitions.phase else { return }
            presenting = true
            DispatchQueue.main.async { [self] in
                guard var target = window, case .choosing = transitions.phase else {
                    presenting = false
                    return
                }
                while let sheet = target.attachedSheet { target = sheet }
                let alert = NSAlert()
                alert.messageText = "保存对共享草稿的修改？"
                alert.informativeText = "只有完整保存当前草稿后才继续。保存失败或草稿变化时保留原选择。"
                alert.addButton(withTitle: "保存")
                alert.addButton(withTitle: "放弃修改")
                alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
                alert.beginSheetModal(for: target) { [self] response in
                    presenting = false
                    let choice: DraftTransitionCoordinator.Choice
                    switch response {
                    case .alertFirstButtonReturn: choice = .save
                    case .alertSecondButtonReturn: choice = .discard
                    default: choice = .cancel
                    }
                    Task { await transitions.resolve(choice) }
                }
            }
        }
    }

    func makeNSView(context: Context) -> AlertView {
        let view = AlertView()
        view.transitions = transitions
        return view
    }

    func updateNSView(_ view: AlertView, context: Context) { view.presentIfNeeded() }
}

/// Installed only by RootView in the main Window, never by Settings or sheets.
/// Forward other delegate methods to SwiftUI's existing window delegate.
struct DraftMainWindowAdapter: NSViewRepresentable {
    let lifecycle: DraftCloseLifecycle

    final class WindowView: NSView {
        var closeDelegate: CloseDelegate?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            closeDelegate?.attach(window)
        }
    }

    @MainActor
    final class CloseDelegate: NSObject, NSWindowDelegate {
        let lifecycle: DraftCloseLifecycle
        weak var attachedWindow: NSWindow?
        // Objective-C forwarding is nonisolated; AppKit invokes these delegate
        // paths on the main thread, and attach is main-actor confined.
        nonisolated(unsafe) weak var previous: (any NSWindowDelegate)?

        init(lifecycle: DraftCloseLifecycle) { self.lifecycle = lifecycle }

        func attach(_ window: NSWindow?) {
            guard attachedWindow !== window else { return }
            if let attachedWindow, attachedWindow.delegate === self {
                attachedWindow.delegate = previous
            }
            attachedWindow = window
            previous = window?.delegate
            window?.delegate = self
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            lifecycle.shouldClose { [weak sender] in sender?.performClose(nil) }
        }

        override nonisolated func responds(to selector: Selector!) -> Bool {
            if super.responds(to: selector) { return true }
            return previous?.responds(to: selector) ?? false
        }

        override nonisolated func forwardingTarget(for selector: Selector!) -> Any? {
            previous
        }
    }

    func makeNSView(context: Context) -> WindowView {
        let view = WindowView()
        view.closeDelegate = CloseDelegate(lifecycle: lifecycle)
        return view
    }

    func updateNSView(_ view: WindowView, context: Context) {
        view.closeDelegate?.attach(view.window)
    }

    static func dismantleNSView(_ view: WindowView, coordinator: ()) {
        view.closeDelegate?.attach(nil)
    }
}
