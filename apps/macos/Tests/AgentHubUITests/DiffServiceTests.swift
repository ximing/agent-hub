@testable import AgentHubUI
import Foundation
import XCTest

@MainActor
final class DiffServiceTests: XCTestCase {
    func testUTF8BudgetIncludesBothSidesAndAcceptsExactBoundary() async {
        let limit = DiffService.maximumInputUTF8Bytes
        let half = String(repeating: "é", count: limit / 4)
        let service = DiffService()
        assertReady(await service.compare(request("exact-bytes", old: half, new: half)))
        let combinedOver = await service.compare(request("over-bytes", old: half, new: half + "a"))
        XCTAssertEqual(combinedOver, .tooLarge(.inputBytes))
        let oneSideOver = await service.compare(request("one-side-over", old: "", new: String(repeating: "a", count: limit + 1)))
        XCTAssertEqual(oneSideOver, .tooLarge(.inputBytes))
    }

    func testLineBudgetAndTrailingLFBoundaryOnEitherSide() async {
        let service = DiffService()
        let exact = String(repeating: "\n", count: 20_000)
        assertReady(await service.compare(request("exact-lines", old: exact, new: exact)))
        assertReady(await service.compare(request("unterminated-lines", old: "", new: String(repeating: "a\n", count: 19_999) + "a")))
        for (old, new) in [(exact + "\n", ""), ("", exact + "x")] {
            let result = await service.compare(request(UUID().uuidString, old: old, new: new))
            XCTAssertEqual(result, .tooLarge(.lineCount))
        }
    }

    func testResidualProductAcceptsEqualityAndRejectsAboveAfterTrimming() async {
        let service = DiffService()
        let prefix = String(repeating: "common prefix\n", count: 400)
        let suffix = String(repeating: "common suffix\n", count: 400)
        let old = prefix + String(repeating: "old\n", count: 2_000) + suffix
        let exactNew = prefix + String(repeating: "new\n", count: 1_000) + suffix
        let start = ContinuousClock.now
        let exact = await service.compare(request("product-exact", old: old, new: exactNew))
        assertReady(exact)
        print("RR09 residual 2000*1000 ready: \(start.duration(to: .now))")
        let above = await service.compare(request("product-over", old: old, new: prefix + String(repeating: "new\n", count: 1_001) + suffix))
        XCTAssertEqual(above, .tooLarge(.residualProduct))
        XCTAssertFalse(DiffService.exceedsProductLimit(Int.max, 0))
        XCTAssertFalse(DiffService.exceedsProductLimit(0, Int.max))
        XCTAssertTrue(DiffService.exceedsProductLimit(Int.max, Int.max))
        XCTAssertFalse(DiffService.exceedsProductLimit(2_000, 1_000))
        XCTAssertTrue(DiffService.exceedsProductLimit(2_000, 1_001))
    }

    func testThousandAndTenThousandLinesWithSmallMiddleEditAndAllDifferentFallback() async {
        let service = DiffService()
        for count in [1_000, 10_000] {
            let lines = (0..<count).map { "line \($0)\n" }
            let old = lines.joined()
            var edited = lines
            edited[count / 2] = "changed\n"
            let new = edited.joined()
            let start = ContinuousClock.now
            let result = await service.compare(request("small-\(count)", old: old, new: new))
            print("RR09 \(count) lines small edit: \(start.duration(to: .now))")
            guard case .ready(let diff) = result else { return XCTFail("Expected trimmed ready") }
            XCTAssertEqual(diff.additions, 1)
            XCTAssertEqual(diff.deletions, 1)
            XCTAssertEqual(reconstruct(diff), new)
        }
        let start = ContinuousClock.now
        let result = await service.compare(request("all-different", old: String(repeating: "old\n", count: 10_000), new: String(repeating: "new\n", count: 10_000)))
        print("RR09 10000 lines all different fallback: \(start.duration(to: .now))")
        XCTAssertEqual(result, .tooLarge(.residualProduct))
    }

    func testCalculationRunsOffMainThreadEvenForMainActorCaller() async {
        let service = DiffService { request in
            XCTAssertFalse(Thread.isMainThread)
            return .ready(TextDiff(old: request.old, new: request.new))
        }
        assertReady(await service.compare(request("background")))
    }

    func testSupersededWorkKeepsSlotAndOnlyLatestPendingComparisonStarts() async {
        let gate = DiffWorkGate()
        let service = DiffService { await gate.compute($0) }
        let first = Task { await service.compare(request("first")) }
        await gate.waitForStart("first")
        let middle = Task { await service.compare(request("middle")) }
        let firstResult = await first.value // The middle request has entered the service.
        XCTAssertEqual(firstResult, .canceled)
        let latest = Task { await service.compare(request("latest")) }
        let middleResult = await middle.value // The latest request has displaced pending middle.
        XCTAssertEqual(middleResult, .canceled)
        let before = await gate.startedIDs
        XCTAssertEqual(before, ["first"])
        await gate.release("first") // Deliberately returns ready despite task cancellation.
        await gate.waitForStart("latest")
        await gate.release("latest")
        assertReady(await latest.value)
        let after = await gate.startedIDs
        XCTAssertEqual(after, ["first", "latest"])
        let stats = await service.cacheStatistics()
        XCTAssertEqual(stats.count, 1)
    }

    func testCancellationCannotPublishOrCacheAndDoesNotFreeRunningSlot() async {
        let gate = DiffWorkGate()
        let service = DiffService { await gate.compute($0) }
        let scope = UUID()
        let work = Task { await service.compare(request("cancel", scope: scope)) }
        await gate.waitForStart("cancel")
        work.cancel()
        let canceled = await work.value
        XCTAssertEqual(canceled, .canceled)
        let next = Task { await service.compare(request("after-cancel", scope: scope)) }
        // A synchronous actor barrier ensures cancellation has been handled, without sleeping.
        let empty = await service.cacheStatistics()
        XCTAssertEqual(empty.count, 0)
        await gate.release("cancel")
        await gate.waitForStart("after-cancel")
        await gate.release("after-cancel")
        assertReady(await next.value)
        let stats = await service.cacheStatistics()
        XCTAssertEqual(stats.count, 1)
    }

    func testSameComparisonIsComputedOnceAndCacheIdentityIncludesDigestsAndScope() async {
        let counter = DiffCallCounter()
        let service = DiffService { request in await counter.record(request) }
        let scope = UUID()
        let one = request("same", scope: scope)
        async let first = service.compare(one)
        async let second = service.compare(one)
        let results = await [first, second]
        results.forEach { assertReady($0) }
        assertReady(await service.compare(one))
        let firstCount = await counter.count
        XCTAssertEqual(firstCount, 1)
        assertReady(await service.compare(request("same", scope: scope, digest: "different", new: "different")))
        assertReady(await service.compare(request("same", scope: UUID())))
        let finalCount = await counter.count
        XCTAssertEqual(finalCount, 3)
    }

    func testIdenticalRunningComparisonSharesWorkAndOneCanceledWaiterDoesNotCancelOther() async {
        let gate = DiffWorkGate()
        let (registrations, registered) = AsyncStream<Void>.makeStream()
        let service = DiffService(didRegister: { registered.yield(()) }) { await gate.compute($0) }
        let same = request("shared-running")
        let first = Task { await service.compare(same) }
        await gate.waitForStart("shared-running")
        let second = Task { await service.compare(same) }
        var iterator = registrations.makeAsyncIterator()
        _ = await iterator.next()
        _ = await iterator.next() // Both waiters are registered before canceling either.
        first.cancel()
        let firstResult = await first.value
        XCTAssertEqual(firstResult, .canceled)
        await gate.release("shared-running")
        assertReady(await second.value)
        let started = await gate.startedIDs
        XCTAssertEqual(started, ["shared-running"])
        let stats = await service.cacheStatistics()
        XCTAssertEqual(stats.count, 1)
        registered.finish()
    }

    func testLRUEvictsOldestAndKeepsMostRecentlyReadWithinFourGroups() async {
        let counter = DiffCallCounter()
        let service = DiffService { request in await counter.record(request) }
        let scope = UUID()
        for name in ["a", "b", "c", "d", "a", "e", "a"] {
            assertReady(await service.compare(request(name, scope: scope)))
        }
        let before = await counter.count
        XCTAssertEqual(before, 5)
        let stats = await service.cacheStatistics()
        XCTAssertEqual(stats.count, 4)
        assertReady(await service.compare(request("b", scope: scope)))
        let after = await counter.count
        XCTAssertEqual(after, 6)
    }

    func testEstimatedCacheBytesStayUnderEightMiB() async {
        let service = DiffService()
        let scope = UUID()
        let body = String(repeating: String(repeating: "x", count: 40) + "\n", count: 20_000)
        for index in 0..<4 {
            assertReady(await service.compare(request("large-\(index)", scope: scope, old: body, new: body)))
            let stats = await service.cacheStatistics()
            XCTAssertLessThanOrEqual(stats.estimatedBytes, DiffService.maximumCacheEstimatedBytes)
        }
        let stats = await service.cacheStatistics()
        print("RR09 cache after four 20000-line results: count=\(stats.count), estimatedBytes=\(stats.estimatedBytes)")
        XCTAssertLessThan(stats.count, 4)
        XCTAssertGreaterThan(stats.count, 0)
    }

    func testScopeAndGlobalCleanupRemoveEntriesAndInvalidateRunningResult() async {
        let service = DiffService()
        let a = UUID()
        let b = UUID()
        assertReady(await service.compare(request("a", scope: a)))
        assertReady(await service.compare(request("b", scope: b)))
        await service.clear(cacheScopeID: a)
        let remaining = await service.cacheStatistics()
        XCTAssertEqual(remaining.count, 1)
        await service.clearAll()
        let empty = await service.cacheStatistics()
        XCTAssertEqual(empty, DiffCacheStatistics(count: 0, estimatedBytes: 0))

        let gate = DiffWorkGate()
        let heldService = DiffService { await gate.compute($0) }
        let held = Task { await heldService.compare(request("held", scope: a)) }
        await gate.waitForStart("held")
        await heldService.clear(cacheScopeID: a)
        let heldResult = await held.value
        XCTAssertEqual(heldResult, .canceled)
        let fresh = Task { await heldService.compare(request("fresh", scope: a)) }
        await gate.release("held")
        await gate.waitForStart("fresh")
        await gate.release("fresh")
        assertReady(await fresh.value)
        let freshStats = await heldService.cacheStatistics()
        XCTAssertEqual(freshStats.count, 1)
    }

    func testControllerDropsSupersededAndDisappearedResults() async {
        let gate = DiffWorkGate()
        let service = DiffService { await gate.compute($0) }
        let controller = DiffController(service: service)
        let scope = controller.cacheScopeID
        let old = Task { await controller.load(request("old", scope: scope)) }
        await gate.waitForStart("old")
        let new = Task { await controller.load(request("new", scope: scope)) }
        await old.value
        XCTAssertEqual(controller.identity?.newRevisionID, "new")
        XCTAssertNil(controller.result)
        await gate.release("old")
        await gate.waitForStart("new")
        controller.clear()
        await new.value
        await gate.release("new")
        XCTAssertNil(controller.identity)
        XCTAssertNil(controller.result)
        XCTAssertFalse(controller.isLoading)
        // Reappearance waits for cleanup, then uses a fresh comparison lifetime.
        let reappear = Task { await controller.load(request("reappear", scope: scope)) }
        await gate.waitForStart("reappear")
        await gate.release("reappear")
        await reappear.value
        guard let result = controller.result else { return XCTFail("Expected fresh result") }
        assertReady(result)
    }

    func testCancelingNewSelectionStillPreventsOldResultPublication() async {
        let gate = DiffWorkGate()
        let service = DiffService { await gate.compute($0) }
        let controller = DiffController(service: service)
        let scope = controller.cacheScopeID
        let old = Task { await controller.load(request("old-selection", scope: scope)) }
        await gate.waitForStart("old-selection")
        let new = Task { await controller.load(request("canceled-selection", scope: scope)) }
        await old.value // New selection has superseded the old running calculation.
        new.cancel()
        await new.value
        XCTAssertEqual(controller.identity?.newRevisionID, "canceled-selection")
        XCTAssertEqual(controller.result, .canceled)
        XCTAssertFalse(controller.isLoading)
        await gate.release("old-selection")
        let fresh = Task { await controller.load(request("fresh-selection", scope: scope)) }
        await gate.waitForStart("fresh-selection") // Old completion has now been processed.
        XCTAssertNil(controller.result)
        let started = await gate.startedIDs
        XCTAssertEqual(started, ["old-selection", "fresh-selection"])
        await gate.release("fresh-selection")
        await fresh.value
        let stats = await service.cacheStatistics()
        XCTAssertEqual(stats.count, 1)
    }

    func testAlreadyCanceledNewTaskInvalidatesOldControllerPublication() async {
        let gate = DiffWorkGate()
        let service = DiffService { await gate.compute($0) }
        let controller = DiffController(service: service)
        let scope = controller.cacheScopeID
        let old = Task { await controller.load(request("still-running", scope: scope)) }
        await gate.waitForStart("still-running")
        // Both statements execute on MainActor without suspension: canceled before load starts.
        let canceled = Task { await controller.load(request("never-enqueued", scope: scope)) }
        canceled.cancel()
        await canceled.value
        XCTAssertEqual(controller.identity?.newRevisionID, "never-enqueued")
        XCTAssertEqual(controller.result, .canceled)
        await gate.release("still-running")
        await old.value // Old returns ready from the service, but its controller token is obsolete.
        XCTAssertEqual(controller.identity?.newRevisionID, "never-enqueued")
        XCTAssertEqual(controller.result, .canceled)
        let started = await gate.startedIDs
        XCTAssertEqual(started, ["still-running"])
    }

    func testScopeCleanupDiscardsPendingComparisonWithoutStartingIt() async {
        let gate = DiffWorkGate()
        let service = DiffService { await gate.compute($0) }
        let scope = UUID()
        let first = Task { await service.compare(request("running", scope: scope)) }
        await gate.waitForStart("running")
        let pending = Task { await service.compare(request("pending", scope: scope)) }
        _ = await first.value // Pending is registered and running is obsolete.
        await service.clear(cacheScopeID: scope)
        let pendingResult = await pending.value
        XCTAssertEqual(pendingResult, .canceled)
        let fresh = Task { await service.compare(request("after-clear", scope: scope)) }
        await gate.release("running")
        await gate.waitForStart("after-clear")
        let started = await gate.startedIDs
        XCTAssertEqual(started, ["running", "after-clear"])
        await gate.release("after-clear")
        assertReady(await fresh.value)
    }

    private func request(_ id: String, scope: UUID = UUID(), digest: String? = nil, old: String = "old\n", new: String = "new\n") -> DiffRequest {
        DiffRequest(cacheScopeID: scope, identity: DiffComparisonIdentity(oldRevisionID: "base", newRevisionID: id, oldTextDigest: "old-digest", newTextDigest: digest ?? id), old: old, new: new)
    }

    private func assertReady(_ result: DiffResult, file: StaticString = #filePath, line: UInt = #line) {
        if case .ready = result { return }
        XCTFail("Expected ready, got \(result)", file: file, line: line)
    }

    private func reconstruct(_ diff: TextDiff) -> String {
        diff.lines.filter { $0.kind != .deletion }.map { $0.text + ($0.hasNewline ? "\n" : "") }.joined()
    }
}

private actor DiffCallCounter {
    private(set) var count = 0
    func record(_ request: DiffRequest) -> DiffResult {
        count += 1
        return .ready(TextDiff(old: request.old, new: request.new))
    }
}

/// Continuations control every work boundary; this gate intentionally ignores cancellation.
private actor DiffWorkGate {
    private(set) var startedIDs: [String] = []
    private var releases: [String: CheckedContinuation<Void, Never>] = [:]
    private var starts: [String: [CheckedContinuation<Void, Never>]] = [:]

    func compute(_ request: DiffRequest) async -> DiffResult {
        let id = request.identity.newRevisionID
        await withCheckedContinuation { continuation in
            releases[id] = continuation
            startedIDs.append(id)
            for waiter in starts.removeValue(forKey: id) ?? [] { waiter.resume() }
        }
        return .ready(TextDiff(old: request.old, new: request.new))
    }

    func waitForStart(_ id: String) async {
        if startedIDs.contains(id) { return }
        await withCheckedContinuation { starts[id, default: []].append($0) }
    }

    func release(_ id: String) {
        releases.removeValue(forKey: id)?.resume()
    }
}
