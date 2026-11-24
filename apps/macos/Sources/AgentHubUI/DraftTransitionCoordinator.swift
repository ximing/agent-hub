import Foundation
import Observation

/// One arbiter for the application's single shared editing session.
/// The save boundary must attest the complete captured input, never a UI status.
@MainActor
@Observable
public final class DraftTransitionCoordinator {
    public enum Entry: Equatable, Sendable {
        case newDraft, switchAsset, closeSheet, closeWindow, terminate, sessionChange
    }

    public enum Phase: Equatable, Sendable {
        case idle
        case choosing(Entry)
        case saving(Entry)
    }

    public enum Choice: Sendable { case save, discard, cancel }
    public enum Admission: Equatable { case executed, pending, busy }

    public private(set) var phase: Phase = .idle
    public var isPending: Bool { phase != .idle }

    @ObservationIgnored private var dirty: @MainActor () -> Bool = { false }
    @ObservationIgnored private var saving: @MainActor () -> Bool = { false }
    @ObservationIgnored private var prepareSave: @MainActor () -> (@MainActor () async -> Bool) = { { false } }
    @ObservationIgnored private var discard: @MainActor () -> Bool = { true }
    @ObservationIgnored private var action: (@MainActor () -> Void)?
    @ObservationIgnored private var completions: [@MainActor (Bool) -> Void] = []

    public init() {}

    public func configure<Snapshot>(
        isDirty: @escaping @MainActor () -> Bool,
        isSaving: @escaping @MainActor () -> Bool,
        capture: @escaping @MainActor () -> Snapshot,
        save: @escaping @MainActor (Snapshot) async -> Bool,
        isCurrent: @escaping @MainActor (Snapshot) -> Bool,
        discard: @escaping @MainActor () -> Bool
    ) {
        precondition(!isPending)
        dirty = isDirty
        saving = isSaving
        prepareSave = {
            let snapshot = capture()
            return { await save(snapshot) && isCurrent(snapshot) }
        }
        self.discard = discard
    }

    @discardableResult
    public func request(
        _ entry: Entry,
        action: @escaping @MainActor () -> Void,
        completion: @escaping @MainActor (Bool) -> Void = { _ in }
    ) -> Admission {
        guard !isPending, !saving() else {
            completion(false)
            return .busy
        }
        guard dirty() else {
            action()
            completion(true)
            return .executed
        }
        self.action = action
        completions = [completion]
        phase = .choosing(entry)
        return .pending
    }

    /// Termination may join an already pending window close, without issuing a
    /// second prompt or running the window's close action a second time.
    public func joinWindowClose(completion: @escaping @MainActor (Bool) -> Void) -> Bool {
        guard phase == .choosing(.closeWindow) || phase == .saving(.closeWindow) else { return false }
        completions.append(completion)
        return true
    }

    public func resolve(_ choice: Choice) async {
        guard case let .choosing(entry) = phase else { return }
        switch choice {
        case .cancel:
            finish(allowed: false)
        case .discard:
            finish(allowed: discard())
        case .save:
            // Capture synchronously before the first suspension point.
            let saveCapturedInput = prepareSave()
            phase = .saving(entry)
            let complete = await saveCapturedInput()
            finish(allowed: complete && !Task.isCancelled)
        }
    }

    private func finish(allowed: Bool) {
        let pendingAction = action
        let listeners = completions
        action = nil
        completions = []
        phase = .idle
        if allowed { pendingAction?() }
        for completion in listeners { completion(allowed) }
    }
}
