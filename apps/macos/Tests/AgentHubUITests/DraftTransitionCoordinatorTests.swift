@testable import AgentHubAppUI
import AgentHubUI
import Foundation
import XCTest

@MainActor
final class DraftTransitionCoordinatorTests: XCTestCase {
    private let entries: [DraftTransitionCoordinator.Entry] = [.newDraft, .switchAsset, .closeSheet, .closeWindow]

    func testFourCleanEntriesExecuteImmediately() {
        for entry in entries {
            let draft = TransitionDraftFixture()
            XCTAssertEqual(draft.coordinator.request(entry, action: { draft.actions += 1 }), .executed)
            XCTAssertEqual(draft.actions, 1)
            XCTAssertEqual(draft.saveCalls, 0)
            XCTAssertEqual(draft.coordinator.phase, .idle)
        }
    }

    func testFourDirtyEntriesCancelWithoutChangingSelectionOrDraft() async {
        for entry in entries {
            let draft = TransitionDraftFixture(dirty: true)
            let input = draft.input
            draft.coordinator.request(entry, action: { draft.selection = "target"; draft.actions += 1 })
            XCTAssertEqual(draft.coordinator.phase, .choosing(entry))
            await draft.coordinator.resolve(.cancel)
            XCTAssertEqual(draft.input, input)
            XCTAssertEqual(draft.selection, "original")
            XCTAssertEqual(draft.actions, 0)
        }
    }

    func testFourDirtyEntriesDiscardExplicitlyRestoresBaselineBeforeAction() async {
        for entry in entries {
            let draft = TransitionDraftFixture(dirty: true)
            draft.coordinator.request(entry, action: {
                XCTAssertEqual(draft.input, draft.baseline)
                draft.selection = "target"
            })
            await draft.coordinator.resolve(.discard)
            XCTAssertEqual(draft.discardCalls, 1)
            XCTAssertEqual(draft.selection, "target")
            XCTAssertEqual(draft.saveCalls, 0)
        }
    }

    func testFourDirtyEntriesWaitForActualAsynchronousCompleteSave() async {
        for entry in entries {
            let draft = TransitionDraftFixture(dirty: true)
            draft.coordinator.request(entry, action: { draft.actions += 1 })
            let saving = Task { await draft.coordinator.resolve(.save) }
            await draft.gate.started()
            XCTAssertEqual(draft.coordinator.phase, .saving(entry))
            XCTAssertEqual(draft.actions, 0)
            draft.gate.resume(true)
            await saving.value
            XCTAssertEqual(draft.actions, 1)
            XCTAssertEqual(draft.saveCalls, 1)
            XCTAssertEqual(draft.coordinator.phase, .idle)
        }
    }

    func testFailedOrPartialSaveNeverExecutesAction() async {
        for _ in 0..<2 {
            let draft = TransitionDraftFixture(dirty: true)
            let input = draft.input
            draft.coordinator.request(.switchAsset, action: { draft.selection = "target" })
            let saving = Task { await draft.coordinator.resolve(.save) }
            await draft.gate.started()
            // Asset-only success, metadata failure, or revision failure are all
            // false at the full-save boundary, regardless of activity text.
            draft.gate.resume(false)
            await saving.value
            XCTAssertEqual(draft.selection, "original")
            XCTAssertEqual(draft.input, input)
            XCTAssertEqual(draft.coordinator.phase, .idle)
        }
    }

    func testSaveRejectsByteChangedOrReplacedSessionEvenIfServerSucceeds() async {
        for replaceSession in [false, true] {
            let draft = TransitionDraftFixture(dirty: true)
            draft.input.bytes = Data("é".utf8)
            draft.coordinator.request(.newDraft, action: { draft.actions += 1 })
            let saving = Task { await draft.coordinator.resolve(.save) }
            await draft.gate.started()
            if replaceSession {
                draft.input.session += 1
            } else {
                draft.input.bytes = Data("e\u{301}".utf8)
            }
            draft.gate.resume(true)
            await saving.value
            XCTAssertEqual(draft.actions, 0)
            XCTAssertEqual(draft.selection, "original")
        }
    }

    func testDuplicatePendingAndSaveChoicesDoNotReplaceOrRepeatOriginalAction() async {
        let draft = TransitionDraftFixture(dirty: true)
        draft.coordinator.request(.switchAsset, action: { draft.actions += 1 })
        XCTAssertEqual(draft.coordinator.request(.newDraft, action: { XCTFail("replaced pending action") }), .busy)
        let saving = Task { await draft.coordinator.resolve(.save) }
        await draft.gate.started()
        XCTAssertEqual(draft.coordinator.request(.closeSheet, action: { XCTFail("closed while saving") }), .busy)
        await draft.coordinator.resolve(.discard)
        await draft.coordinator.resolve(.save)
        XCTAssertEqual(draft.saveCalls, 1)
        draft.gate.resume(true)
        await saving.value
        await draft.coordinator.resolve(.save)
        XCTAssertEqual(draft.actions, 1)
    }

    func testCancelledSavingTaskRetainsDraftAndSelection() async {
        let draft = TransitionDraftFixture(dirty: true)
        draft.coordinator.request(.switchAsset, action: { draft.selection = "target" })
        let saving = Task { await draft.coordinator.resolve(.save) }
        await draft.gate.started()
        saving.cancel()
        draft.gate.resume(true)
        await saving.value
        XCTAssertEqual(draft.selection, "original")
        XCTAssertEqual(draft.coordinator.phase, .idle)
    }

    func testManualSaveBlocksEvenCleanTransitions() {
        let draft = TransitionDraftFixture()
        draft.manualSave = true
        XCTAssertEqual(draft.coordinator.request(.closeWindow, action: { XCTFail("closed during manual save") }), .busy)
    }

    func testFailedDiscardDoesNotExecuteAndAllowsAnotherProposal() async {
        let coordinator = DraftTransitionCoordinator()
        coordinator.configure(isDirty: { true }, isSaving: { false }, capture: { 1 },
                              save: { _ in false }, isCurrent: { _ in true }, discard: { false })
        coordinator.request(.closeSheet, action: { XCTFail("discard failed") })
        await coordinator.resolve(.discard)
        XCTAssertEqual(coordinator.phase, .idle)
        XCTAssertEqual(coordinator.request(.closeWindow, action: {}), .pending)
        await coordinator.resolve(.cancel)
    }

    func testCloseAlwaysDefersAndBypassesExactlyOneReissuedClose() async {
        for dirty in [false, true] {
            let draft = TransitionDraftFixture(dirty: dirty)
            let queue = TransitionQueue()
            let lifecycle = DraftCloseLifecycle(transitions: draft.coordinator, enqueue: { queue.jobs.append($0) })
            var closes = 0
            let close: @MainActor () -> Void = {
                closes += 1
                XCTAssertTrue(lifecycle.shouldClose(close: { XCTFail("recursive close") }))
            }
            XCTAssertFalse(lifecycle.shouldClose(close: close))
            XCTAssertFalse(lifecycle.shouldClose(close: close))
            XCTAssertEqual(closes, 0)
            queue.flush()
            if dirty { await draft.coordinator.resolve(.discard) }
            XCTAssertEqual(closes, 1)
            // The bypass was consumed; the next user close defers again.
            XCTAssertFalse(lifecycle.shouldClose(close: close))
            queue.flush()
            XCTAssertEqual(closes, 2)
        }
    }

    func testCancelWindowCloseKeepsWindowAndCanTryAgain() async {
        let draft = TransitionDraftFixture(dirty: true)
        let queue = TransitionQueue()
        let lifecycle = DraftCloseLifecycle(transitions: draft.coordinator, enqueue: { queue.jobs.append($0) })
        XCTAssertFalse(lifecycle.shouldClose(close: { draft.actions += 1 }))
        queue.flush()
        await draft.coordinator.resolve(.cancel)
        XCTAssertEqual(draft.actions, 0)
        XCTAssertFalse(lifecycle.shouldClose(close: { draft.actions += 1 }))
        queue.flush()
        await draft.coordinator.resolve(.discard)
        XCTAssertEqual(draft.actions, 1)
    }

    func testTerminationJoinsSavingWindowCloseAndRepliesOnce() async {
        let draft = TransitionDraftFixture(dirty: true)
        let queue = TransitionQueue()
        let lifecycle = DraftCloseLifecycle(transitions: draft.coordinator, enqueue: { queue.jobs.append($0) })
        var replies: [Bool] = []
        XCTAssertFalse(lifecycle.shouldClose(close: { draft.actions += 1 }))
        queue.flush()
        let saving = Task { await draft.coordinator.resolve(.save) }
        await draft.gate.started()
        lifecycle.requestTermination { replies.append($0) }
        lifecycle.requestTermination { _ in XCTFail("duplicate termination reply") }
        XCTAssertFalse(lifecycle.shouldClose(close: { XCTFail("second close") }))
        queue.flush()
        XCTAssertTrue(replies.isEmpty)
        draft.gate.resume(true)
        await saving.value
        XCTAssertEqual(replies, [true])
        XCTAssertEqual(draft.actions, 1)
    }

    func testTerminationCancelRepliesFalseAndLaterCleanQuitRepliesTrue() async {
        let draft = TransitionDraftFixture(dirty: true)
        let queue = TransitionQueue()
        let lifecycle = DraftCloseLifecycle(transitions: draft.coordinator, enqueue: { queue.jobs.append($0) })
        var replies: [Bool] = []
        lifecycle.requestTermination { replies.append($0) }
        queue.flush()
        await draft.coordinator.resolve(.cancel)
        XCTAssertEqual(replies, [false])
        draft.input = draft.baseline
        lifecycle.requestTermination { replies.append($0) }
        queue.flush()
        XCTAssertEqual(replies, [false, true])
    }

    func testQuitJoiningWindowCloseCancellationRepliesFalseOnce() async {
        let draft = TransitionDraftFixture(dirty: true)
        let queue = TransitionQueue()
        let lifecycle = DraftCloseLifecycle(transitions: draft.coordinator, enqueue: { queue.jobs.append($0) })
        var replies: [Bool] = []
        XCTAssertFalse(lifecycle.shouldClose(close: { XCTFail("cancelled close executed") }))
        queue.flush()
        lifecycle.requestTermination { replies.append($0) }
        lifecycle.requestTermination { _ in XCTFail("second reply") }
        queue.flush()
        await draft.coordinator.resolve(.cancel)
        XCTAssertEqual(replies, [false])
        XCTAssertEqual(draft.coordinator.phase, .idle)
    }

    func testTerminationDuringAnotherTransitionOrManualSaveRepliesFalse() async {
        let draft = TransitionDraftFixture(dirty: true)
        let queue = TransitionQueue()
        let lifecycle = DraftCloseLifecycle(transitions: draft.coordinator, enqueue: { queue.jobs.append($0) })
        var replies: [Bool] = []
        draft.coordinator.request(.newDraft, action: {})
        lifecycle.requestTermination { replies.append($0) }
        queue.flush()
        XCTAssertEqual(replies, [false])
        await draft.coordinator.resolve(.cancel)
        draft.manualSave = true
        lifecycle.requestTermination { replies.append($0) }
        queue.flush()
        XCTAssertEqual(replies, [false, false])
    }
}

@MainActor
private final class TransitionDraftFixture {
    struct Input: Equatable { var session = 1; var bytes = Data("baseline".utf8) }
    let coordinator = DraftTransitionCoordinator()
    let gate = TransitionSaveGate()
    let baseline = Input()
    var input = Input()
    var selection = "original"
    var actions = 0
    var saveCalls = 0
    var discardCalls = 0
    var manualSave = false

    init(dirty: Bool = false) {
        if dirty { input.bytes = Data("edited".utf8) }
        coordinator.configure(
            isDirty: { [unowned self] in input != baseline },
            isSaving: { [unowned self] in manualSave },
            capture: { [unowned self] in input },
            save: { [unowned self] _ in saveCalls += 1; return await gate.wait() },
            isCurrent: { [unowned self] in input == $0 },
            discard: { [unowned self] in discardCalls += 1; input = baseline; return true }
        )
    }
}

@MainActor
private final class TransitionSaveGate {
    private var response: CheckedContinuation<Bool, Never>?
    private var start: CheckedContinuation<Void, Never>?
    func wait() async -> Bool {
        await withCheckedContinuation { continuation in
            response = continuation
            start?.resume()
            start = nil
        }
    }
    func started() async {
        if response != nil { return }
        await withCheckedContinuation { start = $0 }
    }
    func resume(_ result: Bool) { response?.resume(returning: result); response = nil }
}

@MainActor
private final class TransitionQueue {
    var jobs: [@MainActor () -> Void] = []
    func flush() { let work = jobs; jobs = []; for job in work { job() } }
}
