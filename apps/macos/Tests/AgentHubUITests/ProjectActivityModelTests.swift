import AgentHubContract
import AgentHubCore
import AgentHubUI
import XCTest

@MainActor
final class ProjectActivityModelTests: XCTestCase {
    func testDeviceProjectUsesReturnedGenerationOnNextWrite() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        fake.deviceProjectResult = .success(try ModelTestFixtures.deviceProject(generation: "3"))

        _ = await app.projects.putDeviceProject(
            id: ModelTestIDs.project,
            deviceID: ModelTestIDs.device,
            projectID: ModelTestIDs.project,
            localInstanceID: ModelTestIDs.device
        )
        XCTAssertEqual(fake.deviceProjectRequests.last?.baseGeneration, "0")

        fake.deviceProjectResult = .success(try ModelTestFixtures.deviceProject(generation: "4"))
        _ = await app.projects.putDeviceProject(
            id: ModelTestIDs.project,
            deviceID: ModelTestIDs.device,
            projectID: ModelTestIDs.project,
            localInstanceID: ModelTestIDs.device
        )
        XCTAssertEqual(fake.deviceProjectRequests.last?.baseGeneration, "3")
        XCTAssertEqual(app.projects.deviceProjects.last?.generation.raw, "4")
        XCTAssertFalse(app.projects.isMutating)
    }

    func testConcurrentProjectResponsesRetainBothConfirmedWritesAndDrainPendingCount() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let firstProject = try ModelTestFixtures.project(id: ModelTestIDs.project, name: "first")
        let secondProject = try ModelTestFixtures.project(id: ModelTestIDs.otherPromptAsset, name: "second")
        let firstStarted = expectation(description: "first project mutation started")
        var firstResponse: CheckedContinuation<Project, Error>?
        fake.createProjectHandler = { request in
            if request.name == "first" {
                return try await withCheckedThrowingContinuation { continuation in
                    firstResponse = continuation
                    firstStarted.fulfill()
                }
            }
            return secondProject
        }

        let oldRequest = Task { await app.projects.createProject(name: "first") }
        await fulfillment(of: [firstStarted], timeout: 1)
        let second = await app.projects.createProject(name: "second")
        XCTAssertEqual(second, secondProject)
        let continuation = try XCTUnwrap(firstResponse)
        continuation.resume(returning: firstProject)
        let first = await oldRequest.value

        XCTAssertEqual(first, firstProject)
        XCTAssertEqual(app.projects.projects, [secondProject, firstProject])
        XCTAssertEqual(app.projects.pendingMutations, 0)
        XCTAssertFalse(app.projects.isMutating)
    }

    func testSingleJobSuccessAndFailureRetainLastConfirmedResult() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let job = try ModelTestFixtures.job()
        fake.jobResult = .success(job)

        let loaded = await app.activity.lookupJob(id: ModelTestIDs.job)
        XCTAssertEqual(loaded, job)
        XCTAssertEqual(app.activity.jobs, [job])
        XCTAssertNil(app.activity.failure)
        XCTAssertFalse(app.activity.isLookingUpJob)
        XCTAssertEqual(app.activity.events.last?.outcome, .succeeded)

        fake.jobResult = .failure(
            HubClientError.http(
                HubServerError(status: 503, code: "UNAVAILABLE", message: "Later.", details: nil)
            )
        )
        let failed = await app.activity.lookupJob(id: ModelTestIDs.job)
        XCTAssertNil(failed)
        XCTAssertEqual(app.activity.jobs, [job])
        XCTAssertEqual(app.activity.lookedUpJobs[ModelTestIDs.job], job)
        XCTAssertEqual(app.activity.failure?.code, "UNAVAILABLE")
        XCTAssertFalse(app.activity.isLookingUpJob)
        XCTAssertEqual(app.activity.events.last?.outcome, .failed)
    }
}
