import AgentHubContract
import AgentHubCore
import AgentHubUI
import XCTest

@MainActor
final class PromptUseModelTests: XCTestCase {
    func testLoadsSelectedHeadInsteadOfSharedDraftAndCopiesOnePassLiteralText() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        app.prompt.body = "STALE DRAFT MUST NOT BE COPIED"
        app.prompt.syncVariablesFromBody()

        let asset = try ModelTestFixtures.asset(head: ModelTestIDs.revision2)
        let revision = try ModelTestFixtures.promptRevision(
            id: ModelTestIDs.revision2,
            body: "Hello {{topic}} / {{other}}",
            variables: [("topic", true, "Required topic"), ("other", false, nil)]
        )
        fake.assetResults[asset.id.raw] = .success(asset)
        fake.revisionResults["\(asset.id.raw)/\(ModelTestIDs.revision2)"] = .success(revision)

        await app.promptUse.load(assetID: asset.id.raw)
        XCTAssertEqual(app.promptUse.assetID, asset.id.raw)
        XCTAssertEqual(app.promptUse.revision?.id.raw, ModelTestIDs.revision2)
        XCTAssertEqual(app.promptUse.body, "Hello {{topic}} / {{other}}")
        XCTAssertEqual(app.promptUse.variables.map(\.name), ["topic", "other"])
        XCTAssertEqual(app.promptUse.variables[0].detail, "Required topic")
        XCTAssertEqual(app.prompt.body, "STALE DRAFT MUST NOT BE COPIED")

        app.promptUse.requestCopy()
        XCTAssertNil(app.promptUse.copyText)
        XCTAssertEqual(app.promptUse.copyBlocked, ["topic"])
        XCTAssertEqual(app.promptUse.copyCount, 0)

        app.promptUse.updateValue(name: "topic", value: "A {{other}}")
        app.promptUse.updateValue(name: "other", value: "B")
        app.promptUse.requestCopy()
        XCTAssertEqual(app.promptUse.copyText, "Hello A {{other}} / B")
        XCTAssertEqual(app.promptUse.copyCount, 1)
        XCTAssertNil(app.promptUse.failure)
        XCTAssertEqual(app.prompt.body, "STALE DRAFT MUST NOT BE COPIED")
    }

    func testFailedReloadClearsPreviousRevisionAndCannotCopy() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let asset = try ModelTestFixtures.asset()
        let revision = try ModelTestFixtures.promptRevision(body: "REMOTE {{topic}}")
        fake.assetResults[asset.id.raw] = .success(asset)
        fake.revisionResults["\(asset.id.raw)/\(ModelTestIDs.revision1)"] = .success(revision)
        await app.promptUse.load(assetID: asset.id.raw)
        app.promptUse.updateValue(name: "topic", value: "first")
        app.promptUse.requestCopy()
        XCTAssertEqual(app.promptUse.copyCount, 1)

        app.prompt.body = "STALE DRAFT"
        fake.assetHandler = { _ in
            throw HubClientError.http(
                HubServerError(status: 503, code: "UNAVAILABLE", message: "Try later.", details: nil)
            )
        }
        await app.promptUse.load(assetID: ModelTestIDs.otherPromptAsset)

        XCTAssertEqual(app.promptUse.phase, .failed)
        XCTAssertEqual(app.promptUse.failure?.code, "UNAVAILABLE")
        XCTAssertNil(app.promptUse.asset)
        XCTAssertNil(app.promptUse.revision)
        XCTAssertEqual(app.promptUse.body, "")
        XCTAssertTrue(app.promptUse.variables.isEmpty)
        XCTAssertNil(app.promptUse.copyText)
        XCTAssertFalse(app.promptUse.canCopy)
        app.promptUse.requestCopy()
        XCTAssertEqual(app.promptUse.copyCount, 1)
        XCTAssertNil(app.promptUse.copyText)
        XCTAssertEqual(app.prompt.body, "STALE DRAFT")
    }

    func testLateHeadLoadCannotReplaceNewerSelection() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let firstAsset = try ModelTestFixtures.asset()
        let otherAsset = try ModelTestFixtures.asset(
            id: ModelTestIDs.otherPromptAsset,
            head: ModelTestIDs.revision2
        )
        let firstRevision = try ModelTestFixtures.promptRevision(body: "FIRST")
        let otherRevision = try ModelTestFixtures.promptRevision(
            assetID: ModelTestIDs.otherPromptAsset,
            id: ModelTestIDs.revision2,
            body: "SECOND",
            variables: []
        )
        fake.revisionResults["\(ModelTestIDs.promptAsset)/\(ModelTestIDs.revision1)"] = .success(firstRevision)
        fake.revisionResults["\(ModelTestIDs.otherPromptAsset)/\(ModelTestIDs.revision2)"] = .success(otherRevision)
        let firstStarted = expectation(description: "first Prompt asset request started")
        var firstResponse: CheckedContinuation<Asset, Error>?
        fake.assetHandler = { id in
            if id == ModelTestIDs.promptAsset {
                return try await withCheckedThrowingContinuation { continuation in
                    firstResponse = continuation
                    firstStarted.fulfill()
                }
            }
            return otherAsset
        }

        let oldRequest = Task { await app.promptUse.load(assetID: ModelTestIDs.promptAsset) }
        await fulfillment(of: [firstStarted], timeout: 1)
        await app.promptUse.load(assetID: ModelTestIDs.otherPromptAsset)
        let continuation = try XCTUnwrap(firstResponse)
        continuation.resume(returning: firstAsset)
        await oldRequest.value

        XCTAssertEqual(app.promptUse.assetID, ModelTestIDs.otherPromptAsset)
        XCTAssertEqual(app.promptUse.revision?.id.raw, ModelTestIDs.revision2)
        XCTAssertEqual(app.promptUse.body, "SECOND")
        app.promptUse.requestCopy()
        XCTAssertEqual(app.promptUse.copyText, "SECOND")
    }

    func testMissingHeadNeverFallsBackToDraft() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        app.prompt.body = "DO NOT COPY"
        let asset = try ModelTestFixtures.asset(head: nil)
        fake.assetResults[asset.id.raw] = .success(asset)

        await app.promptUse.load(assetID: asset.id.raw)
        app.promptUse.requestCopy()

        XCTAssertEqual(app.promptUse.phase, .failed)
        XCTAssertFalse(app.promptUse.canCopy)
        XCTAssertNil(app.promptUse.revision)
        XCTAssertEqual(app.promptUse.body, "")
        XCTAssertNil(app.promptUse.copyText)
        XCTAssertEqual(app.promptUse.copyCount, 0)
    }
}
