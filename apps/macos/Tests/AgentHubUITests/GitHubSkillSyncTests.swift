import AgentHubContract
import AgentHubCore
@testable import AgentHubUI
import Foundation
import XCTest

private final class StubSkillImporter: SkillPackageImporting, @unchecked Sendable {
    var handler: ((String) async throws -> SkillPackageDraft)?

    func readLocalDirectory(url: URL) throws -> SkillPackageDraft {
        throw SkillIntakeError.transport("local read not stubbed")
    }

    func importGitHub(urlString: String) async throws -> SkillPackageDraft {
        guard let handler else { throw SkillIntakeError.transport("github import not stubbed") }
        return try await handler(urlString)
    }
}

@MainActor
final class GitHubSkillSyncTests: XCTestCase {
    private let assetID = "aaaaaaaa-1111-4111-8111-111111111111"
    private let headRevID = "bbbbbbbb-1111-4111-8111-111111111111"
    private let newRevID = "cccccccc-2222-4222-8222-222222222222"
    private let upstreamURL = "https://github.com/acme/agent-skills/tree/main/skills/review-helper"

    private func makeSignedInSession(fake: FakeHub) async throws -> SessionModel {
        let app = try await makeModelTestApp(fake: fake)
        return app.session
    }

    private func makeSkillAsset(
        id: String? = nil,
        slug: String = "review-helper",
        headRevisionId: String? = nil,
        source: [String: Any]? = nil
    ) throws -> Asset {
        try modelDecode(Asset.self, [
            "id": id ?? assetID,
            "kind": "skill",
            "slug": slug,
            "title": "Review Helper",
            "description": "Helps review PRs",
            "tags": [],
            "favorite": false,
            "headRevisionId": headRevisionId as Any? ?? NSNull(),
            "source": source as Any? ?? NSNull(),
            "createdAt": ModelTestFixtures.timestamp,
            "updatedAt": ModelTestFixtures.timestamp,
        ])
    }

    private func makeSkillRevision(
        id: String,
        assetId: String,
        baseRevisionId: String?,
        draft: SkillPackageDraft
    ) throws -> Revision {
        let contentJSON = try SkillRevisionContent.json(from: draft)
        let encodedContent = try JSONEncoder().encode(contentJSON)
        let contentObject = try JSONSerialization.jsonObject(with: encodedContent)
        let digest = HubDigest.sha256Hex(encodedContent)
        return try modelDecode(Revision.self, [
            "id": id,
            "assetId": assetId,
            "kind": "skill",
            "baseRevisionId": baseRevisionId as Any? ?? NSNull(),
            "contentDigest": digest,
            "sourceObjectKey": NSNull(),
            "manifest": [],
            "content": contentObject,
            "createdAt": ModelTestFixtures.timestamp,
        ])
    }

    private func makeDraft(slug: String = "review-helper", description: String = "Helps review PRs", body: String) -> SkillPackageDraft {
        let markdown = """
        ---
        name: \(slug)
        description: \(description)
        ---

        \(body)
        """
        let file = SkillPackageFile(
            relativePath: "SKILL.md",
            text: markdown,
            mediaType: "text/markdown",
            executable: false
        )
        return SkillPackageDraft(suggestedSlug: slug, description: description, files: [file])
    }

    func testSyncSkipsPublishingWhenGitHubFilesMatchServerHead() async throws {
        let fake = FakeHub()
        let session = try await makeSignedInSession(fake: fake)
        let draft = makeDraft(body: "Original instructions\n")
        let asset = try makeSkillAsset(
            headRevisionId: headRevID,
            source: ["name": "github", "externalId": upstreamURL]
        )
        let headRev = try makeSkillRevision(id: headRevID, assetId: assetID, baseRevisionId: nil, draft: draft)

        fake.listAssetsHandler = { _ in try ModelTestFixtures.assetPage(assets: [asset], nextCursor: nil) }
        fake.assetResults[assetID] = .success(asset)
        fake.revisionResults["\(assetID)/\(headRevID)"] = .success(headRev)

        var createCalled = false
        fake.createRevisionHandler = { _ in
            createCalled = true
            return headRev
        }

        let importer = StubSkillImporter()
        importer.handler = { url in
            XCTAssertEqual(url, self.upstreamURL)
            return draft
        }

        let suite = UserDefaults(suiteName: "GitHubSkillSyncTests-\(UUID().uuidString)")!
        let sync = GitHubSkillSyncModel(session: session, importer: importer, defaults: suite)
        await sync.syncAllTrackedSkills()

        XCTAssertFalse(createCalled, "Identical GitHub content must not publish a duplicate revision")
        if case .upToDate = sync.assetStates[assetID] {
            // expected
        } else {
            XCTFail("Expected .upToDate state, got \(String(describing: sync.assetStates[assetID]))")
        }
        XCTAssertTrue(sync.summaryStatus.contains("全部已是最新"))
    }

    func testActivityReportsRealGitHubStageAndClearsAfterCompletion() async throws {
        let fake = FakeHub()
        let session = try await makeSignedInSession(fake: fake)
        let draft = makeDraft(body: "Original instructions\n")
        let asset = try makeSkillAsset(
            headRevisionId: headRevID,
            source: ["name": "github", "externalId": upstreamURL]
        )
        let headRev = try makeSkillRevision(id: headRevID, assetId: assetID, baseRevisionId: nil, draft: draft)
        fake.assetResults[assetID] = .success(asset)
        fake.revisionResults["\(assetID)/\(headRevID)"] = .success(headRev)

        let entered = expectation(description: "GitHub import suspended")
        var response: CheckedContinuation<SkillPackageDraft, Error>?
        let importer = StubSkillImporter()
        importer.handler = { _ in
            try await withCheckedThrowingContinuation { continuation in
                response = continuation
                entered.fulfill()
            }
        }
        let suite = UserDefaults(suiteName: "GitHubSkillSyncTests-\(UUID().uuidString)")!
        let sync = GitHubSkillSyncModel(session: session, importer: importer, defaults: suite)
        let operation = Task { await sync.syncSkill(asset) }
        await fulfillment(of: [entered], timeout: 2)
        XCTAssertEqual(sync.activityStage, .downloading)
        XCTAssertTrue(sync.activityDetail.contains("GitHub"))
        XCTAssertEqual(sync.syncingAssetIDs, [assetID])

        response?.resume(returning: draft)
        _ = await operation.value
        XCTAssertTrue(sync.syncingAssetIDs.isEmpty)
        XCTAssertEqual(sync.activityDetail, "")
    }

    func testSyncPublishesNewRevisionWhenGitHubFilesChangeAndNotifiesCallback() async throws {
        let fake = FakeHub()
        let session = try await makeSignedInSession(fake: fake)
        let oldDraft = makeDraft(body: "Version 1 instructions\n")
        let newDraft = makeDraft(body: "Version 2 instructions with improvements\n")

        let asset = try makeSkillAsset(
            headRevisionId: headRevID,
            source: ["name": "github", "externalId": upstreamURL]
        )
        let headRev = try makeSkillRevision(id: headRevID, assetId: assetID, baseRevisionId: nil, draft: oldDraft)
        let createdRev = try makeSkillRevision(id: newRevID, assetId: assetID, baseRevisionId: headRevID, draft: newDraft)

        fake.listAssetsHandler = { _ in try ModelTestFixtures.assetPage(assets: [asset], nextCursor: nil) }
        fake.assetResults[assetID] = .success(asset)
        fake.revisionResults["\(assetID)/\(headRevID)"] = .success(headRev)

        var capturedBaseID: String?
        fake.createRevisionHandler = { request in
            capturedBaseID = request.baseRevisionId
            return createdRev
        }

        let importer = StubSkillImporter()
        importer.handler = { _ in newDraft }

        let suite = UserDefaults(suiteName: "GitHubSkillSyncTests-\(UUID().uuidString)")!
        let sync = GitHubSkillSyncModel(session: session, importer: importer, defaults: suite)
        var publishedRevisionID: String?
        sync.onRevisionPublished = { _, rev in
            publishedRevisionID = rev.id.raw
        }

        await sync.syncAllTrackedSkills()

        XCTAssertEqual(capturedBaseID, headRevID)
        XCTAssertEqual(publishedRevisionID, newRevID)
        if case let .updated(revID, _) = sync.assetStates[assetID] {
            XCTAssertEqual(revID, newRevID)
        } else {
            XCTFail("Expected .updated state, got \(String(describing: sync.assetStates[assetID]))")
        }
    }

    func testSyncHandles409ConflictWithoutRetryingBlindly() async throws {
        let fake = FakeHub()
        let session = try await makeSignedInSession(fake: fake)
        let oldDraft = makeDraft(body: "v1\n")
        let newDraft = makeDraft(body: "v2\n")

        let asset = try makeSkillAsset(
            headRevisionId: headRevID,
            source: ["name": "github", "externalId": upstreamURL]
        )
        let headRev = try makeSkillRevision(id: headRevID, assetId: assetID, baseRevisionId: nil, draft: oldDraft)

        fake.assetResults[assetID] = .success(asset)
        fake.revisionResults["\(assetID)/\(headRevID)"] = .success(headRev)

        var attempts = 0
        fake.createRevisionHandler = { _ in
            attempts += 1
            throw HubClientError.conflict(HubServerError(status: 409, code: "CONFLICT", message: "head changed", details: nil))
        }

        let importer = StubSkillImporter()
        importer.handler = { _ in newDraft }

        let suite = UserDefaults(suiteName: "GitHubSkillSyncTests-\(UUID().uuidString)")!
        let sync = GitHubSkillSyncModel(session: session, importer: importer, defaults: suite)
        let outcome = await sync.syncSkill(asset)

        XCTAssertEqual(attempts, 1)
        if case .conflict = outcome {
            // expected
        } else {
            XCTFail("Expected .conflict, got \(outcome)")
        }
    }

    func testSetUpstreamGitHubURLNormalizesAndPersistsViaUpdateAsset() async throws {
        let fake = FakeHub()
        let session = try await makeSignedInSession(fake: fake)
        let asset = try makeSkillAsset(headRevisionId: headRevID, source: nil)
        let updatedAsset = try makeSkillAsset(
            headRevisionId: headRevID,
            source: ["name": "github", "externalId": upstreamURL]
        )

        var sentPatch: UpdateAssetRequest?
        fake.updateAssetHandler = { request in
            sentPatch = request
            return updatedAsset
        }

        let suite = UserDefaults(suiteName: "GitHubSkillSyncTests-\(UUID().uuidString)")!
        let sync = GitHubSkillSyncModel(session: session, defaults: suite)
        // Passing a /blob/.../SKILL.md URL should normalize to canonical /tree/.../<dir>
        let result = try await sync.setUpstreamGitHubURL(
            "https://github.com/acme/agent-skills/blob/main/skills/review-helper/SKILL.md",
            for: asset
        )

        XCTAssertEqual(result.source?.name, "github")
        XCTAssertEqual(result.source?.externalId, upstreamURL)
        XCTAssertEqual(
            sentPatch?.source,
            .value(AssetSourceBody(name: "github", externalId: upstreamURL))
        )
    }

    func testEditorGitHubImportPersistsUpstreamSourceOnCreate() async throws {
        let fake = FakeHub()
        let session = try await makeSignedInSession(fake: fake)
        let draft = makeDraft(body: "Imported from GitHub\n")
        let importer = StubSkillImporter()
        importer.handler = { _ in draft }

        var capturedCreateRequest: CreateAssetRequest?
        let createdAsset = try makeSkillAsset(
            headRevisionId: nil,
            source: ["name": "github", "externalId": upstreamURL]
        )
        let createdRev = try makeSkillRevision(id: newRevID, assetId: assetID, baseRevisionId: nil, draft: draft)
        let reloadedAsset = try makeSkillAsset(
            headRevisionId: newRevID,
            source: ["name": "github", "externalId": upstreamURL]
        )

        fake.createAssetHandler = { request in
            capturedCreateRequest = request
            return createdAsset
        }
        fake.createRevisionHandler = { _ in createdRev }
        fake.assetResults[assetID] = .success(reloadedAsset)
        fake.revisionResults["\(assetID)/\(newRevID)"] = .success(createdRev)

        let editor = AssetEditorModel(session: session, skillImporter: importer)
        editor.beginNewDraft(kind: .skill)
        editor.title = "Review Helper"
        editor.githubSkillURL = "https://github.com/acme/agent-skills/blob/main/skills/review-helper/SKILL.md"
        await editor.importGitHubSkill()

        XCTAssertEqual(editor.importedGitHubSourceURL, upstreamURL)

        let saved = await editor.createAssetAndRevision()
        XCTAssertEqual(saved?.id.raw, newRevID)
        XCTAssertEqual(
            capturedCreateRequest?.source,
            AssetSourceBody(name: "github", externalId: upstreamURL)
        )
    }

    func testGitHubTokenMaskValidateAndPreview() throws {
        XCTAssertThrowsError(try GitHubTokenMask.validate("   "))
        XCTAssertThrowsError(try GitHubTokenMask.validate("ghp_abc\ndef"))
        XCTAssertThrowsError(try GitHubTokenMask.validate("ghp_with space"))

        let valid = try GitHubTokenMask.validate("  github_pat_11ABCDEF0123456789  ")
        XCTAssertEqual(valid, "github_pat_11ABCDEF0123456789")

        let preview = GitHubTokenMask.preview(for: valid)
        XCTAssertTrue(preview.hasPrefix("github_pat_"))
        XCTAssertTrue(preview.hasSuffix("6789"))
        XCTAssertFalse(preview.contains("ABCDEF"))
        XCTAssertEqual(GitHubTokenMask.preview(for: "short"), "••••")
    }

    func testGitHubSkillSyncModelSavesRefreshesAndClearsToken() async throws {
        let fake = FakeHub()
        let session = try await makeSignedInSession(fake: fake)
        let tokenStore = InMemoryGitHubTokenStore()
        let suite = UserDefaults(suiteName: "GitHubSkillSyncTests-\(UUID().uuidString)")!
        let sync = GitHubSkillSyncModel(session: session, tokenStore: tokenStore, defaults: suite)

        await sync.refreshTokenStatus()
        XCTAssertFalse(sync.hasGitHubToken)
        XCTAssertNil(sync.githubTokenPreview)

        let rejected = await sync.saveGitHubToken("   ")
        XCTAssertFalse(rejected)
        XCTAssertNotNil(sync.tokenErrorMessage)
        XCTAssertFalse(sync.hasGitHubToken)

        let saved = await sync.saveGitHubToken("ghp_1234567890abcdef")
        XCTAssertTrue(saved)
        XCTAssertTrue(sync.hasGitHubToken)
        XCTAssertEqual(sync.githubTokenPreview, "ghp_••••cdef")
        XCTAssertNil(sync.tokenErrorMessage)
        let storedValue = await tokenStore.readToken()
        XCTAssertEqual(storedValue, "ghp_1234567890abcdef")

        await sync.clearGitHubToken()
        XCTAssertFalse(sync.hasGitHubToken)
        XCTAssertNil(sync.githubTokenPreview)
        let clearedValue = await tokenStore.readToken()
        XCTAssertNil(clearedValue)
    }

    func testSyncReportsPrivateRepoHintOn404WithoutTokenAndAuthHintOn401() async throws {
        let fake = FakeHub()
        let session = try await makeSignedInSession(fake: fake)
        let asset = try makeSkillAsset(
            headRevisionId: nil,
            source: ["name": "github", "externalId": upstreamURL]
        )
        fake.assetResults[assetID] = .success(asset)

        let importer = StubSkillImporter()
        importer.handler = { _ in
            throw GitHubHTTPError(
                status: 404,
                message: "Not Found"
            )
        }

        let tokenStore = InMemoryGitHubTokenStore()
        let suite = UserDefaults(suiteName: "GitHubSkillSyncTests-\(UUID().uuidString)")!
        let sync = GitHubSkillSyncModel(session: session, importer: importer, tokenStore: tokenStore, defaults: suite)

        let outcome404 = await sync.syncSkill(asset)
        if case let .failed(message) = outcome404 {
            XCTAssertTrue(message.contains("私有仓库"), "Expected private repo hint, got: \(message)")
        } else {
            XCTFail("Expected .failed for 404, got \(outcome404)")
        }

        _ = await sync.saveGitHubToken("ghp_1234567890abcdef")
        importer.handler = { _ in
            throw GitHubHTTPError(
                status: 401,
                message: "Bad credentials"
            )
        }

        let outcome401 = await sync.syncSkill(asset)
        if case let .failed(message) = outcome401 {
            XCTAssertTrue(message.contains("鉴权失败"), "Expected auth failure hint, got: \(message)")
        } else {
            XCTFail("Expected .failed for 401, got \(outcome401)")
        }
    }
}
