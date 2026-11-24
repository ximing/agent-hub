@testable import AgentHubAppUI
import AgentHubContract
import AgentHubCore
import AgentHubUI
import XCTest

@MainActor
final class HubAssetListSelectionTests: XCTestCase {
    func testEmptyAndInitiallyUnselectedListsDoNotChooseTheFirstAsset() throws {
        let id = ModelTestIDs.promptAsset
        XCTAssertNil(HubAssetListSelection.visibleID(nil, in: []))
        XCTAssertNil(HubAssetListSelection.visibleID(nil, in: [id]))
        XCTAssertNil(HubAssetListSelection.proposedID(nil, currentID: nil, visibleIDs: [id]))
        XCTAssertNil(HubAssetListSelection.proposedID(id, currentID: nil, visibleIDs: []))
        XCTAssertEqual(HubAssetListSelection.proposedID(id, currentID: nil, visibleIDs: [id]), id)
    }

    func testFavoritesCanHideSelectionWithoutStartingANewDraft() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let asset = try ModelTestFixtures.asset()
        fake.pages["prompt"] = try ModelTestFixtures.assetPage(assets: [asset])
        await app.browser.load()
        app.browser.selectedID = asset.id.raw
        let favorites = app.browser.assets.filter(\.favorite).map { $0.id.raw }

        XCTAssertNil(HubAssetListSelection.visibleID(app.browser.selectedID, in: favorites))
        XCTAssertNil(HubAssetListSelection.proposedID(nil, currentID: app.browser.selectedID, visibleIDs: favorites))
        XCTAssertEqual(app.browser.selectedID, asset.id.raw)
        XCTAssertEqual(
            HubAssetListSelection.visibleID(app.browser.selectedID, in: app.browser.assets.map { $0.id.raw }),
            asset.id.raw
        )
    }

    func testStaleAndRepeatedProposalsDoNotCommitAndNewProposalCanBeDeferred() {
        let current = ModelTestIDs.promptAsset
        let target = ModelTestIDs.otherPromptAsset
        var selectedID: String? = current
        XCTAssertNil(HubAssetListSelection.proposedID(target, currentID: selectedID, visibleIDs: [current]))
        XCTAssertNil(HubAssetListSelection.proposedID(current, currentID: selectedID, visibleIDs: [current, target]))
        let proposal = HubAssetListSelection.proposedID(target, currentID: selectedID, visibleIDs: [target, current])
        XCTAssertEqual(proposal, target)
        // Merely offering a target leaves the old ID available to a future
        // draft coordinator; canceling would omit this explicit commit.
        XCTAssertEqual(selectedID, current)
        selectedID = proposal
        XCTAssertEqual(selectedID, target)
    }

    func testPaginationKeepsSelectionAndAllowsSelectingAnAppendedAsset() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let first = try ModelTestFixtures.asset()
        let second = try ModelTestFixtures.asset(id: ModelTestIDs.otherPromptAsset)
        let firstPage = try ModelTestFixtures.assetPage(assets: [first], nextCursor: "2")
        let secondPage = try ModelTestFixtures.assetPage(assets: [second])
        fake.listAssetsHandler = { $0.cursor == nil ? firstPage : secondPage }
        await app.browser.load()
        app.browser.selectedID = first.id.raw
        await app.browser.loadMore()
        let ids = app.browser.assets.map { $0.id.raw }
        XCTAssertEqual(HubAssetListSelection.visibleID(app.browser.selectedID, in: ids), first.id.raw)
        XCTAssertEqual(HubAssetListSelection.proposedID(second.id.raw, currentID: app.browser.selectedID, visibleIDs: ids), second.id.raw)
        XCTAssertEqual(fake.assetQueries.map(\.cursor), [nil, "2"])
    }

    func testSearchReplacementAndEmptyPageUseModelReconciliation() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let first = try ModelTestFixtures.asset()
        let second = try ModelTestFixtures.asset(id: ModelTestIDs.otherPromptAsset)
        fake.pages["prompt"] = try ModelTestFixtures.assetPage(assets: [first])
        await app.browser.load()
        app.browser.selectedID = first.id.raw

        app.browser.query = "another result"
        fake.pages["prompt"] = try ModelTestFixtures.assetPage(assets: [second])
        await app.browser.load()
        XCTAssertNil(app.browser.selectedID)
        XCTAssertNil(HubAssetListSelection.visibleID(app.browser.selectedID, in: [second.id.raw]))

        app.browser.selectedID = second.id.raw
        fake.pages["prompt"] = try ModelTestFixtures.assetPage(assets: [])
        await app.browser.refresh()
        XCTAssertEqual(app.browser.phase, .empty)
        XCTAssertNil(app.browser.selectedID)
        XCTAssertNil(HubAssetListSelection.proposedID(second.id.raw, currentID: nil, visibleIDs: []))
    }

    func testTemporaryEmptyReloadDoesNotClearIDBeforeResponse() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let asset = try ModelTestFixtures.asset()
        let page = try ModelTestFixtures.assetPage(assets: [asset])
        fake.pages["prompt"] = page
        await app.browser.load()
        app.browser.selectedID = asset.id.raw
        let started = expectation(description: "replacement request started")
        var response: CheckedContinuation<AssetPage, Error>?
        fake.listAssetsHandler = { _ in
            try await withCheckedThrowingContinuation {
                response = $0
                started.fulfill()
            }
        }
        let loading = Task { await app.browser.load() }
        await fulfillment(of: [started], timeout: 1)
        XCTAssertTrue(app.browser.assets.isEmpty)
        XCTAssertEqual(app.browser.phase, .loading)
        XCTAssertNil(HubAssetListSelection.proposedID(nil, currentID: app.browser.selectedID, visibleIDs: []))
        XCTAssertEqual(app.browser.selectedID, asset.id.raw)
        let pending = try XCTUnwrap(response)
        pending.resume(returning: page)
        await loading.value
        XCTAssertEqual(HubAssetListSelection.visibleID(app.browser.selectedID, in: [asset.id.raw]), asset.id.raw)
    }

    func testFailedRefreshKeepsVisibleSelection() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let asset = try ModelTestFixtures.asset()
        fake.pages["prompt"] = try ModelTestFixtures.assetPage(assets: [asset])
        await app.browser.load()
        app.browser.selectedID = asset.id.raw
        fake.listError = HubClientError.transport("offline")
        await app.browser.refresh()
        XCTAssertNotNil(app.browser.failure)
        XCTAssertEqual(HubAssetListSelection.visibleID(app.browser.selectedID, in: app.browser.assets.map { $0.id.raw }), asset.id.raw)
    }
}
