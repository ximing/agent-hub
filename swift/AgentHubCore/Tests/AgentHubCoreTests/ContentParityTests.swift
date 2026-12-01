import AgentHubContract
@testable import AgentHubCore
import XCTest

final class ContentParityTests: XCTestCase {
    func testMetadataClearIsExplicitAndOmittedStaysOffTheRequest() throws {
        let cleared = try AssetMetadataChangeBuilder.request(AssetMetadataChange(
            clearDescription: true,
            clearTags: true,
            favorite: false,
            clearSource: true
        ))
        let data = try JSONEncoder().encode(cleared)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertTrue(object["description"] is NSNull)
        XCTAssertEqual(object["tags"] as? [String], [])
        XCTAssertEqual(object["favorite"] as? Bool, false)
        XCTAssertTrue(object["source"] is NSNull)
        XCTAssertNil(object["slug"])
        XCTAssertNil(object["title"])
        XCTAssertNil(object["content"])

        let unchanged = try AssetMetadataChangeBuilder.request(AssetMetadataChange(title: "Kept"))
        let kept = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(unchanged)) as? [String: Any])
        XCTAssertEqual(kept["title"] as? String, "Kept")
        XCTAssertNil(kept["description"])
        XCTAssertNil(kept["tags"])
        XCTAssertNil(kept["favorite"])
        XCTAssertNil(kept["source"])
        XCTAssertThrowsError(try AssetMetadataChangeBuilder.request(AssetMetadataChange(description: "x", clearDescription: true)))
    }

    func testPromptRenderIsLiteralAndDoesNotReturnAPartial() throws {
        let variables = [VariableDraft(name: "topic", value: "", required: true, detail: nil)]
        XCTAssertThrowsError(try ContentWorkflow.renderPrompt(body: "Review {{topic}}", variables: variables, assignments: [:])) { error in
            guard case ContentWorkflowError.missingVariables(let names) = error else {
                return XCTFail("expected missing variables")
            }
            XCTAssertEqual(names, ["topic"])
        }
        let rendered = try ContentWorkflow.renderPrompt(
            body: "Review {{topic}}",
            variables: variables,
            assignments: ["topic": "{{x}} $(whoami)"]
        )
        XCTAssertEqual(rendered, "Review {{x}} $(whoami)")
        XCTAssertFalse(rendered.contains("request"))
    }

    func testUnknownAndEmptySkillAreNotReadableBodies() throws {
        let unknown = try decode(Revision.self, revisionJSON(id: revision, asset: asset, kind: "widget", content: #"{"kind":"widget"}"#))
        XCTAssertNil(RevisionBody.readable(unknown.content))
        XCTAssertEqual(RevisionBody.kindLabel(unknown.content), "widget")

        let skill = try decode(Revision.self, revisionJSON(id: revision, asset: asset, kind: "skill", content: skillContent(text: nil)))
        XCTAssertNil(RevisionBody.readable(skill.content))

        let readable = try decode(Revision.self, revisionJSON(id: revision, asset: asset, kind: "skill", content: skillContent(text: "hello", extraNil: true)))
        let body = try XCTUnwrap(RevisionBody.readable(readable.content))
        XCTAssertEqual(body.omittedFileCount, 1)
        XCTAssertTrue(body.text.contains("hello"))
        XCTAssertFalse(body.text.isEmpty)
    }

    func testBoundedDiffPreservesCarriageReturnAndEmptyInput() {
        switch BoundedTextDiff.evaluate(old: "", new: "") {
        case .ready(let diff):
            XCTAssertTrue(diff.lines.isEmpty)
        default:
            XCTFail("empty diff should be ready")
        }
        switch BoundedTextDiff.evaluate(old: "alpha\r\nbeta\n", new: "alpha\nbeta\n") {
        case .ready(let diff):
            XCTAssertTrue(diff.hasChanges)
            XCTAssertTrue(diff.lines.contains { $0.text.unicodeScalars.contains { $0.value == 13 } })
        default:
            XCTFail("CRLF diff should be ready")
        }
        switch BoundedTextDiff.evaluate(old: "alpha", new: "alpha\n") {
        case .ready(let diff):
            XCTAssertTrue(diff.lines.contains { $0.hasNewline == false })
        default:
            XCTFail("trailing newline diff should be ready")
        }
    }

    func testGitHubComparisonAndSettingsDoNotStoreAToken() throws {
        let markdown = SkillPackageEditor.manualTemplate(slug: "review", description: "Review")
        let draft = SkillPackageDraft(suggestedSlug: "review", description: "Review", files: [
            SkillPackageFile(relativePath: "SKILL.md", text: markdown, mediaType: "text/markdown", executable: false),
        ])
        let content = try JSONDecoder().decode(SkillContent.self, from: JSONEncoder().encode(try SkillRevisionContent.json(from: draft)))
        XCTAssertTrue(GitHubSkillComparison.matches(draft: draft, existing: content))
        var changed = draft
        changed.files[0].text = "changed\n"
        XCTAssertFalse(GitHubSkillComparison.matches(draft: changed, existing: content))

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let file = root.appendingPathComponent("github-sync.json")
        try GitHubSyncSettingsStore.save(GitHubSyncSettings(enabled: true, intervalMinutes: 60), to: file)
        let loaded = try GitHubSyncSettingsStore.load(from: file)
        XCTAssertTrue(loaded.enabled)
        XCTAssertEqual(loaded.intervalMinutes, 60)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["enabled", "intervalMinutes", "schemaVersion"])
        let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        XCTAssertFalse(text.contains("token"))
        var raw = object
        raw["token"] = "secret"
        let polluted = root.appendingPathComponent("polluted.json")
        let data = try JSONSerialization.data(withJSONObject: raw)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try data.write(to: polluted)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: polluted.path)
        XCTAssertThrowsError(try GitHubSyncSettingsStore.load(from: polluted))
    }

    func testCheckoutPrunesOnlyAfterACompleteList() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = LocalSkillCheckoutStore(home: home)
        let hub = ScriptedHub()
        let kept = try skillAsset(id: asset, slug: "review", head: revision)
        let revisionBody = try decode(Revision.self, revisionJSON(id: revision, asset: asset, kind: "skill", content: skillContent(text: "KEEP-BYTES\n")))
        hub.pages = [try decode(AssetPage.self, #"{"items":[\#(assetObject(id: asset, slug: "review", head: revision))],"nextCursor":null}"#)]
        hub.revisions[revision] = revisionBody
        let wrote = try await CheckoutSyncService.syncAll(hub: hub, store: store, accountID: account, serviceURL: "http://hub.test")
        XCTAssertTrue(wrote.pruned)
        let markdown = try XCTUnwrap(store.record(accountID: account, assetID: asset)?.markdownURL)
        XCTAssertEqual(try String(contentsOf: markdown, encoding: .utf8), "KEEP-BYTES\n")

        hub.pages = [try decode(AssetPage.self, #"{"items":[],"nextCursor":"2"}"#)]
        hub.pageIndex = 0
        let stopped = try await CheckoutSyncService.syncAll(hub: hub, store: store, accountID: account, serviceURL: "http://hub.test")
        XCTAssertFalse(stopped.pruned)
        XCTAssertFalse(stopped.complete)
        XCTAssertEqual(try String(contentsOf: markdown, encoding: .utf8), "KEEP-BYTES\n")

        hub.pages = [try decode(AssetPage.self, #"{"items":[],"nextCursor":null}"#)]
        hub.pageIndex = 0
        let pruned = try await CheckoutSyncService.syncAll(hub: hub, store: store, accountID: account, serviceURL: "http://hub.test")
        XCTAssertTrue(pruned.pruned)
        XCTAssertNil(store.record(accountID: account, assetID: asset))
        _ = kept
    }
}

private final class ScriptedHub: ContentHub, @unchecked Sendable {
    var pages: [AssetPage] = []
    var pageIndex = 0
    var revisions: [String: Revision] = [:]
    var revisionPosts = 0

    func listAssets(_ query: AssetListQuery) async throws -> AssetPage {
        let page = pages[min(pageIndex, max(pages.count - 1, 0))]
        pageIndex += 1
        return page
    }

    func asset(id: String) async throws -> Asset { throw ContentWorkflowError.validation("unused") }
    func updateAsset(id: String, request: UpdateAssetRequest, idempotencyKey: String?) async throws -> Asset { throw ContentWorkflowError.validation("unused") }
    func createAsset(_ request: CreateAssetRequest, idempotencyKey: String?) async throws -> Asset { throw ContentWorkflowError.validation("unused") }
    func listRevisions(assetId: String, query: PageQuery) async throws -> RevisionPage { throw ContentWorkflowError.validation("unused") }
    func revision(assetId: String, revisionId: String) async throws -> Revision {
        guard let revision = revisions[revisionId] else { throw ContentWorkflowError.validation("missing revision") }
        return revision
    }
    func createRevision(assetId: String, request: CreateRevisionRequest, idempotencyKey: String?) async throws -> Revision {
        revisionPosts += 1
        throw ContentWorkflowError.validation("unused")
    }
    func me() async throws -> Me { throw ContentWorkflowError.validation("unused") }
}

private let account = "11111111-1111-4111-8111-111111111111"
private let asset = "24242424-2424-4242-8242-242424242424"
private let revision = "33333333-3333-4333-8333-333333333333"
private let digest = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
private let stamp = "2026-11-22T12:00:00.000Z"

private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(type, from: Data(json.utf8))
}

private func revisionJSON(id: String, asset: String, kind: String, content: String) -> String {
    """
    {"id":"\(id)","assetId":"\(asset)","kind":"\(kind)","baseRevisionId":null,"contentDigest":"\(digest)","sourceObjectKey":null,"manifest":[],"content":\(content),"createdAt":"\(stamp)"}
    """
}

private func skillContent(text: String?, extraNil: Bool = false) -> String {
    var files = [[
        "relativePath": "SKILL.md",
        "byteLength": text?.utf8.count ?? 0,
        "digest": digest,
        "mediaType": "text/markdown",
        "executable": false,
        "text": text ?? NSNull(),
    ] as [String: Any]]
    if extraNil {
        files.append([
            "relativePath": "assets/icon.bin",
            "byteLength": 4,
            "digest": digest,
            "mediaType": "application/octet-stream",
            "executable": false,
            "text": NSNull(),
        ])
    }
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

private func assetObject(id: String, slug: String, head: String?) -> String {
    """
    {"id":"\(id)","kind":"skill","slug":"\(slug)","title":"\(slug)","description":null,"tags":["skill"],"favorite":false,"headRevisionId":\(head.map { "\"\($0)\"" } ?? "null"),"source":null,"createdAt":"\(stamp)","updatedAt":"\(stamp)"}
    """
}

private func skillAsset(id: String, slug: String, head: String?) throws -> Asset {
    try decode(Asset.self, assetObject(id: id, slug: slug, head: head))
}
