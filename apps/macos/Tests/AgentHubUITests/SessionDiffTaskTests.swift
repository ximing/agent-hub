@testable import AgentHubAppUI
@testable import AgentHubUI
import Foundation
import XCTest

@MainActor
final class SessionDiffTaskTests: XCTestCase {
    func testGUIIdentityGateExcludesUnbundledConsumersAndOtherNamespace() {
        XCTAssertFalse(GUISessionConfiguration.supportsPersistence(bundleIdentifier: nil))
        XCTAssertFalse(GUISessionConfiguration.supportsPersistence(bundleIdentifier: "org.swift.tests"))
        XCTAssertTrue(GUISessionConfiguration.supportsPersistence(bundleIdentifier: GUISessionConfiguration.namespace))
        #if DEBUG
        XCTAssertFalse(GUISessionConfiguration.supportsPersistence(bundleIdentifier: "com.ximing.agenthub"))
        #else
        XCTAssertFalse(GUISessionConfiguration.supportsPersistence(bundleIdentifier: "com.ximing.agenthub.dev"))
        #endif
    }
    func testNewEpochWithSamePairClearsOldWorkAndAllowsFreshComparison() async {
        let gate = SessionDiffGate()
        let service = DiffService { await gate.compute($0) }
        let controller = DiffController(service: service)
        let identity = DiffComparisonIdentity(oldRevisionID: "base", newRevisionID: "head", oldTextDigest: "old", newTextDigest: "new")
        XCTAssertNotEqual(SessionDiffTaskIdentity(sessionEpoch: 1, comparison: identity), SessionDiffTaskIdentity(sessionEpoch: 2, comparison: identity))
        let request = DiffRequest(cacheScopeID: controller.cacheScopeID, identity: identity, old: "before", new: "after")
        let old = Task { await controller.load(request) }
        await fulfillment(of: [gate.firstStarted], timeout: 2)
        // This is the sessionEpoch observer's synchronous invalidation boundary.
        controller.clear()
        XCTAssertNil(controller.result)
        let fresh = Task { await controller.load(request) }
        await old.value
        await gate.release(1)
        await fulfillment(of: [gate.secondStarted], timeout: 2)
        XCTAssertNil(controller.result)
        await gate.release(2)
        await fresh.value
        guard case .ready = controller.result else { return XCTFail("same pair should reload in new epoch") }
        let count = await gate.count
        XCTAssertEqual(count, 2)
        let stats = await service.cacheStatistics()
        XCTAssertEqual(stats.count, 1)
    }
}

private actor SessionDiffGate {
    nonisolated let firstStarted = XCTestExpectation(description: "old epoch comparison")
    nonisolated let secondStarted = XCTestExpectation(description: "new epoch comparison")
    private(set) var count = 0
    private var continuations: [Int: CheckedContinuation<Void, Never>] = [:]
    func compute(_ request: DiffRequest) async -> DiffResult {
        count += 1
        let round = count
        await withCheckedContinuation {
            continuations[round] = $0
            (round == 1 ? firstStarted : secondStarted).fulfill()
        }
        return .ready(TextDiff(old: request.old, new: request.new))
    }
    func release(_ round: Int) { continuations.removeValue(forKey: round)?.resume() }
}
