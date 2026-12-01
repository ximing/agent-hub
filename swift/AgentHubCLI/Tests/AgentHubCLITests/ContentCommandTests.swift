import AgentHubContract
import AgentHubCore
@testable import AgentHubCLICore
import XCTest

final class ContentCommandTests: XCTestCase {
    private var home: URL!
    private var world: ContentWorld!
    private var tokens: InMemoryGitHubTokenStore!
    private var importer: FixtureImporter!
    private var runtime: CLIRuntime!
    private var session: URLSession!

    override func setUp() async throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("ah-cli-content-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        world = ContentWorld()
        tokens = InMemoryGitHubTokenStore()
        importer = FixtureImporter(draft: try skillDraft())
        runtime = CLIRuntime.isolated(home: home, githubTokens: tokens, skillImporter: importer)
        session = HubAPIClient.ephemeralSession(protocolClasses: [ContentHTTP.self])
        ContentHTTP.install(world)
    }

    override func tearDown() {
        ContentHTTP.install(nil)
        try? FileManager.default.removeItem(at: home)
    }

    func testSearchSendsOnlyKindQueryAndCursor() async throws {
        world.assetsPage = #"{"items":[],"nextCursor":null}"#
        let result = await run(["assets", "search", "--kind", "prompt", "--q", "review", "--cursor", "2", "--tag", "hidden", "--favorite", "--json"])
        XCTAssertEqual(result.code, 0)
        let request = try XCTUnwrap(world.posts.last)
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.path, "/api/v1/assets")
        XCTAssertEqual(request.query["kind"], "prompt")
        XCTAssertEqual(request.query["q"], "review")
        XCTAssertEqual(request.query["cursor"], "2")
        XCTAssertNil(request.query["tag"])
        XCTAssertNil(request.query["favorite"])
    }

    func testIncludeHeadRequiresMatchingAssetAndRevision() async throws {
        world.currentAsset = assetJSON(id: asset, kind: "prompt", head: revision)
        world.revisions[revision] = revisionJSON(id: revision, asset: asset, kind: "prompt", content: promptContent(body: "SECRET-BODY-VALUE"))
        let matched = await run(["assets", "get", "--id", asset, "--include-head", "--json"])
        XCTAssertEqual(matched.code, 0, matched.stdout)
        XCTAssertTrue(matched.stdout.contains("SECRET-BODY-VALUE"))
        XCTAssertEqual(world.posts.map(\.path), ["/api/v1/assets/\(asset)", "/api/v1/assets/\(asset)/revisions/\(revision)"])

        world.posts.removeAll()
        world.revisions[revision] = revisionJSON(id: otherRevision, asset: asset, kind: "prompt", content: promptContent(body: "SECRET-BODY-VALUE"))
        let mismatched = await run(["assets", "get", "--id", asset, "--include-head", "--json"])
        XCTAssertEqual(mismatched.code, 2)
        XCTAssertFalse(mismatched.stdout.contains("SECRET-BODY-VALUE"))
        XCTAssertFalse(mismatched.stderr.contains("SECRET-BODY-VALUE"))

        world.revisions[revision] = revisionJSON(id: revision, asset: asset, kind: "widget", content: #"{"kind":"widget"}"#)
        world.currentAsset = assetJSON(id: asset, kind: "widget", head: revision)
        let unknown = await run(["assets", "get", "--id", asset, "--include-head", "--json"])
        XCTAssertEqual(unknown.code, 7)
        XCTAssertTrue(unknown.stdout.contains("UNSUPPORTED"))
        XCTAssertFalse(unknown.stdout.contains("\"text\""))
    }

    func testUpdateClearDoesNotRewriteContent() async throws {
        world.currentAsset = assetJSON(id: asset, kind: "prompt", head: revision)
        let result = await run([
            "assets", "update", "--id", asset, "--clear-description", "--clear-tags", "--unfavorite", "--clear-source", "--json",
        ])
        XCTAssertEqual(result.code, 0, result.stdout)
        let patch = try XCTUnwrap(world.posts.first { $0.method == "PATCH" })
        XCTAssertEqual(patch.path, "/api/v1/assets/\(asset)")
        XCTAssertTrue(patch.body?["description"] is NSNull)
        XCTAssertEqual(patch.body?["tags"] as? [String], [])
        XCTAssertEqual(patch.body?["favorite"] as? Bool, false)
        XCTAssertTrue(patch.body?["source"] is NSNull)
        XCTAssertNil(patch.body?["slug"])
        XCTAssertNil(patch.body?["title"])
        XCTAssertNil(patch.body?["content"])
        XCTAssertTrue(world.posts.filter { $0.path.contains("/revisions") }.isEmpty)
    }

    func testCreatePublishesFourKindsAndKeepsTheAssetWhenRevisionConflicts() async throws {
        let cases = [
            ("command", commandContent),
            ("prompt", promptContent(body: "Review {{topic}}")),
            ("rule", ruleContent),
            ("skill", skillDocument(text: "hello\n", executable: true)),
        ]
        for (kind, content) in cases {
            world.posts.removeAll()
            world.revisionStatus = 200
            let file = try write("\(kind).json", content)
            let result = await run([
                "assets", "create", "--kind", kind, "--slug", "review", "--title", "Review", "--content-file", file.path, "--json",
            ])
            XCTAssertEqual(result.code, 0, "\(kind) \(result.stdout) \(result.stderr)")
            let created = try XCTUnwrap(world.posts.first { $0.method == "POST" && $0.path == "/api/v1/assets" })
            let published = world.posts.filter { $0.method == "POST" && $0.path.contains("/revisions") }
            XCTAssertEqual(published.count, 1)
            XCTAssertEqual(created.body?["kind"] as? String, kind)
            let sent = try XCTUnwrap(published[0].body?["content"] as? [String: Any])
            XCTAssertEqual(sent["kind"] as? String, kind)
        }

        world.posts.removeAll()
        world.revisionStatus = 409
        let file = try write("conflict.json", promptContent(body: "Review {{topic}}"))
        let failed = await run([
            "assets", "create", "--kind", "prompt", "--slug", "review", "--title", "Review", "--content-file", file.path, "--json",
        ])
        XCTAssertEqual(failed.code, 4, failed.stdout)
        XCTAssertEqual(world.posts.filter { $0.method == "POST" && $0.path == "/api/v1/assets" }.count, 1)
        let details = try errorDetails(failed)
        XCTAssertEqual(details["assetId"] as? String, asset)
        XCTAssertEqual(details["assetCreated"] as? Bool, true)
        XCTAssertEqual(details["revisionPublished"] as? Bool, false)
        XCTAssertTrue((details["retry"] as? String)?.contains("revisions create") == true)

        world.posts.removeAll()
        world.revisionStatus = 409
        world.currentAsset = assetJSON(id: asset, kind: "prompt", head: otherRevision)
        let retry = await run([
            "revisions", "create", "--asset-id", asset, "--content-file", file.path, "--base-revision", revision, "--json",
        ])
        XCTAssertEqual(retry.code, 4, retry.stdout)
        XCTAssertTrue(world.posts.filter { $0.method == "POST" && $0.path == "/api/v1/assets" }.isEmpty)
        let revisionPost = try XCTUnwrap(world.posts.filter { $0.method == "POST" && $0.path.contains("/revisions") }.only)
        XCTAssertEqual(revisionPost.body?["baseRevisionId"] as? String, revision)
    }

    func testUnknownContentIsRejectedAndHistoryKeepsItsBase() async throws {
        world.posts.removeAll()
        let unknown = try write("unknown.json", #"{"kind":"widget"}"#)
        let rejected = await run([
            "assets", "create", "--kind", "prompt", "--slug", "review", "--title", "Review", "--content-file", unknown.path, "--json",
        ])
        XCTAssertNotEqual(rejected.code, 0)
        XCTAssertTrue(world.posts.isEmpty)

        world.currentAsset = assetJSON(id: asset, kind: "command", head: otherRevision)
        world.revisions[revision] = revisionJSON(id: revision, asset: asset, kind: "command", content: commandContent.replacingOccurrences(of: "Review the selected change.", with: "HISTORICAL-BODY"))
        world.revisionStatus = 200
        let copied = await run([
            "revisions", "create", "--asset-id", asset, "--from-revision", revision, "--base-revision", revision, "--json",
        ])
        XCTAssertEqual(copied.code, 0, copied.stdout)
        let post = try XCTUnwrap(world.posts.filter { $0.method == "POST" }.only)
        XCTAssertEqual(post.body?["baseRevisionId"] as? String, revision)
        let content = try XCTUnwrap(post.body?["content"] as? [String: Any])
        XCTAssertEqual(content["body"] as? String, "HISTORICAL-BODY")
        XCTAssertFalse(world.posts.contains { $0.method == "PATCH" })
    }

    func testRevisionListIsOnePageAndDiffPreservesCarriageReturn() async throws {
        let foreign = revisionJSON(id: otherRevision, asset: otherAsset, kind: "prompt", content: promptContent(body: "foreign"))
        world.revisionList = #"{"items":[\#(revisionJSON(id: revision, asset: asset, kind: "prompt", content: promptContent(body: "one"))),\#(foreign)],"nextCursor":"2"}"#
        let mixed = await run(["revisions", "list", "--asset-id", asset, "--cursor", "2", "--limit", "20", "--json"])
        XCTAssertEqual(mixed.code, 2)
        XCTAssertEqual(world.posts.filter { $0.path.contains("/revisions") }.count, 1)
        XCTAssertEqual(world.posts.last?.query["cursor"], "2")
        XCTAssertEqual(world.posts.last?.query["limit"], "20")

        world.posts.removeAll()
        world.revisionList = #"{"items":[\#(revisionJSON(id: revision, asset: asset, kind: "prompt", content: promptContent(body: "one")))],"nextCursor":"2"}"#
        let page = await run(["revisions", "list", "--asset-id", asset, "--json"])
        XCTAssertEqual(page.code, 0, page.stdout)
        XCTAssertEqual(world.posts.filter { $0.path.contains("/revisions") }.count, 1)
        XCTAssertTrue(page.stdout.contains("\"nextCursor\" : \"2\""))

        world.revisions[revision] = revisionJSON(id: revision, asset: asset, kind: "command", content: commandContent.replacingOccurrences(of: "Review the selected change.", with: "alpha\\r\\nbeta\\n"))
        world.revisions[otherRevision] = revisionJSON(id: otherRevision, asset: asset, kind: "command", content: commandContent.replacingOccurrences(of: "Review the selected change.", with: "alpha\\nbeta"))
        let diff = await run(["revisions", "diff", "--asset-id", asset, "--from", revision, "--to", otherRevision, "--json"])
        XCTAssertEqual(diff.code, 0, diff.stdout)
        XCTAssertTrue(diff.stdout.contains("\\r"))
        let data = try envelopeData(diff)
        let lines = try XCTUnwrap(data["lines"] as? [[String: Any]])
        XCTAssertTrue(lines.contains { ($0["hasNewline"] as? Bool) == false })

        world.revisions[revision] = revisionJSON(id: revision, asset: asset, kind: "widget", content: #"{"kind":"widget"}"#)
        world.revisions[otherRevision] = revisionJSON(id: otherRevision, asset: asset, kind: "widget", content: #"{"kind":"widget"}"#)
        let unreadable = await run(["revisions", "diff", "--asset-id", asset, "--from", revision, "--to", otherRevision, "--json"])
        XCTAssertEqual(unreadable.code, 7)
        XCTAssertFalse(unreadable.stdout.contains("\"additions\""))
    }

    func testRevisionIdentityRejectsADifferentRevisionOrAsset() async throws {
        world.currentAsset = assetJSON(id: asset, kind: "command", head: otherRevision)
        world.revisions[revision] = revisionJSON(id: otherRevision, asset: asset, kind: "command", content: commandContent.replacingOccurrences(of: "Review the selected change.", with: "NOT-THIS-VERSION"))
        let output = home.appendingPathComponent("wrong.json")
        let copied = await run([
            "revisions", "create", "--asset-id", asset, "--from-revision", revision, "--base-revision", otherRevision, "--json",
        ])
        XCTAssertEqual(copied.code, 2, copied.stdout + copied.stderr)
        XCTAssertFalse(world.posts.contains { $0.method == "POST" })
        XCTAssertFalse(copied.stdout.contains("NOT-THIS-VERSION"))
        XCTAssertFalse(copied.stderr.contains("NOT-THIS-VERSION"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))

        let exported = await run(["revisions", "get", "--asset-id", asset, "--revision-id", revision, "--output", output.path, "--json"])
        XCTAssertEqual(exported.code, 2, exported.stdout + exported.stderr)
        XCTAssertFalse(exported.stdout.contains("NOT-THIS-VERSION"))
        XCTAssertFalse(exported.stderr.contains("NOT-THIS-VERSION"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))

        world.revisions[revision] = revisionJSON(id: otherRevision, asset: asset, kind: "command", content: commandContent.replacingOccurrences(of: "Review the selected change.", with: "WRONG-VERSION"))
        world.revisions[otherRevision] = revisionJSON(id: otherRevision, asset: asset, kind: "command", content: commandContent)
        let diff = await run(["revisions", "diff", "--asset-id", asset, "--from", revision, "--to", otherRevision, "--json"])
        XCTAssertEqual(diff.code, 2, diff.stdout + diff.stderr)
        XCTAssertFalse(diff.stdout.contains("WRONG-VERSION"))
        XCTAssertFalse(diff.stderr.contains("WRONG-VERSION"))
        XCTAssertFalse(diff.stdout.contains("\"additions\""))

        world.posts.removeAll()
        world.createdRevisionBody = revisionJSON(id: otherRevision, asset: otherAsset, kind: "prompt", content: promptContent(body: "FOREIGN-REVISION-BODY"))
        let file = try write("foreign.json", promptContent(body: "Review {{topic}}"))
        let foreign = await run([
            "assets", "create", "--kind", "prompt", "--slug", "review", "--title", "Review", "--content-file", file.path, "--json",
        ])
        XCTAssertNotEqual(foreign.code, 0, foreign.stdout + foreign.stderr)
        XCTAssertFalse(foreign.stdout.contains("FOREIGN-REVISION-BODY"))
        XCTAssertFalse(foreign.stderr.contains("FOREIGN-REVISION-BODY"))
        XCTAssertFalse(foreign.stdout.contains(otherAsset))
        let details = try errorDetails(foreign)
        XCTAssertEqual(details["revisionPublished"] as? Bool, false)

        world.posts.removeAll()
        world.currentAsset = assetJSON(id: asset, kind: "prompt", head: otherRevision)
        world.createdRevisionBody = revisionJSON(id: revision, asset: asset, kind: "prompt", content: promptContent(body: "ECHO-OLD-REVISION"))
        let echoed = await run([
            "revisions", "create", "--asset-id", asset, "--content-file", file.path, "--base-revision", revision, "--json",
        ])
        XCTAssertEqual(echoed.code, 2, echoed.stdout + echoed.stderr)
        XCTAssertFalse(echoed.stdout.contains("ECHO-OLD-REVISION"))
        XCTAssertFalse(echoed.stderr.contains("ECHO-OLD-REVISION"))
        XCTAssertFalse(echoed.stdout.contains("revision published"))
        XCTAssertEqual(world.posts.filter { $0.method == "POST" && $0.path.contains("/revisions") }.count, 1)
    }

    func testRevisionOutputExportsTheDocumentAndRefusesUnknownOrSymlinks() async throws {
        world.currentAsset = assetJSON(id: asset, kind: "prompt", head: revision)
        world.revisions[revision] = revisionJSON(id: revision, asset: asset, kind: "prompt", content: promptContent(body: "Review {{topic}}"))
        let output = home.appendingPathComponent("out.json")
        let exported = await run(["revisions", "get", "--asset-id", asset, "--revision-id", revision, "--output", output.path, "--json"])
        XCTAssertEqual(exported.code, 0, exported.stdout)
        let written = try String(contentsOf: output, encoding: .utf8)
        XCTAssertTrue(written.contains("Review {{topic}}"))
        XCTAssertFalse(exported.stdout.contains("Review {{topic}}"))

        let again = await run(["revisions", "get", "--asset-id", asset, "--revision-id", revision, "--output", output.path, "--json"])
        XCTAssertEqual(again.code, 2)
        XCTAssertEqual(try String(contentsOf: output, encoding: .utf8), written)

        let target = home.appendingPathComponent("target.txt")
        try Data("keep".utf8).write(to: target)
        let link = home.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let refused = await run(["revisions", "get", "--asset-id", asset, "--revision-id", revision, "--output", link.path, "--overwrite", "--json"])
        XCTAssertNotEqual(refused.code, 0)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "keep")

        world.revisions[revision] = revisionJSON(id: revision, asset: asset, kind: "widget", content: #"{"kind":"widget"}"#)
        world.currentAsset = assetJSON(id: asset, kind: "widget", head: revision)
        let missing = home.appendingPathComponent("unknown.json")
        let unknown = await run(["revisions", "get", "--asset-id", asset, "--revision-id", revision, "--output", missing.path, "--json"])
        XCTAssertEqual(unknown.code, 7)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
    }

    func testPromptRenderIsLiteralAndDoesNotModifyTheAsset() async throws {
        let file = try write("prompt.json", promptContent(body: "SENTINEL {{topic}}"))
        let missing = await run(["prompts", "render", "--content-file", file.path, "--request-id", "request-marker"])
        XCTAssertEqual(missing.code, 2)
        XCTAssertEqual(missing.stdout, "")
        XCTAssertTrue(missing.stderr.contains("topic"))
        XCTAssertFalse(missing.stderr.contains("SENTINEL"))
        XCTAssertFalse(missing.stdout.contains("request-marker"))
        XCTAssertTrue(missing.stderr.contains("requestId: request-marker"))
        XCTAssertTrue(world.posts.isEmpty)

        let rendered = await run([
            "prompts", "render", "--content-file", file.path, "--var", "topic={{x}} $(whoami)", "--raw", "--request-id", "request-marker",
        ])
        XCTAssertEqual(rendered.code, 0)
        XCTAssertEqual(rendered.stdout, "SENTINEL {{x}} $(whoami)")
        XCTAssertFalse(rendered.stdout.contains("request-marker"))
        XCTAssertTrue(world.posts.isEmpty)

        let both = await run(["prompts", "render", "--content-file", file.path, "--var", "topic=x", "--raw", "--json"])
        XCTAssertEqual(both.code, 2)

        world.currentAsset = assetJSON(id: asset, kind: "prompt", head: revision)
        world.revisions[revision] = revisionJSON(id: revision, asset: asset, kind: "prompt", content: promptContent(body: "Review {{topic}}"))
        let remote = await run(["prompts", "render", "--asset-id", asset, "--var", "topic=ships", "--json"])
        XCTAssertEqual(remote.code, 0, remote.stdout)
        XCTAssertTrue(remote.stdout.contains("Review ships"))
        XCTAssertTrue(world.posts.allSatisfy { $0.method == "GET" })
    }

    func testImportSkillPreservesExecutableBytesAndCanRetryTheRevision() async throws {
        let directory = home.appendingPathComponent("review", isDirectory: true)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("scripts"), withIntermediateDirectories: true)
        let markdown = SkillPackageEditor.manualTemplate(slug: "review", description: "Review the change")
        try Data(markdown.utf8).write(to: directory.appendingPathComponent("SKILL.md"))
        let script = directory.appendingPathComponent("scripts/run.sh")
        try Data("echo hi\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        world.revisionStatus = 409
        let failed = await run(["import", "skill", "--directory", directory.path, "--slug", "review", "--title", "Review", "--json"])
        XCTAssertEqual(failed.code, 4, failed.stdout)
        XCTAssertEqual(world.posts.filter { $0.method == "POST" && $0.path == "/api/v1/assets" }.count, 1)
        let revisionPost = try XCTUnwrap(world.posts.filter { $0.method == "POST" && $0.path.contains("/revisions") }.only)
        let files = try XCTUnwrap((revisionPost.body?["content"] as? [String: Any])?["files"] as? [[String: Any]])
        let executable = try XCTUnwrap(files.first { $0["relativePath"] as? String == "scripts/run.sh" })
        XCTAssertEqual(executable["executable"] as? Bool, true)
        XCTAssertEqual(executable["text"] as? String, "echo hi\n")
        let details = try errorDetails(failed)
        XCTAssertEqual(details["assetCreated"] as? Bool, true)
        XCTAssertEqual(details["revisionPublished"] as? Bool, false)
    }

    func testGitHubImportPublishesAndLinkDoesNot() async throws {
        let imported = await run(["import", "github", "--url", "https://github.com/acme/skills/blob/main/review/SKILL.md", "--slug", "review", "--json"])
        XCTAssertEqual(imported.code, 0, imported.stdout)
        let created = try XCTUnwrap(world.posts.first { $0.method == "POST" && $0.path == "/api/v1/assets" })
        let source = try XCTUnwrap(created.body?["source"] as? [String: Any])
        XCTAssertEqual(source["name"] as? String, "github")
        XCTAssertEqual(source["externalId"] as? String, "https://github.com/acme/skills/tree/main/review")
        XCTAssertEqual(world.posts.filter { $0.method == "POST" && $0.path.contains("/revisions") }.count, 1)

        world.posts.removeAll()
        world.currentAsset = assetJSON(id: asset, kind: "skill", head: revision, source: #"{"name":"github","externalId":"https://github.com/acme/skills/tree/main/review"}"#)
        let linked = await run(["github", "link", "--asset-id", asset, "--url", "https://github.com/acme/skills/tree/main/review", "--json"])
        XCTAssertEqual(linked.code, 0, linked.stdout)
        XCTAssertTrue(linked.stdout.contains("\"revisionPublished\" : false"))
        XCTAssertTrue(world.posts.filter { $0.method == "POST" }.isEmpty)
        XCTAssertEqual(world.posts.filter { $0.method == "PATCH" }.count, 1)

        world.posts.removeAll()
        let unlinked = await run(["github", "unlink", "--asset-id", asset, "--json"])
        XCTAssertEqual(unlinked.code, 0, unlinked.stdout)
        let patch = try XCTUnwrap(world.posts.filter { $0.method == "PATCH" }.only)
        XCTAssertTrue(patch.body?["source"] is NSNull)
        XCTAssertTrue(world.posts.filter { $0.method == "POST" }.isEmpty)
    }

    func testGitHubTokenStaysOutOfArgumentsAndUsesTheCLINamespace() async throws {
        let secret = "github_pat_secretvalue1234"
        let leaked = await run(["github", "token-set", secret])
        XCTAssertEqual(leaked.code, 2)
        XCTAssertFalse(leaked.stdout.contains("secretvalue"))
        XCTAssertFalse(leaked.stderr.contains("secretvalue"))

        runtime = CLIRuntime.isolated(home: home, readPasswordLine: { secret }, githubTokens: tokens, skillImporter: importer)
        let saved = await run(["github", "token-set", "--json"])
        XCTAssertEqual(saved.code, 0, saved.stdout)
        XCTAssertFalse(saved.stdout.contains("secretvalue"))
        XCTAssertEqual(world.posts.count, 0)
        let status = await run(["github", "token-status"])
        XCTAssertEqual(status.code, 0, status.stdout)
        XCTAssertTrue(status.stdout.contains("namespace: \(CLIKeychainNamespace.github)"))
        XCTAssertTrue(status.stdout.contains("sharesHubLoginWithApp: false"))
        XCTAssertTrue(status.stdout.contains("github_pat_••••1234"))
        XCTAssertFalse(status.stdout.contains("secretvalue"))
        XCTAssertFalse(status.stdout.contains(CLIKeychainNamespace.appGitHubService(bundleIdentifier: "com.ximing.agenthub")))
        let cleared = await run(["github", "token-clear"])
        XCTAssertEqual(cleared.code, 0)
        XCTAssertFalse(cleared.stdout.contains("secretvalue"))

        let notFound = GitHubHTTPError(status: 404, message: secret)
        importer.error = notFound
        world.currentAsset = githubAsset()
        let missing = await run(["github", "sync", "--asset-id", asset])
        XCTAssertEqual(missing.code, 2)
        XCTAssertTrue(missing.stderr.contains("404"))
        XCTAssertTrue(missing.stderr.contains("github token-set"))
        XCTAssertFalse(missing.stderr.contains("secretvalue"))

        importer.error = GitHubHTTPError(status: 403, message: secret, rateLimitRemaining: "0")
        let limited = await run(["github", "sync", "--asset-id", asset])
        XCTAssertEqual(limited.code, 6)
        XCTAssertTrue(limited.stderr.contains("rate limit"))
        XCTAssertTrue(limited.stderr.contains("403"))
        XCTAssertFalse(limited.stderr.contains("secretvalue"))

        importer.error = GitHubHTTPError(status: 401, message: secret)
        let rejected = await run(["github", "sync", "--asset-id", asset])
        XCTAssertEqual(rejected.code, 8)
        XCTAssertTrue(rejected.stderr.contains("401"))
        XCTAssertFalse(rejected.stderr.contains("secretvalue"))
    }

    func testGitHubSyncSkipsUnchangedContentAndDoesNotRetryConflict() async throws {
        importer.error = nil
        let content = try JSONEncoder().encode(SkillRevisionContent.json(from: importer.draft))
        world.currentAsset = githubAsset()
        world.revisions[revision] = revisionJSON(id: revision, asset: asset, kind: "skill", content: String(decoding: content, as: UTF8.self))
        let same = await run(["github", "sync", "--asset-id", asset, "--json"])
        XCTAssertEqual(same.code, 0, same.stdout)
        XCTAssertTrue(same.stdout.contains("upToDate"))
        XCTAssertTrue(world.posts.filter { $0.method == "POST" }.isEmpty)

        var changed = importer.draft
        changed.files[0].text += "\nExtra line.\n"
        importer.draft = changed
        world.posts.removeAll()
        world.revisionStatus = 409
        let conflict = await run(["github", "sync", "--asset-id", asset, "--json"])
        XCTAssertEqual(conflict.code, 4, conflict.stdout)
        XCTAssertEqual(world.posts.filter { $0.method == "POST" && $0.path.contains("/revisions") }.count, 1)
        XCTAssertTrue(conflict.stdout.contains("did not overwrite"))

        let watched = await run(["github", "sync", "--asset-id", asset, "--watch"])
        XCTAssertEqual(watched.code, 2)
        let settings = await run(["github", "settings", "--enabled", "true", "--interval", "30", "--json"])
        XCTAssertEqual(settings.code, 0, settings.stdout)
        let file = runtime.paths.githubSyncSettingsFile
        let stored = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual(Set(stored.keys), ["enabled", "intervalMinutes", "schemaVersion"])
        XCTAssertEqual(stored["intervalMinutes"] as? Int, 30)
        let rejected = await run(["github", "settings", "--interval", "45"])
        XCTAssertEqual(rejected.code, 2)
    }

    func testCheckoutWritesBytesAndDoesNotPruneAnIncompleteOrModifiedCopy() async throws {
        world.accountID = account
        world.assetsPage = #"{"items":[\#(assetJSON(id: asset, kind: "skill", slug: "review", head: revision))],"nextCursor":null}"#
        world.revisions[revision] = revisionJSON(id: revision, asset: asset, kind: "skill", content: skillDocument(text: "KEEP-BYTES\n", executable: false))
        let wrote = await run(["checkouts", "sync", "--all", "--json"])
        XCTAssertEqual(wrote.code, 0, wrote.stdout)
        let markdown = home.appendingPathComponent(".agent-hub/skills/\(account)/review/SKILL.md")
        XCTAssertEqual(try String(contentsOf: markdown, encoding: .utf8), "KEEP-BYTES\n")
        let path = await run(["checkouts", "path", "--asset-id", asset])
        XCTAssertEqual(path.code, 0, path.stdout)
        XCTAssertTrue(path.stdout.contains(markdown.path))

        world.posts.removeAll()
        world.accountID = otherAccount
        world.currentAsset = assetJSON(id: asset, kind: "skill", slug: "review", head: revision)
        world.revisions[revision] = revisionJSON(id: revision, asset: asset, kind: "skill", content: skillDocument(text: "OTHER-BYTES\n", executable: false))
        let second = await run(["checkouts", "sync", "--asset-id", asset, "--json"])
        XCTAssertEqual(second.code, 0, second.stdout)
        let other = home.appendingPathComponent(".agent-hub/skills/\(otherAccount)/review/SKILL.md")
        XCTAssertEqual(try String(contentsOf: other, encoding: .utf8), "OTHER-BYTES\n")
        XCTAssertEqual(try String(contentsOf: markdown, encoding: .utf8), "KEEP-BYTES\n")

        world.accountID = account
        world.assetsPage = #"{"items":[],"nextCursor":"2"}"#
        world.listStatus = 200
        let incomplete = await run(["checkouts", "sync", "--all", "--json"])
        XCTAssertNotEqual(incomplete.code, 0)
        XCTAssertEqual(try String(contentsOf: markdown, encoding: .utf8), "KEEP-BYTES\n")

        world.listStatus = 500
        let offline = await run(["checkouts", "sync", "--all", "--json"])
        XCTAssertEqual(offline.code, 6)
        XCTAssertEqual(try String(contentsOf: markdown, encoding: .utf8), "KEEP-BYTES\n")

        world.listStatus = 200
        world.assetsPage = #"{"items":[\#(assetJSON(id: asset, kind: "skill", slug: "review", head: revision))],"nextCursor":null}"#
        world.revisions[revision] = revisionJSON(id: revision, asset: asset, kind: "skill", content: skillDocument(text: nil, executable: false))
        let blocked = await run(["checkouts", "sync", "--all", "--json"])
        XCTAssertEqual(blocked.code, 5, blocked.stdout)
        XCTAssertEqual(try String(contentsOf: markdown, encoding: .utf8), "KEEP-BYTES\n")

        world.currentAsset = assetJSON(id: asset, kind: "skill", slug: "review", head: revision)
        let frozen = FrozenCheckout(bytes: Data("original".utf8))
        runtime = CLIRuntime.isolated(home: home, githubTokens: tokens, skillImporter: importer, skillCheckouts: frozen)
        let stopped = await run(["checkouts", "sync", "--asset-id", asset, "--json"])
        XCTAssertEqual(stopped.code, 5, stopped.stdout)
        XCTAssertEqual(frozen.bytes, Data("original".utf8))
        XCTAssertFalse(frozen.pruned)
        XCTAssertFalse(frozen.removed)
    }

    private func run(_ arguments: [String]) async -> CLIResult {
        var env = ["HOME": home.path, "AGENT_HUB_REQUEST_ID": "content-test"]
        env["AGENT_HUB_TOKEN"] = "pat-test"
        let command = arguments.contains("--base-url") ? arguments : ["--base-url", "http://hub.test"] + arguments
        return await AgentHubCLI.run(arguments: command, environment: env, session: session, runtime: runtime)
    }

    private func write(_ name: String, _ text: String) throws -> URL {
        let url = home.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func envelopeData(_ result: CLIResult) throws -> [String: Any] {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
        return try XCTUnwrap(object["data"] as? [String: Any])
    }

    private func errorDetails(_ result: CLIResult) throws -> [String: Any] {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
        let error = try XCTUnwrap(object["error"] as? [String: Any])
        return try XCTUnwrap(error["details"] as? [String: Any])
    }
}

private final class FixtureImporter: SkillPackageImporting, @unchecked Sendable {
    var draft: SkillPackageDraft
    var error: Error?
    init(draft: SkillPackageDraft) { self.draft = draft }
    func readLocalDirectory(url: URL) throws -> SkillPackageDraft { try LocalSkillDirectory.read(url: url) }
    func importGitHub(urlString: String) async throws -> SkillPackageDraft {
        if let error { throw error }
        return draft
    }
}

private final class FrozenCheckout: SkillCheckoutWriting, @unchecked Sendable {
    var bytes: Data
    var pruned = false
    var removed = false
    init(bytes: Data) { self.bytes = bytes }
    func apply(accountID: String, assetID: String, slug: String, revisionID: String, files: [LocalSkillCheckoutFile], serviceURL: String?) throws -> URL {
        throw LocalSkillCheckoutError.externalModification
    }
    func remove(accountID: String, assetIDs: Set<String>) {
        removed = true
        bytes = Data()
    }
    func prune(accountID: String, keeping: Set<String>) {
        pruned = true
        bytes = Data()
    }
}

private struct Post {
    var method: String
    var path: String
    var query: [String: String]
    var body: [String: Any]?
}

private final class ContentWorld: @unchecked Sendable {
    var posts: [Post] = []
    var currentAsset = promptAssetDocument()
    var assetsPage = #"{"items":[],"nextCursor":null}"#
    var revisions: [String: String] = [:]
    var revisionList = #"{"items":[],"nextCursor":null}"#
    var revisionStatus = 200
    var createdRevisionBody: String?
    var listStatus = 200
    var accountID = account

    func handle(_ request: URLRequest) -> ContentHTTP.Response {
        let path = request.url?.path ?? ""
        let method = request.httpMethod ?? "GET"
        let query = URLComponents(url: request.url ?? URL(string: "http://hub.test")!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        var queryMap: [String: String] = [:]
        for item in query { queryMap[item.name] = item.value }
        let body = jsonBody(request)
        posts.append(Post(method: method, path: path, query: queryMap, body: body))
        if path == "/api/v1/me" {
            return json(status: 200, meJSON(accountID))
        }
        if path == "/api/v1/assets" && method == "GET" {
            return json(status: listStatus, listStatus == 200 ? assetsPage : errorJSON(code: "UNAVAILABLE", message: "offline"))
        }
        if path == "/api/v1/assets" && method == "POST" {
            let kind = body?["kind"] as? String ?? "prompt"
            return json(status: 201, assetJSON(id: asset, kind: kind, head: nil as String?, source: encoded(body?["source"])))
        }
        if method == "PATCH", path == "/api/v1/assets/\(asset)" {
            return json(status: 200, assetJSON(id: asset, kind: "skill", head: revision, source: encoded(body?["source"])))
        }
        if method == "GET", path == "/api/v1/assets/\(asset)" {
            return json(status: 200, currentAsset)
        }
        if method == "GET", path == "/api/v1/assets/\(asset)/revisions" {
            return json(status: 200, revisionList)
        }
        if method == "POST", path == "/api/v1/assets/\(asset)/revisions" {
            if revisionStatus != 200 { return json(status: revisionStatus, errorJSON(code: "CONFLICT", message: "head moved")) }
            return json(status: 201, createdRevisionBody ?? revisionJSON(id: otherRevision, asset: asset, kind: "prompt", content: promptContent(body: "saved")))
        }
        if method == "GET", path.hasPrefix("/api/v1/assets/\(asset)/revisions/") {
            let id = path.split(separator: "/").last.map(String.init) ?? ""
            return json(status: 200, revisions[id] ?? revisionJSON(id: id, asset: asset, kind: "prompt", content: promptContent(body: "missing")))
        }
        return json(status: 500, errorJSON(code: "UNAVAILABLE", message: "unhandled \(method) \(path)"))
    }
}

private final class ContentHTTP: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var world: ContentWorld?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    static func install(_ world: ContentWorld?) { self.world = world }
    override func startLoading() {
        guard let world = Self.world, let url = request.url, let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let stub = world.handle(request)
        guard let http = HTTPURLResponse(url: url, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        _ = response
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
    struct Response { var status: Int; var body: Data }
}

private extension Array {
    var only: Element? { count == 1 ? first : nil }
}

private func json(status: Int, _ body: String) -> ContentHTTP.Response {
    ContentHTTP.Response(status: status, body: Data(body.utf8))
}

private func jsonBody(_ request: URLRequest) -> [String: Any]? {
    let data = bodyData(request)
    guard !data.isEmpty else { return nil }
    return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
}

private func bodyData(_ request: URLRequest) -> Data {
    if let body = request.httpBody, !body.isEmpty { return body }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var data = Data()
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
    defer { buffer.deallocate() }
    while stream.hasBytesAvailable {
        let count = stream.read(buffer, maxLength: 4096)
        if count <= 0 { break }
        data.append(buffer, count: count)
    }
    return data
}

private func encoded(_ value: Any?) -> String? {
    if value == nil || value is NSNull { return "null" }
    guard let value, JSONSerialization.isValidJSONObject(value), let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
    return String(decoding: data, as: UTF8.self)
}

private func errorJSON(code: String, message: String) -> String {
    #"{"error":{"code":"\#(code)","message":"\#(message)","details":null}}"#
}

private let account = "11111111-1111-4111-8111-111111111111"
private let otherAccount = "22222222-2222-4222-8222-222222222222"
private let asset = "24242424-2424-4242-8242-242424242424"
private let otherAsset = "55555555-5555-4555-8555-555555555555"
private let revision = "33333333-3333-4333-8333-333333333333"
private let otherRevision = "44444444-4444-4444-8444-444444444444"
private let digest = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
private let stamp = "2026-11-22T12:00:00.000Z"

private func meJSON(_ account: String) -> String {
    #"{"account":{"id":"\#(account)","displayName":null,"createdAt":"\#(stamp)"},"devices":[]}"#
}

private func assetJSON(id: String, kind: String, slug: String = "review", head: String?, source: String? = nil) -> String {
    let headText = head.map { "\"\($0)\"" } ?? "null"
    let sourceText = source ?? "null"
    return """
    {"id":"\(id)","kind":"\(kind)","slug":"\(slug)","title":"Review","description":null,"tags":["review"],"favorite":false,"headRevisionId":\(headText),"source":\(sourceText),"createdAt":"\(stamp)","updatedAt":"\(stamp)"}
    """
}

private func revisionJSON(id: String, asset: String, kind: String, content: String) -> String {
    """
    {"id":"\(id)","assetId":"\(asset)","kind":"\(kind)","baseRevisionId":null,"contentDigest":"\(digest)","sourceObjectKey":null,"manifest":[],"content":\(content),"createdAt":"\(stamp)"}
    """
}

private func promptContent(body: String) -> String {
    """
    {"kind":"prompt","description":"Review prompt","body":\(jsonString(body)),"variables":[{"name":"topic","description":null,"required":true}]}
    """
}

private let commandContent = """
{"kind":"command","callName":"ah-review","description":"Review the change","argumentHint":"[path]","body":"Review the selected change.","parameters":[{"name":"path","description":null,"required":false,"valueType":"string"}],"invocation":"userOnly","disableModelInvocation":true,"nativeEntry":{"claudeCommand":true,"grokCommand":true,"codexPreset":false},"codexPreset":null}
"""

private let ruleContent = """
{"kind":"rule","body":"Prefer small patches.","pathPatterns":["src/**/*.ts"],"matchBase":"project","triggerEvents":["read","write"],"scope":"project","targets":[{"product":"claude","nativeEntry":"paths"}],"perTargetOptions":[{"target":"claude","pathPatterns":null,"matchBase":"sessionPrimaryCwd","triggerEvents":["read"],"notes":null}]}
"""

private func skillDocument(text: String?, executable: Bool) -> String {
    let files: [Any] = [
        [
            "relativePath": "SKILL.md",
            "byteLength": text?.utf8.count ?? 0,
            "digest": digest,
            "mediaType": "text/markdown",
            "executable": executable,
            "text": text ?? NSNull(),
        ] as [String: Any],
    ]
    let data = try! JSONSerialization.data(withJSONObject: [
        "kind": "skill",
        "description": "Review the change",
        "requiredSemantics": ["invocation": "userOnly", "toolAuthorization": false, "subAgent": false, "dynamicPreprocess": false],
        "optionalExtensions": [],
        "files": files,
    ])
    return String(decoding: data, as: UTF8.self)
}

private func skillDraft() throws -> SkillPackageDraft {
    let text = SkillPackageEditor.manualTemplate(slug: "review", description: "Review the change")
    return SkillPackageDraft(suggestedSlug: "review", description: "Review the change", files: [
        SkillPackageFile(relativePath: "SKILL.md", text: text, mediaType: "text/markdown", executable: false),
    ])
}

private func promptAssetDocument() -> String {
    assetJSON(id: asset, kind: "prompt", head: nil)
}

private func githubAsset() -> String {
    assetJSON(id: asset, kind: "skill", head: revision, source: #"{"name":"github","externalId":"https://github.com/acme/skills/tree/main/review"}"#)
}

private func jsonString(_ value: String) -> String {
    let data = try! JSONSerialization.data(withJSONObject: [value])
    let text = String(decoding: data, as: UTF8.self)
    return String(text.dropFirst().dropLast())
}
