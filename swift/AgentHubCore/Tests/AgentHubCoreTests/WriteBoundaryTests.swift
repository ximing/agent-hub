import AgentHubContract
@testable import AgentHubCore
import XCTest

/// Each authorization await sets cancellation inside that call and still returns true.
/// The synchronous gate is what stops the write. A later query also returns true, so another sample would write.
final class WriteBoundaryTests: XCTestCase {
    func testGitHubCancelInsideTheFirstQueryDoesNotReadTheAsset() async throws {
        let world = try githubWorld()
        let item = await GitHubSkillSyncService.syncAsset(assetID: asset, hub: world.hub, importer: world.importer,
            idempotencyKey: "gate", hasToken: false, shouldContinue: {
                world.cancel.cancel()
                return true
            }, writeGate: world.gate)
        XCTAssertEqual(world.hub.assetReads, 0)
        XCTAssertEqual(world.importer.imports, 0)
        XCTAssertEqual(world.hub.creates, 0)
        XCTAssertEqual(item.outcome, "canceled")
    }

    func testGitHubCancelInsideThePostHeadQueryDoesNotImport() async throws {
        let world = try githubWorld()
        let item = await GitHubSkillSyncService.syncAsset(assetID: asset, hub: world.hub, importer: world.importer,
            idempotencyKey: "gate", hasToken: false, shouldContinue: {
                if world.hub.assetReads > 0, world.importer.imports == 0 {
                    world.cancel.cancel()
                    return true
                }
                return true
            }, writeGate: world.gate)
        XCTAssertGreaterThan(world.hub.assetReads, 0)
        XCTAssertEqual(world.importer.imports, 0)
        XCTAssertEqual(world.hub.creates, 0)
        XCTAssertEqual(item.outcome, "canceled")
    }

    func testGitHubCancelInsideThePrePublishQueryDoesNotCreate() async throws {
        let world = try githubWorld()
        let item = await GitHubSkillSyncService.syncAsset(assetID: asset, hub: world.hub, importer: world.importer,
            idempotencyKey: "gate", hasToken: false, shouldContinue: {
                if world.importer.imports > 0 {
                    world.cancel.cancel()
                    return true
                }
                return true
            }, writeGate: world.gate)
        XCTAssertEqual(world.importer.imports, 1)
        XCTAssertEqual(world.hub.creates, 0)
        XCTAssertEqual(item.outcome, "canceled")
    }

    func testGitHubSyncAllCancelInsideTheAssetQueryDoesNotRead() async throws {
        let world = try githubWorld()
        let items = try await GitHubSkillSyncService.syncAll(hub: world.hub, importer: world.importer,
            idempotencyKey: "gate", hasToken: false, shouldContinue: {
                if world.hub.listings > 0, world.hub.assetReads == 0 {
                    world.cancel.cancel()
                    return true
                }
                return true
            }, writeGate: world.gate)
        XCTAssertGreaterThan(world.hub.listings, 0)
        XCTAssertEqual(world.hub.assetReads, 0)
        XCTAssertEqual(world.hub.creates, 0)
        XCTAssertEqual(items.last?.outcome, "canceled")
    }

    func testGitHubUpstreamCancelAfterTheAssetReadDoesNotPatch() async throws {
        let world = try githubWorld()
        let cancel = world.cancel
        world.hub.onAssetRead = { cancel.cancel() }
        do {
            _ = try await GitHubSkillSyncService.setUpstream(assetID: asset, rawURL: nil, hub: world.hub,
                idempotencyKey: "gate", writeGate: world.gate)
            XCTFail("the patch must not be treated as success")
        } catch is CancellationError {}
        XCTAssertEqual(world.hub.assetReads, 1)
        XCTAssertEqual(world.hub.updates, 0)
    }

    func testCheckoutCancelInsideTheFirstQueryDoesNotReadTheRevision() async throws {
        let world = try checkoutWorld(head: revision)
        let report = try await CheckoutSyncService.syncAll(hub: world.hub, store: world.store, accountID: account,
            serviceURL: "http://hub.test", shouldContinue: {
                world.cancel.cancel()
                return true
            }, writeGate: world.gate)
        XCTAssertEqual(world.hub.revisions, 0)
        XCTAssertEqual(world.store.applies, 0)
        XCTAssertEqual(world.store.prunes, 0)
        XCTAssertEqual(world.store.removes, 0)
        XCTAssertEqual(report.pruned, false)
    }

    func testCheckoutCancelInsideThePreApplyQueryDoesNotApply() async throws {
        let world = try checkoutWorld(head: revision)
        let report = try await CheckoutSyncService.syncAll(hub: world.hub, store: world.store, accountID: account,
            serviceURL: "http://hub.test", shouldContinue: {
                if world.hub.revisions > 0 {
                    world.cancel.cancel()
                    return true
                }
                return true
            }, writeGate: world.gate)
        XCTAssertGreaterThan(world.hub.revisions, 0)
        XCTAssertEqual(world.store.applies, 0)
        XCTAssertEqual(world.store.prunes, 0)
        XCTAssertEqual(report.pruned, false)
    }

    func testCheckoutCancelInsideThePrePruneQueryDoesNotPrune() async throws {
        let world = try checkoutWorld(head: revision)
        world.store.known = [extra]
        let report = try await CheckoutSyncService.syncAll(hub: world.hub, store: world.store, accountID: account,
            serviceURL: "http://hub.test", shouldContinue: {
                if world.store.applies > 0 {
                    world.cancel.cancel()
                    return true
                }
                return true
            }, writeGate: world.gate)
        XCTAssertGreaterThan(world.store.applies, 0)
        XCTAssertEqual(world.store.prunes, 0)
        XCTAssertTrue(world.store.known.contains(extra))
        XCTAssertEqual(report.pruned, false)
    }

    func testCheckoutCancelInsideTheNoHeadQueryDoesNotRemove() async throws {
        let world = try checkoutWorld(head: nil)
        _ = try await CheckoutSyncService.syncAsset(assetID: asset, hub: world.hub, store: world.store, accountID: account,
            serviceURL: "http://hub.test", shouldContinue: {
                world.cancel.cancel()
                return true
            }, writeGate: world.gate)
        XCTAssertEqual(world.store.removes, 0)
        XCTAssertEqual(world.store.applies, 0)
    }

    private func githubWorld() throws -> GitHubWorld {
        let raw = githubAssetJSON()
        let decoded = try JSONDecoder().decode(Asset.self, from: Data(raw.utf8))
        return GitHubWorld(hub: GateHub(asset: decoded, listed: raw), importer: GateImporter(), cancel: SyncCancellation())
    }

    private func checkoutWorld(head: String?) throws -> CheckoutWorld {
        let page = #"{"items":[\#(checkoutAssetJSON(head: head))],"nextCursor":null}"#
        let hub = CheckoutHub(page: try JSONDecoder().decode(AssetPage.self, from: Data(page.utf8)))
        if let head {
            let content = skillContent(text: "KEEP-BYTES\n")
            let revisionBody = revisionJSON(id: head, asset: asset, content: content)
            hub.revisionBody = try JSONDecoder().decode(Revision.self, from: Data(revisionBody.utf8))
        }
        return CheckoutWorld(hub: hub, store: CountingCheckout(), cancel: SyncCancellation())
    }

    private func githubAssetJSON() -> String {
        let source = #"{"name":"github","externalId":"https://github.com/acme/skills/tree/main/review"}"#
        return """
        {"id":"\(asset)","kind":"skill","slug":"review","title":"review","description":null,"tags":["skill"],"favorite":false,"headRevisionId":null,"source":\(source),"createdAt":"\(stamp)","updatedAt":"\(stamp)"}
        """
    }

    private func checkoutAssetJSON(head: String?) -> String {
        """
        {"id":"\(asset)","kind":"skill","slug":"review","title":"review","description":null,"tags":["skill"],"favorite":false,"headRevisionId":\(head.map { "\"\($0)\"" } ?? "null"),"source":null,"createdAt":"\(stamp)","updatedAt":"\(stamp)"}
        """
    }
}

private struct GitHubWorld {
    var hub: GateHub
    var importer: GateImporter
    var cancel: SyncCancellation
    var gate: @Sendable () -> Bool { { !cancel.isCancelled() } }
}

private struct CheckoutWorld {
    var hub: CheckoutHub
    var store: CountingCheckout
    var cancel: SyncCancellation
    var gate: @Sendable () -> Bool { { !cancel.isCancelled() } }
}

private final class GateHub: ContentHub, @unchecked Sendable {
    var assetReads = 0
    var listings = 0
    var creates = 0
    var updates = 0
    var onAssetRead: (@Sendable () -> Void)?
    let asset: Asset
    let listed: String
    init(asset: Asset, listed: String) {
        self.asset = asset
        self.listed = listed
    }
    func listAssets(_ query: AssetListQuery) async throws -> AssetPage {
        listings += 1
        let page = #"{"items":[\#(listed)],"nextCursor":null}"#
        return try JSONDecoder().decode(AssetPage.self, from: Data(page.utf8))
    }
    func asset(id: String) async throws -> Asset {
        assetReads += 1
        onAssetRead?()
        return asset
    }
    func updateAsset(id: String, request: UpdateAssetRequest, idempotencyKey: String?) async throws -> Asset {
        updates += 1
        return asset
    }
    func createAsset(_ request: CreateAssetRequest, idempotencyKey: String?) async throws -> Asset { throw CancellationError() }
    func listRevisions(assetId: String, query: PageQuery) async throws -> RevisionPage { throw CancellationError() }
    func revision(assetId: String, revisionId: String) async throws -> Revision { throw CancellationError() }
    func createRevision(assetId: String, request: CreateRevisionRequest, idempotencyKey: String?) async throws -> Revision {
        creates += 1
        throw CancellationError()
    }
    func me() async throws -> Me { throw CancellationError() }
}

private final class GateImporter: SkillPackageImporting, @unchecked Sendable {
    var imports = 0
    func readLocalDirectory(url: URL) throws -> SkillPackageDraft { throw CancellationError() }
    func importGitHub(urlString: String) async throws -> SkillPackageDraft {
        imports += 1
        let text = "---\nname: review\ndescription: Review helper\n---\nBody\n"
        return SkillPackageDraft(suggestedSlug: "review", description: "Review helper", files: [
            SkillPackageFile(relativePath: "SKILL.md", text: text, mediaType: "text/markdown", executable: false),
        ])
    }
}

private final class CheckoutHub: ContentHub, @unchecked Sendable {
    var revisions = 0
    let page: AssetPage
    var revisionBody: Revision?
    init(page: AssetPage) { self.page = page }
    func listAssets(_ query: AssetListQuery) async throws -> AssetPage { page }
    func asset(id: String) async throws -> Asset {
        guard let asset = page.items.first else { throw CancellationError() }
        return asset
    }
    func updateAsset(id: String, request: UpdateAssetRequest, idempotencyKey: String?) async throws -> Asset { throw CancellationError() }
    func createAsset(_ request: CreateAssetRequest, idempotencyKey: String?) async throws -> Asset { throw CancellationError() }
    func listRevisions(assetId: String, query: PageQuery) async throws -> RevisionPage { throw CancellationError() }
    func revision(assetId: String, revisionId: String) async throws -> Revision {
        revisions += 1
        guard let revisionBody else { throw CancellationError() }
        return revisionBody
    }
    func createRevision(assetId: String, request: CreateRevisionRequest, idempotencyKey: String?) async throws -> Revision { throw CancellationError() }
    func me() async throws -> Me { throw CancellationError() }
}

private final class CountingCheckout: SkillCheckoutWriting, @unchecked Sendable {
    var applies = 0
    var removes = 0
    var prunes = 0
    var known = Set<String>()
    func apply(accountID: String, assetID: String, slug: String, revisionID: String, files: [LocalSkillCheckoutFile], serviceURL: String?) throws -> URL {
        applies += 1
        known.insert(assetID)
        return URL(fileURLWithPath: "/tmp/agent-hub-write-gate/\(assetID)")
    }
    func remove(accountID: String, assetIDs: Set<String>) {
        removes += 1
        known.subtract(assetIDs)
    }
    func prune(accountID: String, keeping: Set<String>) {
        prunes += 1
        known.formIntersection(keeping)
    }
}

private let account = "11111111-1111-4111-8111-111111111111"
private let asset = "24242424-2424-4242-8242-242424242424"
private let revision = "33333333-3333-4333-8333-333333333333"
private let extra = "55555555-5555-4555-8555-555555555555"
private let digest = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
private let stamp = "2026-11-22T12:00:00.000Z"

private func revisionJSON(id: String, asset: String, content: String) -> String {
    """
    {"id":"\(id)","assetId":"\(asset)","kind":"skill","baseRevisionId":null,"contentDigest":"\(digest)","sourceObjectKey":null,"manifest":[],"content":\(content),"createdAt":"\(stamp)"}
    """
}

private func skillContent(text: String) -> String {
    let files: [[String: Any]] = [[
        "relativePath": "SKILL.md",
        "byteLength": text.utf8.count,
        "digest": digest,
        "mediaType": "text/markdown",
        "executable": false,
        "text": text,
    ]]
    let data = try! JSONSerialization.data(withJSONObject: [
        "kind": "skill",
        "description": "Review",
        "requiredSemantics": [
            "invocation": "userOnly",
            "toolAuthorization": false,
            "subAgent": false,
            "dynamicPreprocess": false,
        ],
        "optionalExtensions": [],
        "files": files,
    ])
    return String(decoding: data, as: UTF8.self)
}
