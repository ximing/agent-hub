import AgentHubContract
import AgentHubCore
@testable import AgentHubUI
import Foundation
import Observation
import XCTest

/// Gates intentionally ignore cancellation until resolved, exercising identity checks as well as cancellation.
@MainActor
private final class ReadGate<Value: Sendable> {
    let entered = XCTestExpectation(description: "read entered")
    let cancelled = XCTestExpectation(description: "read cancelled")
    private var continuation: CheckedContinuation<Value, Error>?

    func response() async throws -> Value {
        let cancelled = cancelled
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                continuation = $0
                entered.fulfill()
            }
        } onCancel: {
            cancelled.fulfill()
        }
    }

    func resolve(_ result: Result<Value, Error>) {
        let pending = continuation
        continuation = nil
        pending?.resume(with: result)
    }
}

private actor ReadHTTPTransport: HTTPTransport {
    let entered = XCTestExpectation(description: "transport entered")
    let cancelled = XCTestExpectation(description: "transport cancelled")
    private var continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>?

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation {
                continuation = $0
                entered.fulfill()
            }
        } onCancel: {
            cancelled.fulfill()
            Task { await self.stop() }
        }
    }

    private func stop() {
        continuation?.resume(throwing: URLError(.cancelled))
        continuation = nil
    }
}

private struct GateSkillImporter: SkillPackageImporting {
    let load: @Sendable (String) async throws -> SkillPackageDraft
    func readLocalDirectory(url: URL) throws -> SkillPackageDraft {
        throw HubClientError.invalidRequest("not used")
    }
    func importGitHub(urlString: String) async throws -> SkillPackageDraft { try await load(urlString) }
}

@MainActor
final class ReadLifecycleTests: XCTestCase {
    func testModelCancellationReachesHubClientAndActualTransport() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let transport = ReadHTTPTransport()
        let client = HubAPIClient(
            baseURL: URL(string: "https://example.invalid")!, bearerToken: "test", transport: transport
        )
        fake.listAssetsHandler = { try await client.listAssets($0) }
        let request = Task { await app.browser.load() }
        await fulfillment(of: [transport.entered], timeout: 1)
        app.browser.cancelReads()
        await fulfillment(of: [transport.cancelled], timeout: 1)
        await request.value
        XCTAssertEqual(app.browser.phase, .idle)
        XCTAssertNil(app.browser.failure)
        XCTAssertTrue(app.activity.events.isEmpty)
    }

    func testOldQueryCancellationAndDeferCannotAffectNewRequest() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let old = ReadGate<AssetPage>()
        let new = ReadGate<AssetPage>()
        fake.listAssetsHandler = { query in
            try await (query.q == "old" ? old : new).response()
        }
        app.browser.query = "old"
        let first = Task { await app.browser.load() }
        await fulfillment(of: [old.entered], timeout: 1)
        app.browser.query = "new"
        let second = Task { await app.browser.load() }
        await fulfillment(of: [new.entered, old.cancelled], timeout: 1)
        first.cancel()
        old.resolve(.success(try ModelTestFixtures.assetPage(assets: [ModelTestFixtures.asset()])))
        await first.value
        XCTAssertEqual(app.browser.phase, .loading)
        XCTAssertTrue(app.browser.assets.isEmpty)
        let selected = try ModelTestFixtures.asset(id: ModelTestIDs.otherPromptAsset)
        new.resolve(.success(try ModelTestFixtures.assetPage(assets: [selected])))
        await second.value
        XCTAssertEqual(app.browser.assets, [selected])
        XCTAssertEqual(app.browser.phase, .ready)
        XCTAssertEqual(app.activity.events.map(\.outcome), [.succeeded])
    }

    func testPaginationCannotAppendAcrossKindOrQueryChange() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let initial = try ModelTestFixtures.assetPage(assets: [ModelTestFixtures.asset()], nextCursor: "1")
        let page = ReadGate<AssetPage>()
        fake.listAssetsHandler = { query in
            if query.cursor != nil { return try await page.response() }
            return initial
        }
        await app.browser.load()
        let more = Task { await app.browser.loadMore() }
        await fulfillment(of: [page.entered], timeout: 1)
        app.browser.kind = .skill
        app.browser.query = "changed"
        await fulfillment(of: [page.cancelled], timeout: 1)
        await app.browser.loadMore()
        XCTAssertEqual(fake.assetQueries.count, 2)
        XCTAssertEqual(fake.assetQueries.last?.cursor, "1")
        let skill = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill")
        fake.listAssetsHandler = { _ in try ModelTestFixtures.assetPage(assets: [skill]) }
        await app.browser.load()
        page.resolve(.success(initial))
        await more.value
        XCTAssertEqual(app.browser.assets, [skill])
        XCTAssertNil(app.browser.nextCursor)
        XCTAssertEqual(app.browser.phase, .ready)
    }

    func testExplicitCancelAndLateFailureAreSilentAndLeaveLoading() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let gate = ReadGate<AssetPage>()
        fake.listAssetsHandler = { _ in try await gate.response() }
        let request = Task { await app.browser.load() }
        await fulfillment(of: [gate.entered], timeout: 1)
        app.browser.cancelReads()
        XCTAssertEqual(app.browser.phase, .idle)
        await fulfillment(of: [gate.cancelled], timeout: 1)
        gate.resolve(.failure(HubClientError.transport("late failure")))
        await request.value
        XCTAssertNil(app.browser.failure)
        XCTAssertTrue(app.activity.events.isEmpty)
    }

    func testDuplicatePageReadsReplaceEachOtherWithoutAppendingTwice() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let asset = try ModelTestFixtures.asset()
        fake.pages["prompt"] = try ModelTestFixtures.assetPage(assets: [asset], nextCursor: "1")
        await app.browser.load()
        let old = ReadGate<AssetPage>()
        let new = ReadGate<AssetPage>()
        var calls = 0
        fake.listAssetsHandler = { _ in
            calls += 1
            return try await (calls == 1 ? old : new).response()
        }
        let first = Task { await app.browser.loadMore() }
        await fulfillment(of: [old.entered], timeout: 1)
        let second = Task { await app.browser.loadMore() }
        await fulfillment(of: [new.entered, old.cancelled], timeout: 1)
        let appended = try ModelTestFixtures.asset(id: ModelTestIDs.otherPromptAsset)
        let page = try ModelTestFixtures.assetPage(assets: [appended])
        new.resolve(.success(page))
        await second.value
        old.resolve(.success(page))
        await first.value
        XCTAssertEqual(app.browser.assets, [asset, appended])
        XCTAssertNil(app.browser.nextCursor)
    }

    func testOverlappingMetadataAndRevisionWritesKeepBothResults() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let asset = try ModelTestFixtures.asset()
        fake.assetResults[asset.id.raw] = .success(asset)
        fake.revisionResults["\(asset.id.raw)/\(ModelTestIDs.revision1)"] = .success(
            try ModelTestFixtures.promptRevision(assetID: asset.id.raw, id: ModelTestIDs.revision1, body: "original")
        )
        await app.editor.load(assetID: asset.id.raw)
        let metadata = ReadGate<Asset>()
        fake.updateAssetHandler = { _ in try await metadata.response() }
        let first = Task { await app.editor.saveMetadata() }
        await fulfillment(of: [metadata.entered], timeout: 1)
        app.editor.body = "new body"
        let revision = try ModelTestFixtures.promptRevision(assetID: asset.id.raw, id: ModelTestIDs.revision2, body: "new body")
        fake.createRevisionResult = .success(revision)
        let savedRevision = await app.editor.saveRevision()
        XCTAssertEqual(savedRevision, revision)
        XCTAssertTrue(app.editor.isSaving)
        metadata.resolve(.success(asset))
        let savedMetadata = await first.value
        XCTAssertEqual(savedMetadata, asset)
        XCTAssertEqual(app.editor.baseRevisionID, revision.id.raw)
        XCTAssertTrue(app.editor.revisionSaved)
        XCTAssertFalse(app.editor.isSaving)
        XCTAssertEqual(app.activity.events.map(\.action), ["asset.load", "revision.create", "asset.update"])
    }

    func testEditorSwitchCancelsOldAssetAndIgnoresNonCooperativeResponse() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let old = ReadGate<Asset>()
        let next = try ModelTestFixtures.asset(id: ModelTestIDs.otherPromptAsset, head: nil)
        fake.assetHandler = { id in
            if id == ModelTestIDs.promptAsset { return try await old.response() }
            return next
        }
        let request = Task { await app.editor.load(assetID: ModelTestIDs.promptAsset) }
        await fulfillment(of: [old.entered], timeout: 1)
        await app.editor.load(assetID: next.id.raw)
        await fulfillment(of: [old.cancelled], timeout: 1)
        old.resolve(.success(try ModelTestFixtures.asset()))
        await request.value
        XCTAssertEqual(app.editor.asset, next)
        XCTAssertEqual(app.editor.phase, .ready)
        XCTAssertNil(app.editor.failure)
        XCTAssertEqual(app.activity.events.count, 1)
    }

    func testCallerCancellationDrainsEditorLoadingWithoutFailureActivity() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let gate = ReadGate<Asset>()
        fake.assetHandler = { _ in try await gate.response() }
        let request = Task { await app.editor.load(assetID: ModelTestIDs.promptAsset) }
        await fulfillment(of: [gate.entered], timeout: 1)
        let leftLoading = expectation(description: "editor left loading before transport cooperated")
        withObservationTracking { _ = app.editor.phase } onChange: { leftLoading.fulfill() }
        request.cancel()
        await fulfillment(of: [gate.cancelled, leftLoading], timeout: 1)
        XCTAssertEqual(app.editor.phase, .idle)
        gate.resolve(.failure(URLError(.timedOut)))
        await request.value
        XCTAssertEqual(app.editor.phase, .idle)
        XCTAssertNil(app.editor.failure)
        XCTAssertTrue(app.activity.events.isEmpty)
    }

    func testSelectionChangeCancelsSkillImportAndLateDraftCannotReplaceNewKind() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let gate = ReadGate<SkillPackageDraft>()
        app.editor.skillImporter = GateSkillImporter(load: { _ in try await gate.response() })
        app.editor.beginNewDraft(kind: .skill)
        app.editor.githubSkillURL = "https://example.invalid/skill"
        let request = Task { await app.editor.importGitHubSkill() }
        await fulfillment(of: [gate.entered], timeout: 1)
        app.editor.beginNewDraft(kind: .rule)
        let ruleBody = app.editor.body
        await fulfillment(of: [gate.cancelled], timeout: 1)
        gate.resolve(.success(SkillPackageEditor.manualDraft(slug: "old-skill", description: "old")))
        await request.value
        XCTAssertEqual(app.editor.draftKind, .rule)
        XCTAssertEqual(app.editor.body, ruleBody)
        XCTAssertNil(app.editor.skillIntakeMessage)
        XCTAssertNil(app.editor.failure)
    }

    func testRevisionPageDeferCannotClearNewAssetsLoading() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let old = ReadGate<RevisionPage>()
        let new = ReadGate<RevisionPage>()
        fake.listRevisionsHandler = { id, _ in
            try await (id == ModelTestIDs.promptAsset ? old : new).response()
        }
        let first = Task { await app.revisions.select(assetID: ModelTestIDs.promptAsset) }
        await fulfillment(of: [old.entered], timeout: 1)
        let second = Task { await app.revisions.select(assetID: ModelTestIDs.otherPromptAsset) }
        await fulfillment(of: [new.entered, old.cancelled], timeout: 1)
        old.resolve(.success(try ModelTestFixtures.revisionPage(revisions: [], nextCursor: "1")))
        await first.value
        XCTAssertEqual(app.revisions.phase, .loading)
        XCTAssertNil(app.revisions.nextCursor)
        new.resolve(.success(try ModelTestFixtures.revisionPage(revisions: [])))
        await second.value
        XCTAssertEqual(app.revisions.phase, .empty)
        XCTAssertNil(app.revisions.failure)
    }

    func testConfirmedRevisionSurvivesCallerAndReadCancellationAfterSelectionChange() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let asset = try ModelTestFixtures.asset()
        fake.assetResults[asset.id.raw] = .success(asset)
        fake.revisionResults["\(asset.id.raw)/\(ModelTestIDs.revision1)"] = .success(
            try ModelTestFixtures.promptRevision(assetID: asset.id.raw, id: ModelTestIDs.revision1, body: "original")
        )
        await app.editor.load(assetID: asset.id.raw)
        app.editor.body = "submitted"
        let gate = ReadGate<Revision>()
        fake.createRevisionHandler = { _ in try await gate.response() }
        let request = Task { await app.editor.saveRevision() }
        await fulfillment(of: [gate.entered], timeout: 1)
        app.editor.select(assetID: ModelTestIDs.otherPromptAsset)
        app.editor.cancelReads()
        request.cancel()
        let saved = try ModelTestFixtures.promptRevision(assetID: asset.id.raw, id: ModelTestIDs.revision2, body: "submitted")
        gate.resolve(.success(saved))
        let result = await request.value
        XCTAssertEqual(result, saved)
        XCTAssertEqual(app.editor.assetID, ModelTestIDs.otherPromptAsset)
        XCTAssertEqual(app.editor.phase, .idle)
        XCTAssertNil(app.editor.headRevision)
        XCTAssertFalse(app.editor.isSaving)
        XCTAssertEqual(app.activity.events.last?.resourceID, saved.id.raw)
        XCTAssertEqual(app.activity.events.last?.outcome, .succeeded)
    }

    func testCancelledConfirmationReadKeepsSuccessfulTypedCreate() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let asset = try ModelTestFixtures.asset(head: nil)
        let revision = try ModelTestFixtures.promptRevision(assetID: asset.id.raw, id: ModelTestIDs.revision2, body: "saved")
        fake.createAssetResult = .success(asset)
        fake.createRevisionResult = .success(revision)
        let confirmation = ReadGate<Asset>()
        fake.assetHandler = { _ in try await confirmation.response() }
        app.editor.beginNewDraft(kind: .prompt)
        app.editor.title = "Saved"
        app.editor.slug = "saved"
        app.editor.body = "saved"
        let request = Task { await app.editor.createAssetAndRevision() }
        await fulfillment(of: [confirmation.entered], timeout: 1)
        request.cancel()
        await fulfillment(of: [confirmation.cancelled], timeout: 1)
        confirmation.resolve(.success(try ModelTestFixtures.asset(head: revision.id.raw)))
        let result = await request.value
        XCTAssertEqual(result, revision)
        XCTAssertTrue(app.editor.revisionSaved)
        XCTAssertEqual(app.editor.savedRevision, revision)
        XCTAssertEqual(app.editor.phase, .ready)
        XCTAssertNil(app.editor.failure)
        XCTAssertFalse(app.editor.isSaving)
        XCTAssertEqual(fake.revisionRequests.count, 1)
    }

    func testFavoriteConfirmationCancelsStaleListWithoutLosingUserChange() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let original = try ModelTestFixtures.asset(head: nil)
        fake.pages["prompt"] = try ModelTestFixtures.assetPage(assets: [original])
        await app.browser.load()
        let stale = ReadGate<AssetPage>()
        fake.listAssetsHandler = { _ in try await stale.response() }
        let refresh = Task { await app.browser.refresh() }
        await fulfillment(of: [stale.entered], timeout: 1)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        object["favorite"] = true
        let updated = try modelDecode(Asset.self, object)
        fake.updateAssetResult = .success(updated)
        let result = await app.browser.setFavorite(assetID: original.id.raw, favorite: true)
        XCTAssertTrue(result)
        await fulfillment(of: [stale.cancelled], timeout: 1)
        stale.resolve(.success(try ModelTestFixtures.assetPage(assets: [original])))
        await refresh.value
        XCTAssertEqual(app.browser.assets.first?.favorite, true)
        XCTAssertEqual(app.browser.phase, .ready)
    }

    func testJobIDsHaveIndependentFailuresPendingStateAndResults() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let firstID = ModelTestIDs.job
        let otherID = ModelTestIDs.project
        let first = ReadGate<Job>()
        let other = ReadGate<Job>()
        fake.jobHandler = { id in try await (id == firstID ? first : other).response() }
        let one = Task { await app.activity.lookupJob(id: firstID) }
        await fulfillment(of: [first.entered], timeout: 1)
        let two = Task { await app.activity.lookupJob(id: otherID) }
        await fulfillment(of: [other.entered], timeout: 1)
        first.resolve(.failure(URLError(.timedOut)))
        let firstResult = await one.value
        XCTAssertNil(firstResult)
        XCTAssertNotNil(app.activity.jobFailures[firstID])
        XCTAssertNil(app.activity.failure)
        XCTAssertEqual(app.activity.pendingJobIDs, [otherID])
        let job = try ModelTestFixtures.job(id: otherID)
        other.resolve(.success(job))
        let secondResult = await two.value
        XCTAssertEqual(secondResult, job)
        XCTAssertEqual(app.activity.lookedUpJobs, [otherID: job])
        XCTAssertTrue(app.activity.pendingJobIDs.isEmpty)
    }

    func testSameJobOldDeferDoesNotDrainNewRequestAndCancellationIsSilent() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let old = ReadGate<Job>()
        let new = ReadGate<Job>()
        var call = 0
        fake.jobHandler = { _ in
            call += 1
            return try await (call == 1 ? old : new).response()
        }
        let first = Task { await app.activity.lookupJob(id: ModelTestIDs.job) }
        await fulfillment(of: [old.entered], timeout: 1)
        let second = Task { await app.activity.lookupJob(id: ModelTestIDs.job) }
        await fulfillment(of: [new.entered, old.cancelled], timeout: 1)
        old.resolve(.success(try ModelTestFixtures.job()))
        _ = await first.value
        XCTAssertEqual(app.activity.pendingJobIDs, [ModelTestIDs.job])
        app.activity.cancelReads(id: ModelTestIDs.job)
        XCTAssertTrue(app.activity.pendingJobIDs.isEmpty)
        new.resolve(.failure(URLError(.cancelled)))
        _ = await second.value
        XCTAssertTrue(app.activity.events.isEmpty)
        XCTAssertNil(app.activity.failure)
        XCTAssertTrue(app.activity.jobFailures.isEmpty)
    }

    func testPromptUseCancellationCancelsEditorReadAndCannotPublishCopyContent() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let gate = ReadGate<Asset>()
        fake.assetHandler = { _ in try await gate.response() }
        let request = Task { await app.promptUse.load(assetID: ModelTestIDs.promptAsset) }
        await fulfillment(of: [gate.entered], timeout: 1)
        request.cancel()
        await fulfillment(of: [gate.cancelled], timeout: 1)
        gate.resolve(.success(try ModelTestFixtures.asset()))
        await request.value
        XCTAssertEqual(app.promptUse.phase, .idle)
        XCTAssertFalse(app.promptUse.canCopy)
        XCTAssertNil(app.promptUse.failure)
        XCTAssertNil(app.editor.failure)
        XCTAssertTrue(app.activity.events.isEmpty)
    }

    func testPromptUseLoadAndCancelPreserveSharedDirtyDraftAndSelection() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let edited = try ModelTestFixtures.asset()
        let editedHead = try ModelTestFixtures.promptRevision(body: "original")
        let copied = try ModelTestFixtures.asset(id: ModelTestIDs.otherPromptAsset, head: ModelTestIDs.revision2)
        let copiedHead = try ModelTestFixtures.promptRevision(
            assetID: copied.id.raw, id: ModelTestIDs.revision2, body: "copy this"
        )
        fake.assetResults[edited.id.raw] = .success(edited)
        fake.revisionResults["\(edited.id.raw)/\(ModelTestIDs.revision1)"] = .success(editedHead)
        fake.assetResults[copied.id.raw] = .success(copied)
        fake.revisionResults["\(copied.id.raw)/\(ModelTestIDs.revision2)"] = .success(copiedHead)
        await app.editor.load(assetID: edited.id.raw)
        app.editor.title = "dirty title"
        app.editor.body = "unsaved editor body"
        let content = app.editor.content
        await app.promptUse.load(assetID: copied.id.raw)
        XCTAssertEqual(app.promptUse.body, "copy this")
        XCTAssertEqual(app.editor.assetID, edited.id.raw)
        XCTAssertEqual(app.editor.title, "dirty title")
        XCTAssertEqual(app.editor.body, "unsaved editor body")
        XCTAssertEqual(app.editor.content, content)
        XCTAssertEqual(app.editor.baseRevisionID, editedHead.id.raw)
        XCTAssertTrue(app.editor.isDirty)

        let gate = ReadGate<Asset>()
        fake.assetHandler = { _ in try await gate.response() }
        let reload = Task { await app.promptUse.load(assetID: copied.id.raw) }
        await fulfillment(of: [gate.entered], timeout: 1)
        app.promptUse.cancelReads()
        await fulfillment(of: [gate.cancelled], timeout: 1)
        gate.resolve(.success(copied))
        await reload.value
        XCTAssertEqual(app.promptUse.phase, .idle)
        XCTAssertFalse(app.promptUse.canCopy)
        XCTAssertEqual(app.editor.assetID, edited.id.raw)
        XCTAssertEqual(app.editor.title, "dirty title")
        XCTAssertEqual(app.editor.body, "unsaved editor body")
        XCTAssertEqual(app.editor.content, content)
        XCTAssertEqual(app.editor.baseRevisionID, editedHead.id.raw)
        XCTAssertTrue(app.editor.isDirty)
    }

    func testPromptUseCancelledRefreshCannotReusePreviousConfirmedHead() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let asset = try ModelTestFixtures.asset()
        fake.assetResults[asset.id.raw] = .success(asset)
        fake.revisionResults["\(asset.id.raw)/\(ModelTestIDs.revision1)"] = .success(
            try ModelTestFixtures.promptRevision(body: "previous confirmed body")
        )
        await app.promptUse.load(assetID: asset.id.raw)
        XCTAssertTrue(app.promptUse.canCopy)
        fake.assetHandler = { _ in throw URLError(.cancelled) }
        await app.promptUse.load(assetID: asset.id.raw)
        XCTAssertEqual(app.promptUse.phase, .idle)
        XCTAssertFalse(app.promptUse.canCopy)
        XCTAssertTrue(app.promptUse.body.isEmpty)
        XCTAssertNil(app.promptUse.failure)
    }

    func testOlderSessionMeCannotReplaceNewSignIn() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let gate = ReadGate<Me>()
        let profile = try fake.meResult.get()
        fake.meHandler = { try await gate.response() }
        let first = Task { await app.session.signIn(displayName: "older", password: "secret") }
        await fulfillment(of: [gate.entered], timeout: 1)
        fake.meHandler = nil
        await app.session.signIn(displayName: "newer", password: "secret")
        first.cancel()
        await fulfillment(of: [gate.cancelled], timeout: 1)
        gate.resolve(.success(profile))
        await first.value
        XCTAssertEqual(app.session.lastLoginDisplayName, "newer")
        XCTAssertTrue(app.session.authenticated)
        XCTAssertEqual(app.session.phase, .ready)
        XCTAssertNil(app.session.failure)
    }

    func testBindingReadCancellationNeverCreatesFailureActivity() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let gate = ReadGate<Binding>()
        fake.bindingHandler = { _ in try await gate.response() }
        let request = Task { await app.binding.refreshBinding(id: ModelTestIDs.binding) }
        await fulfillment(of: [gate.entered], timeout: 1)
        app.binding.cancelReads()
        await fulfillment(of: [gate.cancelled], timeout: 1)
        gate.resolve(.failure(HubClientError.transport("obsolete")))
        let result = await request.value
        XCTAssertNil(result)
        XCTAssertNil(app.binding.failure)
        XCTAssertTrue(app.activity.events.isEmpty)
    }
}
