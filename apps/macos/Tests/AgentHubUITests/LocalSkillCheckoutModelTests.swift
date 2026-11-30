import AgentHubContract
import AgentHubCore
import XCTest
@testable import AgentHubUI

@MainActor
final class LocalSkillCheckoutModelTests: XCTestCase {
    private let account = "12121212-1212-4212-8212-121212121212"

    private func temporaryHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("checkout-model-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        return home
    }

    func testCancelledQueueDoesNotMaterializeAndClearsSyncing() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let home = try temporaryHome()
        let model = LocalSkillCheckoutModel(session: app.session, home: home)
        let entered = expectation(description: "list suspended")
        var response: CheckedContinuation<AssetPage, Error>?
        fake.listAssetsHandler = { _ in
            try await withCheckedThrowingContinuation { response = $0; entered.fulfill() }
        }
        let sync = Task { await model.syncAll() }
        await fulfillment(of: [entered], timeout: 2)
        XCTAssertEqual(model.activity?.stage, .checking)
        XCTAssertEqual(model.queuedOperationCount, 1)
        let asset = try skillAsset(id: ModelTestIDs.skillAsset, slug: "review", head: ModelTestIDs.revision1)
        let revision = try skillRevision(assetID: asset.id.raw, id: ModelTestIDs.revision1, text: "stale")
        let queued = Task { await model.materialize(asset: asset, revision: revision) }
        // A MainActor barrier lets materialize enqueue behind the suspended list.
        await Task { @MainActor in }.value
        XCTAssertEqual(model.queuedOperationCount, 2)
        model.cancel()
        XCTAssertFalse(model.isSyncing)
        XCTAssertNil(model.activity)
        XCTAssertEqual(model.queuedOperationCount, 0)
        response?.resume(returning: try ModelTestFixtures.assetPage(assets: []))
        await sync.value
        await queued.value
        XCTAssertNil(model.ownedMarkdownURL(accountID: try XCTUnwrap(app.session.accountID), assetID: asset.id.raw, slug: asset.slug))
    }

    func testCallerCancellationDiscardsActiveSync() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let model = LocalSkillCheckoutModel(session: app.session, home: try temporaryHome())
        let entered = expectation(description: "list suspended")
        var response: CheckedContinuation<AssetPage, Error>?
        fake.listAssetsHandler = { _ in
            try await withCheckedThrowingContinuation { response = $0; entered.fulfill() }
        }
        let asset = try skillAsset(id: ModelTestIDs.skillAsset, slug: "review", head: ModelTestIDs.revision1)
        fake.revisionResults["\(asset.id.raw)/\(ModelTestIDs.revision1)"] = .success(try skillRevision(assetID: asset.id.raw, id: ModelTestIDs.revision1, text: "stale"))
        let sync = Task { await model.syncAll() }
        await fulfillment(of: [entered], timeout: 2)
        sync.cancel()
        response?.resume(returning: try ModelTestFixtures.assetPage(assets: [asset]))
        await sync.value
        XCTAssertNil(model.ownedMarkdownURL(accountID: try XCTUnwrap(app.session.accountID), assetID: asset.id.raw, slug: asset.slug))
        XCTAssertFalse(model.isSyncing)
    }

    func testMaterializeHeadPublishesExistingCheckoutBeforeNetworkFailure() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let home = try temporaryHome()
        let account = try XCTUnwrap(app.session.accountID)
        let writer = LocalSkillCheckoutModel(session: app.session, home: home)
        let asset = try skillAsset(id: ModelTestIDs.skillAsset, slug: "review", head: ModelTestIDs.revision1)
        let revision = try skillRevision(assetID: asset.id.raw, id: ModelTestIDs.revision1, text: "cached")
        await writer.syncListed(accountID: account, assets: [asset], revisions: [asset.id.raw: revision], prune: true)
        let markdown = try XCTUnwrap(writer.ownedMarkdownURL(accountID: account, assetID: asset.id.raw, slug: asset.slug))

        let reader = LocalSkillCheckoutModel(session: app.session, home: home)
        XCTAssertNil(reader.ownedMarkdownURL(accountID: account, assetID: asset.id.raw, slug: asset.slug))
        fake.revisionResults["\(asset.id.raw)/\(ModelTestIDs.revision1)"] = .failure(HubClientError.transport("offline"))
        await reader.materializeHead(of: asset)

        XCTAssertEqual(reader.ownedMarkdownURL(accountID: account, assetID: asset.id.raw, slug: asset.slug), markdown)
        XCTAssertEqual(reader.checkoutRevision(accountID: account, assetID: asset.id.raw), ModelTestIDs.revision1)
        XCTAssertEqual(try String(contentsOf: markdown, encoding: .utf8), "cached")
    }

    func testUnchangedHeadRestoresLocalEditsAndNestedPathIsUsedForCopy() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let model = LocalSkillCheckoutModel(session: app.session, home: try temporaryHome())
        let account = try XCTUnwrap(app.session.accountID)
        let asset = try skillAsset(id: ModelTestIDs.skillAsset, slug: "review", head: ModelTestIDs.revision1)
        let revision = try skillRevision(assetID: asset.id.raw, id: ModelTestIDs.revision1, text: "server", markdownPath: "nested/SKILL.md")
        fake.listAssetsHandler = { _ in try ModelTestFixtures.assetPage(assets: [asset]) }
        fake.revisionResults["\(asset.id.raw)/\(ModelTestIDs.revision1)"] = .success(revision)
        await model.syncAll()
        let markdown = try XCTUnwrap(model.ownedMarkdownURL(accountID: account, assetID: asset.id.raw, slug: asset.slug))
        XCTAssertTrue(markdown.path.hasSuffix("/review/nested/SKILL.md"))
        XCTAssertEqual(model.displayedMarkdownURL(accountID: account, assetID: asset.id.raw, slug: asset.slug), markdown)
        try Data("local edit".utf8).write(to: markdown)
        await model.syncAll()
        XCTAssertEqual(try String(contentsOf: markdown, encoding: .utf8), "server")
        try Data("another edit".utf8).write(to: markdown)
        await model.materializeHead(of: asset)
        XCTAssertEqual(try String(contentsOf: markdown, encoding: .utf8), "server")
    }

    func testOldAccountEditorCallbackDoesNotReachReplacementModel() async throws {
        let app = try await makeModelTestApp(fake: FakeHub())
        let callback = try XCTUnwrap(app.editor.onRevisionSaved)
        let asset = try skillAsset(id: ModelTestIDs.skillAsset, slug: "review", head: ModelTestIDs.revision1)
        let revision = try skillRevision(assetID: ModelTestIDs.otherPromptAsset, id: ModelTestIDs.revision1, text: "stale")
        await app.session.logout()
        await app.session.signIn(displayName: "agent-hub", password: "secret")
        XCTAssertTrue(app.session.authenticated)
        await callback(asset, revision)
        XCTAssertTrue(app.skillCheckouts.revisionByAssetID.isEmpty)
        XCTAssertTrue(app.skillCheckouts.messages.isEmpty)
    }

    func testQueuedPublishedRevisionRunsAfterSyncAndIncompleteListDoesNotPrune() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let model = LocalSkillCheckoutModel(session: app.session, home: try temporaryHome())
        let account = try XCTUnwrap(app.session.accountID)
        let asset = try skillAsset(id: ModelTestIDs.skillAsset, slug: "review", head: ModelTestIDs.revision1)
        let first = try skillRevision(assetID: asset.id.raw, id: ModelTestIDs.revision1, text: "old")
        let published = try skillRevision(assetID: asset.id.raw, id: ModelTestIDs.revision2, text: "published")
        let entered = expectation(description: "list suspended")
        var response: CheckedContinuation<AssetPage, Error>?
        fake.listAssetsHandler = { _ in
            try await withCheckedThrowingContinuation { response = $0; entered.fulfill() }
        }
        fake.revisionResults["\(asset.id.raw)/\(ModelTestIDs.revision1)"] = .success(first)
        let sync = Task { await model.syncAll() }
        await fulfillment(of: [entered], timeout: 2)
        let saved = Task { await model.materialize(asset: asset, revision: published) }
        await Task { @MainActor in }.value
        response?.resume(returning: try ModelTestFixtures.assetPage(assets: [asset]))
        await sync.value
        await saved.value
        let markdown = try XCTUnwrap(model.ownedMarkdownURL(accountID: account, assetID: asset.id.raw, slug: asset.slug))
        XCTAssertEqual(try String(contentsOf: markdown, encoding: .utf8), "published")
        XCTAssertEqual(model.checkoutRevision(accountID: account, assetID: asset.id.raw), ModelTestIDs.revision2)
        var pages = 0
        fake.listAssetsHandler = { _ in
            pages += 1
            return try ModelTestFixtures.assetPage(assets: [], nextCursor: String(pages + 1))
        }
        await model.syncAll()
        XCTAssertEqual(pages, 50)
        XCTAssertNotNil(model.syncMessage)
        XCTAssertEqual(try String(contentsOf: markdown, encoding: .utf8), "published")
    }

    func testSyncWritesHeadAndKeepsThePreviousFileWhenTheNextRevisionCannotBeWritten() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("checkout-model-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        let session = SessionModel(makeClient: { _ in FakeHub() })
        let model = LocalSkillCheckoutModel(session: session, home: home)
        let asset = try skillAsset(id: ModelTestIDs.skillAsset, slug: "review", head: ModelTestIDs.revision1)
        let first = try skillRevision(assetID: asset.id.raw, id: ModelTestIDs.revision1, text: "first")
        await model.syncListed(accountID: account, assets: [asset], revisions: [asset.id.raw: first], prune: true)
        let markdown = try XCTUnwrap(model.ownedMarkdownURL(accountID: account, assetID: asset.id.raw, slug: "review"))
        XCTAssertEqual(try String(contentsOf: markdown, encoding: .utf8), "first")

        var updated = try skillAsset(id: ModelTestIDs.skillAsset, slug: "review", head: ModelTestIDs.revision2)
        let blocked = try skillRevision(assetID: updated.id.raw, id: ModelTestIDs.revision2, text: "second", extraNil: true)
        await model.syncListed(accountID: account, assets: [updated], revisions: [updated.id.raw: blocked], prune: true)
        XCTAssertEqual(try String(contentsOf: markdown, encoding: .utf8), "first")
        XCTAssertEqual(model.checkoutRevision(accountID: account, assetID: asset.id.raw), ModelTestIDs.revision1)
        XCTAssertEqual(model.messages[asset.id.raw], "有文件没有内联内容，未覆盖上次检出。")

        updated = try skillAsset(id: ModelTestIDs.skillAsset, slug: "review", head: nil)
        await model.syncListed(accountID: account, assets: [updated], revisions: [:], prune: true)
        XCTAssertNil(model.ownedMarkdownURL(accountID: account, assetID: asset.id.raw, slug: "review"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: markdown.path))
    }

    func testPruneRemovesSkillsMissingFromACompleteAccountList() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("checkout-prune-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        let model = LocalSkillCheckoutModel(session: SessionModel(makeClient: { _ in FakeHub() }), home: home)
        let kept = try skillAsset(id: ModelTestIDs.skillAsset, slug: "kept", head: ModelTestIDs.revision1)
        let dropped = try skillAsset(id: ModelTestIDs.otherPromptAsset, slug: "dropped", head: ModelTestIDs.revision2)
        let revisions = [
            kept.id.raw: try skillRevision(assetID: kept.id.raw, id: ModelTestIDs.revision1, text: "keep"),
            dropped.id.raw: try skillRevision(assetID: dropped.id.raw, id: ModelTestIDs.revision2, text: "drop"),
        ]
        await model.syncListed(accountID: account, assets: [kept, dropped], revisions: revisions, prune: true)
        await model.syncListed(accountID: account, assets: [kept], revisions: [:], prune: true)
        XCTAssertNotNil(model.ownedMarkdownURL(accountID: account, assetID: kept.id.raw, slug: "kept"))
        XCTAssertNil(model.ownedMarkdownURL(accountID: account, assetID: dropped.id.raw, slug: "dropped"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".agent-hub/skills/\(account)/dropped").path))
    }
}

private func skillAsset(id: String, slug: String, head: String?) throws -> Asset {
    try modelDecode(Asset.self, [
        "id": id,
        "kind": "skill",
        "slug": slug,
        "title": slug,
        "description": NSNull(),
        "tags": ["skill"],
        "favorite": false,
        "headRevisionId": head ?? NSNull(),
        "source": NSNull(),
        "createdAt": ModelTestFixtures.timestamp,
        "updatedAt": ModelTestFixtures.timestamp,
    ])
}

private func skillRevision(assetID: String, id: String, text: String, extraNil: Bool = false, markdownPath: String = "SKILL.md") throws -> Revision {
    var files: [[String: Any]] = [[
        "relativePath": markdownPath,
        "byteLength": text.utf8.count,
        "digest": HubDigest.sha256Hex(Data(text.utf8)),
        "mediaType": "text/markdown",
        "executable": false,
        "text": text,
    ]]
    if extraNil {
        files.append([
            "relativePath": "assets/icon.bin",
            "byteLength": 4,
            "digest": String(repeating: "a", count: 64),
            "mediaType": "application/octet-stream",
            "executable": false,
            "text": NSNull(),
        ])
    }
    return try modelDecode(Revision.self, [
        "id": id,
        "assetId": assetID,
        "kind": "skill",
        "baseRevisionId": NSNull(),
        "contentDigest": ModelTestFixtures.digest,
        "sourceObjectKey": NSNull(),
        "manifest": [],
        "createdAt": ModelTestFixtures.timestamp,
        "content": [
            "kind": "skill",
            "description": "Imported",
            "requiredSemantics": [
                "invocation": "userOnly",
                "toolAuthorization": false,
                "subAgent": false,
                "dynamicPreprocess": false,
            ],
            "optionalExtensions": [],
            "files": files,
        ],
    ])
}
