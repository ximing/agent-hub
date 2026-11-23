import AgentHubContract
import AgentHubCore
import AgentHubUI
import XCTest

@MainActor
final class RevisionListModelTests: XCTestCase {
    func testFirstPageAndCursorAppendServerHistory() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let first = try ModelTestFixtures.promptRevision(id: ModelTestIDs.revision1, body: "first")
        let second = try ModelTestFixtures.promptRevision(id: ModelTestIDs.revision2, body: "second")
        let firstPage = try ModelTestFixtures.revisionPage(revisions: [first], nextCursor: "2")
        let secondPage = try ModelTestFixtures.revisionPage(revisions: [second])
        fake.listRevisionsHandler = { _, query in
            query.cursor == nil ? firstPage : secondPage
        }

        await app.revisions.select(assetID: ModelTestIDs.promptAsset)
        XCTAssertEqual(app.revisions.visible.map { $0.id.raw }, [ModelTestIDs.revision1])
        XCTAssertEqual(app.revisions.nextCursor, "2")
        XCTAssertEqual(app.revisions.lastQuery?.cursor, nil)

        await app.revisions.loadMore()
        XCTAssertEqual(
            app.revisions.visible.map { $0.id.raw },
            [ModelTestIDs.revision1, ModelTestIDs.revision2]
        )
        XCTAssertNil(app.revisions.nextCursor)
        XCTAssertEqual(fake.revisionPageQueries.map(\.cursor), [nil, "2"])
        XCTAssertEqual(app.revisions.phase, .ready)
        XCTAssertTrue(app.revisions.presentsSuccess)
    }

    func testCrossAssetSelectionIgnoresLateResponse() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let first = try ModelTestFixtures.promptRevision(body: "first")
        let other = try ModelTestFixtures.promptRevision(
            assetID: ModelTestIDs.otherPromptAsset,
            id: ModelTestIDs.revision2,
            body: "other"
        )
        let firstPage = try ModelTestFixtures.revisionPage(revisions: [first])
        let otherPage = try ModelTestFixtures.revisionPage(revisions: [other])
        let firstStarted = expectation(description: "first asset request started")
        var firstResponse: CheckedContinuation<RevisionPage, Error>?
        fake.listRevisionsHandler = { assetID, _ in
            if assetID == ModelTestIDs.promptAsset {
                return try await withCheckedThrowingContinuation { continuation in
                    firstResponse = continuation
                    firstStarted.fulfill()
                }
            }
            return otherPage
        }

        let oldRequest = Task { await app.revisions.select(assetID: ModelTestIDs.promptAsset) }
        await fulfillment(of: [firstStarted], timeout: 1)
        await app.revisions.select(assetID: ModelTestIDs.otherPromptAsset)
        let continuation = try XCTUnwrap(firstResponse)
        continuation.resume(returning: firstPage)
        await oldRequest.value

        XCTAssertEqual(app.revisions.assetID, ModelTestIDs.otherPromptAsset)
        XCTAssertEqual(app.revisions.visible.map { $0.id.raw }, [ModelTestIDs.revision2])
        XCTAssertTrue(app.revisions.visible.allSatisfy { $0.assetId.raw == ModelTestIDs.otherPromptAsset })
        XCTAssertNil(app.revisions.failure)
    }

    func testRefreshAndPaginationFailuresRetainVisibleHistoryAndCursor() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let revision = try ModelTestFixtures.promptRevision()
        fake.revisionPages[ModelTestIDs.promptAsset] = try ModelTestFixtures.revisionPage(
            revisions: [revision],
            nextCursor: "2"
        )
        await app.revisions.select(assetID: ModelTestIDs.promptAsset)
        fake.revisionListError = HubClientError.http(
            HubServerError(status: 503, code: "UNAVAILABLE", message: "Later.", details: nil)
        )

        await app.revisions.refresh()
        XCTAssertEqual(app.revisions.visible, [revision])
        XCTAssertEqual(app.revisions.nextCursor, "2")
        XCTAssertEqual(app.revisions.phase, .ready)
        XCTAssertEqual(app.revisions.failure?.code, "UNAVAILABLE")

        await app.revisions.loadMore()
        XCTAssertEqual(app.revisions.visible, [revision])
        XCTAssertEqual(app.revisions.nextCursor, "2")
        XCTAssertEqual(app.revisions.phase, .failed)
        XCTAssertEqual(app.revisions.failure?.code, "UNAVAILABLE")
        XCTAssertEqual(fake.revisionPageQueries.map(\.cursor), [nil, nil, "2"])
    }
}
