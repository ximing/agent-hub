@testable import AgentHubCLICore
import AgentHubCore
import Foundation
import XCTest

final class PluginCommandTests: XCTestCase, @unchecked Sendable {
    private func fixture(interactive: Bool = false, approve: Bool = false) throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("plugin-cli-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let home = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let manifest = PluginManifest(id: "example-skills", displayName: "Example skills", version: "1.0.0", executable: "adapter.sh",
            capabilities: ["healthcheck", "search", "fetch"],
            configSchema: [.init(key: "env", label: "Environment", type: "enum", options: ["test", "prod"]),
                           .init(key: "token", label: "Secret", type: "secret")],
            filters: [.init(key: "tag", label: "Tag", type: "text"), .init(key: "verified", label: "Verified", type: "boolean")])
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("provider.json"))
        let script = #"""
        #!/bin/sh
        request=$(/bin/cat)
        action=$(printf '%s' "$request" | /usr/bin/plutil -extract action raw -o - -)
        case "$action" in
          healthcheck)
            printf '%s' '{"ok":true,"data":{"status":"ok","message":"ready"}}'
            ;;
          search)
            page=$(printf '%s' "$request" | /usr/bin/plutil -extract payload.page raw -o - -)
            printf '{"ok":true,"data":{"page":%s,"pageSize":20,"total":1,"hasMore":false,"items":[{"externalId":"123","slug":"sample","name":"sample","title":"Sample","description":"upstream-private-description","tags":["example"],"locatorHints":{"route":"private-route"}}]}}' "$page"
            ;;
          fetch)
            stage=$(printf '%s' "$request" | /usr/bin/plutil -extract payload.stagingDir raw -o - -)
            id=$(printf '%s' "$request" | /usr/bin/plutil -extract payload.externalId raw -o - -)
            /bin/mkdir "$stage/upstream-directory"
            printf '%s\n' '---' 'name: sample' 'description: upstream-private-description' '---' 'Private skill body.' > "$stage/upstream-directory/SKILL.md"
            printf '{"ok":true,"data":{"skillDir":"%s/upstream-directory","externalId":"%s","externalName":"sample","slug":"sample","title":"Sample","upstreamVersion":"1.2.0","locatorHints":{"route":"private-route"}}}' "$stage" "$id"
            ;;
          *) exit 1 ;;
        esac
        """#
        let entry = source.appendingPathComponent("adapter.sh")
        try Data(script.utf8).write(to: entry)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: entry.path)
        let registry = PluginRegistryStore(directory: root.appendingPathComponent("Plugins"), credentials: InMemoryCredentialStore())
        let reviews = Reviews()
        let context = PluginCLIContext(registry: registry, home: home, installationDirectory: root.appendingPathComponent("state"),
            resolver: StableBinaryResolver(home: home, systemDirectories: []), interactive: interactive,
            writeTrust: { reviews.append($0) }, confirmTrust: { approve }, readSecret: { "test-secret-value" })
        return Fixture(root: root, source: source, context: context, reviews: reviews)
    }

    func testTrustGateNoninteractiveAndInteractiveDeclineDoNotWriteOrExecute() async throws {
        for interactive in [false, true] {
            let f = try fixture(interactive: interactive)
            let result = await run(["plugins", "install", f.source.path, "--json"], f)
            XCTAssertEqual(result.code, 2)
            XCTAssertTrue(f.reviews.text.contains("Package SHA-256"))
            XCTAssertTrue(f.reviews.text.contains("metadataOnly"))
            XCTAssertTrue(f.reviews.text.contains("Executable: adapter.sh"))
            let records = try await f.context.registry.list()
            XCTAssertTrue(records.isEmpty)
            XCTAssertFalse(FileManager.default.fileExists(atPath: f.context.registry.directory.path))
        }
    }

    func testPluginLifecycleConfigurationSecretsCheckUpdateAndRemoval() async throws {
        let f = try fixture()
        let installed = await installPlugin(f)
        XCTAssertEqual(installed.code, 0, installed.stderr + installed.stdout)
        let list = await run(["plugins", "list", "--json"], f)
        XCTAssertEqual(try data(list) as? [[String: Any]] != nil, true)
        let configured = await run(["plugins", "config", "example-skills", "--set", "env=test", "--secret", "token", "--json"], f)
        XCTAssertEqual(configured.code, 0, configured.stdout)
        XCTAssertFalse(configured.stdout.contains("test-secret-value"))
        let secrets = try await f.context.registry.secrets(id: "example-skills")
        XCTAssertEqual(secrets["token"], "test-secret-value")
        let config = await run(["plugins", "config", "example-skills", "--json"], f)
        XCTAssertEqual((try data(config) as? [String: String])?["env"], "test")
        XCTAssertFalse(config.stdout.contains("test-secret-value"))
        let misplaced = await run(["plugins", "config", "example-skills", "--set", "token=private-argv-value", "--json"], f)
        XCTAssertEqual(misplaced.code, 2)
        XCTAssertFalse(misplaced.stdout.contains("private-argv-value"))
        let registryJSON = try String(contentsOf: f.context.registry.directory.appendingPathComponent("registry.json"), encoding: .utf8)
        XCTAssertFalse(registryJSON.contains("test-secret-value"))
        let check = await run(["plugins", "check", "example-skills", "--json"], f)
        XCTAssertEqual(check.code, 0, check.stdout)
        let manifestURL = f.source.appendingPathComponent("provider.json")
        var manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
        manifest["version"] = "2.0.0"
        try JSONSerialization.data(withJSONObject: manifest).write(to: manifestURL)
        let refused = await run(["plugins", "update", "example-skills", "--json"], f)
        XCTAssertEqual(refused.code, 2)
        let before = try await f.context.registry.plugin(id: "example-skills")
        XCTAssertEqual(before?.manifest.version, "1.0.0")
        let updated = await run(["plugins", "update", "example-skills", "--yes", "--json"], f)
        XCTAssertEqual(updated.code, 0, updated.stdout)
        let after = try await f.context.registry.plugin(id: "example-skills")
        XCTAssertEqual(after?.manifest.version, "2.0.0")
        let removed = await run(["plugins", "remove", "example-skills", "--json"], f)
        XCTAssertEqual(removed.code, 0, removed.stdout)
        let remaining = try await f.context.registry.list()
        XCTAssertTrue(remaining.isEmpty)
    }

    func testDevelopmentLinkAndInteractiveAcceptance() async throws {
        let f = try fixture(interactive: true, approve: true)
        let result = await run(["plugins", "install", f.source.path, "--link", "--json"], f)
        XCTAssertEqual(result.code, 0, result.stdout)
        let record = try await f.context.registry.plugin(id: "example-skills")
        XCTAssertEqual(record?.developmentDirectory?.path, f.source.path)
        let invalid = await run(["plugins", "install", "https://code.example/plugin.git", "--link", "--yes", "--json"], f)
        XCTAssertEqual(invalid.code, 2)
    }

    func testSearchFiltersPaginationPreviewAndValidation() async throws {
        let f = try fixture(); _ = await installPlugin(f)
        let result = await run(["sources", "search", "example-skills", "sample", "--filter", "tag=example", "--filter", "verified=true", "--page", "2", "--json"], f)
        XCTAssertEqual(result.code, 0, result.stdout)
        XCTAssertEqual((try data(result) as? [String: Any])?["page"] as? Int, 2)
        let browse = await run(["sources", "search", "example-skills"], f)
        XCTAssertEqual(browse.code, 0, browse.stderr)
        XCTAssertTrue(browse.stdout.contains("123\tsample\tSample"))
        for options in [["--filter", "verified=yes"], ["--filter", "missing=value"], ["--page", "0"], ["--filter", "tag=a", "--filter", "tag=b"]] {
            let bad = await run(["sources", "search", "example-skills", "--json"] + options, f)
            XCTAssertEqual(bad.code, 2, bad.stdout)
        }
        let preview = await run(["sources", "preview", "example-skills", "123", "--json"], f)
        XCTAssertEqual(preview.code, 0, preview.stdout)
        XCTAssertTrue(preview.stdout.contains("Private skill body."))
        XCTAssertTrue(preview.stdout.contains("Final installation directory: sample"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.context.installationDirectory.path))
    }

    func testLocalInstallAllAgentsScopesAndModifiedFileConflict() async throws {
        let f = try fixture(); _ = await installPlugin(f)
        for agent in ["claude", "codex", "grok", "antigravity"] {
            // Codex and Grok share the same directory; use a separate project
            // per product to check ownership without combining installations.
            let project = f.root.appendingPathComponent("project-" + agent)
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            let result = await run(["sources", "install", "example-skills", "123", "--agent", agent, "--scope", "project", "--project", project.path, "--local-only", "--json"], f)
            XCTAssertEqual(result.code, 0, result.stdout)
            let body = try XCTUnwrap(try data(result) as? [String: Any])
            XCTAssertEqual(body["installed"] as? Bool, true)
            XCTAssertEqual(body["metadataSync"] as? String, "localOnly")
            let root = agent == "claude" ? ".claude/skills" : ".agents/skills"
            XCTAssertTrue(FileManager.default.fileExists(atPath: project.appendingPathComponent(root + "/sample/SKILL.md").path))
        }
        let args = ["sources", "install", "example-skills", "123", "--agent", "claude", "--scope", "global", "--json"]
        let first = await run(args, f); XCTAssertEqual(first.code, 0, first.stdout)
        let second = await run(args, f); XCTAssertEqual(second.code, 0, second.stdout)
        let path = f.context.home.appendingPathComponent(".claude/skills/sample/SKILL.md")
        try Data("User changed content".utf8).write(to: path)
        let conflict = await run(args, f)
        XCTAssertEqual(conflict.code, 5, conflict.stdout)
        XCTAssertEqual(try String(contentsOf: path, encoding: .utf8), "User changed content")
    }

    func testReplaceSelectedOverwritesOnlyTheChosenRealDirectory() async throws {
        let f = try fixture(); _ = await installPlugin(f)
        let project = f.root.appendingPathComponent("replace-project")
        let projectSkills = project.appendingPathComponent(".claude/skills")
        let foreign = f.root.appendingPathComponent("foreign-skill")
        try FileManager.default.createDirectory(at: foreign, withIntermediateDirectories: true)
        try Data("do not follow".utf8).write(to: foreign.appendingPathComponent("SKILL.md"))
        try FileManager.default.createDirectory(at: projectSkills, withIntermediateDirectories: true)
        let projectLink = projectSkills.appendingPathComponent("sample")
        try FileManager.default.createSymbolicLink(at: projectLink, withDestinationURL: foreign)
        let projectArgs = ["sources", "install", "example-skills", "123", "--agent", "claude", "--scope", "project", "--project", project.path, "--local-only", "--replace-selected", "--json"]
        let followed = await run(projectArgs, f)
        XCTAssertEqual(followed.code, 5, followed.stdout)
        XCTAssertTrue(followed.stdout.contains("EXTERNAL_WRITE_CONFLICT"))
        XCTAssertEqual(try String(contentsOf: foreign.appendingPathComponent("SKILL.md"), encoding: .utf8), "do not follow")
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: projectLink.path))

        let skills = f.context.home.appendingPathComponent(".claude/skills")
        let sample = skills.appendingPathComponent("sample")
        try FileManager.default.createDirectory(at: sample, withIntermediateDirectories: true)
        let skillFile = sample.appendingPathComponent("SKILL.md")
        try Data("old local skill".utf8).write(to: skillFile)
        let sibling = skills.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        try Data("keep sibling".utf8).write(to: sibling.appendingPathComponent("SKILL.md"))
        let outside = f.root.appendingPathComponent("outside-target")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("foreign target".utf8).write(to: outside.appendingPathComponent("KEEP.md"))
        let link = skills.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let args = ["sources", "install", "example-skills", "123", "--agent", "claude", "--scope", "global", "--local-only", "--json"]
        let refused = await run(args, f)
        XCTAssertEqual(refused.code, 5, refused.stdout)
        XCTAssertTrue(refused.stdout.contains("EXTERNAL_WRITE_CONFLICT"))
        XCTAssertEqual(try String(contentsOf: skillFile, encoding: .utf8), "old local skill")
        XCTAssertNil(try? FileManager.default.destinationOfSymbolicLink(atPath: sample.path))
        let replaced = await run(args + ["--replace-selected"], f)
        XCTAssertEqual(replaced.code, 0, replaced.stdout)
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: sample.path))
        XCTAssertTrue(try String(contentsOf: skillFile, encoding: .utf8).contains("Private skill body."))
        XCTAssertEqual(try String(contentsOf: sibling.appendingPathComponent("SKILL.md"), encoding: .utf8), "keep sibling")
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: link.path))
        XCTAssertEqual(try String(contentsOf: outside.appendingPathComponent("KEEP.md"), encoding: .utf8), "foreign target")
    }

    func testSyncUsesOnlyMetadataAndNoteIsExplicit() async throws {
        let f = try fixture(); _ = await installPlugin(f)
        let capture = MetadataCapture()
        MetadataURLProtocol.capture = capture
        defer { MetadataURLProtocol.capture = nil }
        let session = HubAPIClient.ephemeralSession(protocolClasses: [MetadataURLProtocol.self])
        defer { session.invalidateAndCancel() }
        let args = ["sources", "install", "example-skills", "123", "--agent", "claude", "--scope", "global", "--sync-metadata", "--json", "--token", "test"]
        let first = await run(args, f, session: session)
        XCTAssertEqual(first.code, 0, first.stdout)
        XCTAssertEqual((try data(first) as? [String: Any])?["metadataSync"] as? String, "synced")
        let create = try XCTUnwrap(capture.bodies.first)
        XCTAssertEqual(create["storageMode"] as? String, "externalReference")
        XCTAssertTrue(create["description"] is NSNull)
        XCTAssertNil(create["content"])
        let reference = try XCTUnwrap(create["externalReference"] as? [String: Any])
        XCTAssertEqual((reference["locatorHints"] as? [String: String]), [:])
        let wire = String(decoding: try JSONSerialization.data(withJSONObject: create), as: UTF8.self)
        XCTAssertFalse(wire.contains("Private skill body"))
        XCTAssertFalse(wire.contains("upstream-private-description"))
        XCTAssertFalse(wire.contains("private-route"))
        let next = await run(args + ["--note", "User supplied note"], f, session: session)
        XCTAssertEqual(next.code, 0, next.stdout)
        XCTAssertEqual(capture.methods, ["GET", "POST", "GET", "PATCH"])
        let patch = try XCTUnwrap(capture.bodies.last)
        XCTAssertEqual(patch["description"] as? String, "User supplied note")
        XCTAssertNil(patch["storageMode"])
        XCTAssertNil((patch["externalReference"] as? [String: Any])?["pluginId"])
        capture.fail = true
        let offline = await run(args, f, session: session)
        XCTAssertEqual(offline.code, 0, offline.stdout)
        XCTAssertEqual((try data(offline) as? [String: Any])?["metadataSync"] as? String, "pending")
        XCTAssertEqual((try data(offline) as? [String: Any])?["installed"] as? Bool, true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: f.context.home.appendingPathComponent(".claude/skills/sample/SKILL.md").path))
    }

    func testInvalidScopeAndSyncAuthenticationDoNotInstall() async throws {
        let f = try fixture(); _ = await installPlugin(f)
        let base = ["sources", "install", "example-skills", "123", "--agent", "claude", "--json"]
        for options in [["--scope", "project"], ["--scope", "global", "--project", f.root.path],
                        ["--scope", "global", "--sync-metadata", "--local-only"], ["--scope", "global", "--note", "note"]] {
            let result = await run(base + options, f)
            XCTAssertEqual(result.code, 2, result.stdout)
        }
        let auth = await run(base + ["--scope", "global", "--sync-metadata"], f)
        XCTAssertEqual(auth.code, 3)
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.context.installationDirectory.path))
    }

    func testPluginAuthenticationFailureAndMalformedSecretArgumentsNeverEchoSecrets() async throws {
        let f = try fixture()
        let script = "#!/bin/sh\n/bin/cat >/dev/null\nprintf '%s' '{\"ok\":false,\"error\":{\"code\":\"AUTH_REQUIRED\",\"message\":\"test-secret-value expired\",\"retryable\":false}}'\n"
        try Data(script.utf8).write(to: f.source.appendingPathComponent("adapter.sh"))
        _ = await installPlugin(f)
        let configured = await run(["plugins", "config", "example-skills", "--secret", "token", "--json"], f)
        XCTAssertEqual(configured.code, 0)
        let check = await run(["plugins", "check", "example-skills", "--json"], f)
        XCTAssertEqual(check.code, 3, check.stdout)
        XCTAssertTrue(check.stdout.contains("AUTH_REQUIRED"))
        XCTAssertTrue(check.stdout.contains("[REDACTED]"))
        XCTAssertFalse(check.stdout.contains("test-secret-value"))
        let malformed = await run(["plugins", "config", "example-skills", "--secret", "token", "accidental-argv-secret", "--json"], f)
        XCTAssertEqual(malformed.code, 2)
        XCTAssertFalse(malformed.stdout.contains("accidental-argv-secret"))
    }

    private func installPlugin(_ fixture: Fixture) async -> CLIResult {
        await run(["plugins", "install", fixture.source.path, "--yes", "--json"], fixture)
    }
    private func run(_ args: [String], _ fixture: Fixture, session: URLSession? = nil) async -> CLIResult {
        await AgentHubCLI.run(arguments: args + ["--request-id", "plugin-test"], environment: [:], session: session,
            pluginContext: fixture.context)
    }
    private func data(_ result: CLIResult) throws -> Any {
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
        XCTAssertEqual(body["requestId"] as? String, "plugin-test")
        return try XCTUnwrap(body["data"])
    }
}

private struct Fixture { let root: URL; let source: URL; let context: PluginCLIContext; let reviews: Reviews }
private final class Reviews: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []
    func append(_ text: String) { lock.withLock { entries.append(text) } }
    var text: String { lock.withLock { entries.joined(separator: "\n") } }
}

private final class MetadataCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var capturedBodies: [[String: Any]] = []
    private var capturedMethods: [String] = []
    private var asset: [String: Any]?
    private var failing = false
    var bodies: [[String: Any]] { lock.withLock { capturedBodies } }
    var methods: [String] { lock.withLock { capturedMethods } }
    var fail: Bool { get { lock.withLock { failing } } set { lock.withLock { failing = newValue } } }
    func response(_ request: URLRequest) throws -> (Int, Data) {
        try lock.withLock {
            capturedMethods.append(request.httpMethod ?? "")
            if failing { throw URLError(.notConnectedToInternet) }
            let body: [String: Any]
            if let bytes = request.httpBody { body = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any]) }
            else if let stream = request.httpBodyStream {
                stream.open(); defer { stream.close() }
                var bytes = Data(); var buffer = [UInt8](repeating: 0, count: 4096)
                while true { let count = stream.read(&buffer, maxLength: buffer.count); if count <= 0 { break }; bytes.append(buffer, count: count) }
                body = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            } else { body = [:] }
            if request.httpMethod == "GET" {
                return (200, try JSONSerialization.data(withJSONObject: ["items": asset.map { [$0] } ?? [], "nextCursor": NSNull()]))
            }
            capturedBodies.append(body)
            if request.httpMethod == "POST" {
                asset = body.merging(["id": "22222222-2222-4222-8222-222222222222", "userId": "11111111-1111-4111-8111-111111111111",
                    "headRevisionId": NSNull(), "createdAt": "2026-11-20T10:00:00Z", "updatedAt": "2026-11-20T10:00:00Z", "deletedAt": NSNull()]) { _, new in new }
            } else {
                if let patch = body["externalReference"] as? [String: Any], let ref = asset?["externalReference"] as? [String: Any] {
                    asset?["externalReference"] = ref.merging(patch) { _, new in new }
                }
                if let description = body["description"] { asset?["description"] = description }
            }
            return (200, try JSONSerialization.data(withJSONObject: try XCTUnwrap(asset)))
        }
    }
}

private final class MetadataURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var capture: MetadataCapture?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, bytes) = try XCTUnwrap(Self.capture).response(request)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: bytes); client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
