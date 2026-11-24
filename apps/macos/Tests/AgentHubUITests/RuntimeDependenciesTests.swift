import AgentHubContract
import AgentHubCore
@testable import AgentHubUI
import Foundation
import XCTest

private actor WaitRecorder {
    private(set) var durations: [Duration] = []
    func sleep(_ duration: Duration) { durations.append(duration) }
}

private actor DrivenWait {
    let entered = XCTestExpectation(description: "poll wait entered")
    private var continuation: CheckedContinuation<Void, Error>?
    private var cancelled = false

    func sleep(_ duration: Duration) async throws {
        try Task.checkCancellation()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if cancelled { continuation.resume(throwing: CancellationError()) }
                else { self.continuation = continuation }
                entered.fulfill()
            }
        } onCancel: {
            Task { await self.cancel() }
        }
    }

    func cancel() {
        cancelled = true
        continuation?.resume(throwing: CancellationError())
        continuation = nil
    }
}

@MainActor
final class RuntimeDependenciesTests: XCTestCase {
    func testWallTimeAndIDAreInjectedIntoActivitiesAndMutationKeys() async throws {
        let fixedDate = Date(timeIntervalSince1970: 42)
        let fixedID = UUID(uuidString: "12345678-1234-4234-8234-123456789012")!
        let runtime = RuntimeDependencies(now: { fixedDate }, makeUUID: { fixedID })
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake, runtime: runtime)
        fake.createProjectResult = .success(try ModelTestFixtures.project(name: "controlled"))
        _ = await app.projects.createProject(name: "controlled")
        XCTAssertEqual(fake.idempotencyKeys.compactMap { $0 }, [fixedID.uuidString, fixedID.uuidString])
        XCTAssertEqual(app.activity.events.last?.id, fixedID.uuidString)
        XCTAssertEqual(app.activity.events.last?.date, fixedDate)
    }

    func testPollingKeepsTwelveQueriesAndOneSecondWaitsThenThrowsForPendingAndUnknown() async throws {
        for status in ["pending", "future-worker-state"] {
            let waits = WaitRecorder()
            let runtime = RuntimeDependencies(sleep: { await waits.sleep($0) })
            let fake = FakeHub()
            let pending = try ModelTestFixtures.job(status: status)
            var requests = 0
            fake.jobHandler = { _ in requests += 1; return pending }
            do {
                _ = try await JobPolling.waitForJob(fake, id: ModelTestIDs.job, runtime: runtime)
                XCTFail("A non-terminal last observation must not count as success")
            } catch let error as JobPollingError {
                XCTAssertEqual(error, .attemptsExhausted(id: ModelTestIDs.job, lastStatus: status))
            }
            let durations = await waits.durations
            XCTAssertEqual(requests, 12)
            XCTAssertEqual(durations, Array(repeating: .seconds(1), count: 12))
        }
    }

    func testPollingReturnsOnlyKnownTerminalSuccessOrFailureWithoutExtraWait() async throws {
        for status in ["succeeded", "failed"] {
            let waits = WaitRecorder()
            let runtime = RuntimeDependencies(sleep: { await waits.sleep($0) })
            let fake = FakeHub()
            let terminal = try ModelTestFixtures.job(status: status)
            var requests = 0
            fake.jobHandler = { _ in requests += 1; return terminal }
            let job = try await JobPolling.waitForJob(fake, id: ModelTestIDs.job, runtime: runtime)
            XCTAssertEqual(job, terminal)
            XCTAssertEqual(requests, 1)
            let durations = await waits.durations
            XCTAssertTrue(durations.isEmpty)
        }
    }

    func testPollingWaitIsDrivenByTestAndCallerCancellationStopsFurtherQueries() async throws {
        let wait = DrivenWait()
        let runtime = RuntimeDependencies(sleep: { try await wait.sleep($0) })
        let fake = FakeHub()
        let pending = try ModelTestFixtures.job(status: "pending")
        var requests = 0
        fake.jobHandler = { _ in requests += 1; return pending }
        let poll = Task { try await JobPolling.waitForJob(fake, id: ModelTestIDs.job, runtime: runtime) }
        await fulfillment(of: [wait.entered], timeout: 1)
        XCTAssertEqual(requests, 1)
        poll.cancel()
        do {
            _ = try await poll.value
            XCTFail("Expected polling cancellation")
        } catch {
            XCTAssertTrue(HubFailureMap.isCancellation(error))
        }
        XCTAssertEqual(requests, 1)
    }

    func testPollingRejectsAnotherJobsTerminalResponse() async throws {
        let fake = FakeHub()
        fake.jobResult = .success(try ModelTestFixtures.job(id: ModelTestIDs.project))
        do {
            _ = try await JobPolling.waitForJob(fake, id: ModelTestIDs.job, runtime: .live)
            XCTFail("Expected response identity rejection")
        } catch let error as JobPollingError {
            XCTAssertEqual(error, .responseMismatch(expectedID: ModelTestIDs.job, actualID: ModelTestIDs.project))
        }
    }
}
