import AgentHubUI
import Foundation

/// Testable synchronous AppKit boundary. The first close always returns false;
/// the queued arbitration may issue exactly one close with a one-use bypass.
@MainActor
final class DraftCloseLifecycle {
    private let transitions: DraftTransitionCoordinator
    private let enqueue: (@escaping @MainActor () -> Void) -> Void
    private var closeScheduled = false
    private var closeBypass = false
    private var terminationPending = false

    init(
        transitions: DraftTransitionCoordinator,
        enqueue: @escaping (@escaping @MainActor () -> Void) -> Void = { action in
            Task { @MainActor in action() }
        }
    ) {
        self.transitions = transitions
        self.enqueue = enqueue
    }

    func shouldClose(close: @escaping @MainActor () -> Void) -> Bool {
        if closeBypass {
            closeBypass = false
            return true
        }
        guard !closeScheduled, !terminationPending else { return false }
        closeScheduled = true
        enqueue { [self] in
            transitions.request(.closeWindow, action: { [self] in
                closeBypass = true
                close()
                // If the platform declined to send shouldClose again, do not
                // leave an allowance for a later, unrelated user close.
                closeBypass = false
            }, completion: { [self] _ in closeScheduled = false })
        }
        return false
    }

    /// Caller always returns terminateLater. Every accepted termination cycle
    /// receives one reply, including busy/manual-save and cancellation paths.
    func requestTermination(reply: @escaping @MainActor (Bool) -> Void) {
        guard !terminationPending else { return }
        terminationPending = true
        enqueue { [self] in
            let finish: @MainActor (Bool) -> Void = { [self] allowed in
                guard terminationPending else { return }
                terminationPending = false
                reply(allowed)
            }
            if transitions.joinWindowClose(completion: finish) { return }
            transitions.request(.terminate, action: {}, completion: finish)
        }
    }
}
