import Darwin
import Foundation
import XCTest
@testable import AgentHubCore

final class PluginRuntimeTests: XCTestCase, @unchecked Sendable {
    private func temporary() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("plugin-runtime-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }; return url
    }
    private func write(_ text: String, _ url: URL, executable: Bool = false) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: executable ? 0o700 : 0o600], ofItemAtPath: url.path)
    }
    private func manifest(node: Bool = false) -> PluginManifest {
        PluginManifest(id: "example-skills", displayName: "Example skills", version: "1.0.0", executable: node ? "./adapter.mjs" : "./adapter.sh",
            runtime: node ? .init(kind: "node", minVersion: "18.0.0") : nil,
            capabilities: ["healthcheck", "search", "fetch", "checkUpdates"],
            configSchema: [.init(key: "cliPath", label: "CLI", type: "binaryPath", binaryName: "example-cli"),
                           .init(key: "token", label: "Secret", type: "secret")])
    }
    private func shell(_ body: String, root: URL) throws -> ExecPluginRunner {
        let directory = root.appendingPathComponent("source")
        try write("#!/bin/sh\n" + body, directory.appendingPathComponent("adapter.sh"), executable: true)
        return ExecPluginRunner(root: directory, manifest: manifest(), resolver: .init(home: root),
            environment: ["PATH": "/usr/bin:/bin", "HOME": root.path, "PRIVATE_UNRELATED_SECRET": "must-not-inherit"], temporaryDirectory: root)
    }
    private func assertCode(_ code: String, _ operation: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async {
        do { try await operation(); XCTFail("Expected \(code)", file: file, line: line) }
        catch let error as PluginError { XCTAssertEqual(error.code, code, file: file, line: line) }
        catch { XCTFail("Unexpected \(error)", file: file, line: line) }
    }
    func testManifestBoundsPolicyAndEntryPointValidation() throws {
        let root = try temporary()
        try write("#!/bin/sh\nexit 0", root.appendingPathComponent("adapter.sh"), executable: true)
        var policy = PluginManifest.MetadataSyncPolicy(); policy.allowDescription = true
        let input = PluginManifest(id: "example-skills", displayName: "Example", version: "1", executable: "./adapter.sh", metadataSyncPolicy: policy)
        XCTAssertFalse(try PluginManifestValidator.validate(input, root: root).metadataSyncPolicy.allowDescription)
        for path in ["../adapter.sh", "/bin/sh", "a/../adapter.sh", "a\\b", "a\0b", "././adapter.sh"] {
            XCTAssertThrowsError(try PluginManifestValidator.validate(PluginManifest(id: "example-skills", displayName: "Example", version: "1", executable: path)))
        }
        XCTAssertThrowsError(try PluginManifestValidator.decode(Data(repeating: 0x20, count: 262_145)))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("linked"), withDestinationURL: root)
        let linked = PluginManifest(id: "example-skills", displayName: "Example", version: "1", executable: "linked/adapter.sh")
        XCTAssertThrowsError(try PluginManifestValidator.validate(linked, root: root))
        for id in ["", "A", "a--b", "-a", "a-", String(repeating: "a", count: 101)] { XCTAssertFalse(PluginManifestValidator.validID(id)) }
    }
    func testSourceParserHandlesGitTreesArchivesAndRejectsDangerousInputs() throws {
        XCTAssertEqual(try PluginSourceSpec.parse("ssh://git@code.example/group/repo.git#path=plugins/example&ref=main"),
            .git(url: "ssh://git@code.example/group/repo.git", path: "plugins/example", ref: "main"))
        XCTAssertEqual(try PluginSourceSpec.parse("git@code.example:group/repo.git#path=plugins/example"),
            .git(url: "git@code.example:group/repo.git", path: "plugins/example", ref: nil))
        XCTAssertEqual(try PluginSourceSpec.parse("https://github.com/example/repo/tree/main/plugins/example"),
            .git(url: "https://github.com/example/repo.git", path: "plugins/example", ref: "main"))
        XCTAssertEqual(try PluginSourceSpec.parse("https://code.example/group/repo/-/tree/main/plugins/example"),
            .git(url: "https://code.example/group/repo.git", path: "plugins/example", ref: "main"))
        let digest = String(repeating: "a", count: 64)
        XCTAssertEqual(try PluginSourceSpec.parse("https://downloads.example/plugin.zip#sha256=" + digest),
            .archive(url: URL(string: "https://downloads.example/plugin.zip")!, sha256: digest))
        for input in ["ext::sh -c anything", "file:///tmp/plugin", "--upload-pack=anything", "http://code.example/repo.git", "https://code.example/repo.git#path=../x", "https://code.example/repo.git#ref=--evil", "https://code.example/repo.git#path=a&path=b", "https://code.example/repo.git#ref=a%00b", "https://user:secret@code.example/repo.git"] {
            XCTAssertThrowsError(try PluginSourceSpec.parse(input), input)
        }
        XCTAssertThrowsError(try PluginSourceSpec.git(url: "ext::anything", path: nil, ref: nil).validated())
    }
    func testResolverStablePathsAndTemporarySessionWarning() throws {
        let home = try temporary(), resolver = StableBinaryResolver(home: home, systemDirectories: [])
        let stable = home.appendingPathComponent(".local/share/fnm/aliases/default/bin/node")
        let session = home.appendingPathComponent("fnm_multishells/123_456/bin/node")
        try write("#!/bin/sh\n", stable, executable: true); try write("#!/bin/sh\n", session, executable: true)
        XCTAssertEqual(try resolver.resolve("node").path, stable.path)
        let selected = try resolver.resolve("node", configuredPath: session.path)
        XCTAssertNotNil(selected.warning); XCTAssertEqual(selected.stableAlternative, stable.path)
        XCTAssertEqual(selected.path, stable.path)
        XCTAssertThrowsError(try resolver.resolve("../node"))
        XCTAssertThrowsError(try resolver.resolve("node", configuredPath: "relative/node"))
    }
    func testRunnerUnderMinimalPATHControlsEnvironmentAndClosesStdin() async throws {
        let root = try temporary()
        let runner = try shell("/bin/cat >/dev/null\nif [ -n \"$PRIVATE_UNRELATED_SECRET\" ]; then exit 2; fi\nprintf '%s' '{\"ok\":true,\"data\":{\"status\":\"ok\",\"message\":\"ready\"}}'", root: root)
        let health = try await ExecSkillSourceProvider(runner: runner).healthcheck()
        XCTAssertEqual(health.status, "ok")
    }
    func testNodeRuntimeUsesResolvedAbsoluteBinaryWithMinimalPATH() async throws {
        let root = try temporary(), binary = root.appendingPathComponent(".local/share/fnm/aliases/default/bin/node")
        // A fake stable runtime proves explicit binary selection without any real
        // home directory, global node installation, shell profile, or network.
        try write("#!/bin/sh\nif [ \"$1\" = --version ]; then echo v22.22.1; exit 0; fi\n/bin/cat >/dev/null\nprintf '%s' '{\"ok\":true,\"data\":{\"status\":\"ok\",\"message\":\"stable runtime\"}}'", binary, executable: true)
        try write("// resolved node runtime opens this entry point", root.appendingPathComponent("plugin/adapter.mjs"))
        let runner = ExecPluginRunner(root: root.appendingPathComponent("plugin"), manifest: manifest(node: true),
            resolver: .init(home: root, systemDirectories: []), environment: ["PATH": "/usr/bin:/bin", "HOME": root.path], temporaryDirectory: root)
        let result = try await ExecSkillSourceProvider(runner: runner).healthcheck()
        XCTAssertEqual(result.message, "stable runtime")
    }
    func testRunnerRedactsFailureAndEnforcesCapsTimeoutAndCancellation() async throws {
        let root = try temporary()
        let redaction = try shell("/bin/cat >/dev/null\nprintf '%s' '{\"ok\":false,\"error\":{\"code\":\"AUTH_REQUIRED\",\"message\":\"private-value echoed\",\"retryable\":false}}'", root: root)
        do { _ = try await redaction.run(action: "search", secrets: ["token": "private-value"]); XCTFail() }
        catch let error as PluginError { XCTAssertEqual(error.message, "[REDACTED] echoed") }
        let stderr = try shell("/bin/cat >/dev/null\necho 'private-value' >&2\nexit 3", root: root)
        do { _ = try await stderr.run(action: "search", secrets: ["token": "private-value"]); XCTFail() }
        catch let error as PluginError { XCTAssertFalse(error.message.contains("private-value")); XCTAssertTrue(error.message.contains("[REDACTED]")) }
        let huge = try shell("/bin/cat >/dev/null\n/usr/bin/yes x", root: root)
        await assertCode("PLUGIN_OUTPUT_TOO_LARGE") { _ = try await huge.run(action: "search") }
        let hugeError = try shell("/bin/cat >/dev/null\n/usr/bin/yes x >&2", root: root)
        await assertCode("PLUGIN_OUTPUT_TOO_LARGE") { _ = try await hugeError.run(action: "search") }
        let timeout = try shell("trap '' TERM\n/bin/cat >/dev/null\nwhile :; do :; done", root: root)
        let started = Date()
        await assertCode("PLUGIN_TIMEOUT") { _ = try await timeout.run(action: "search", timeout: 0.05) }
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
        let task = Task { try await timeout.run(action: "fetch") }
        try await Task.sleep(for: .milliseconds(40)); task.cancel()
        do { _ = try await task.value; XCTFail() } catch is CancellationError { }
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix("agent-hub-plugin-stage-") })
    }
    func testRunnerRejectsEscapedAndSymlinkFetchDirectoriesAndCleansStage() async throws {
        let root = try temporary()
        let runner = try shell("/bin/cat >/dev/null\nprintf '%s' '{\"ok\":true,\"data\":{\"skillDir\":\"/tmp\"}}'", root: root)
        await assertCode("UNSAFE_SKILL_DIR") { _ = try await runner.run(action: "fetch") }
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix("agent-hub-plugin-stage-") })
        try FileManager.default.createDirectory(at: root.appendingPathComponent("outside"), withIntermediateDirectories: true)
        let symlink = try shell("""
        stage=$(/usr/bin/plutil -extract payload.stagingDir raw -o - -)
        /bin/ln -s "$HOME/outside" "$stage/linked"
        printf '{"ok":true,"data":{"skillDir":"%s/linked"}}' "$stage"
        """, root: root)
        await assertCode("UNSAFE_SKILL_DIR") { _ = try await symlink.run(action: "fetch") }
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix("agent-hub-plugin-stage-") })
    }
    func testProviderSearchFetchAndUpdatesUseTypedProtocolAndPrivateStaging() async throws {
        let root = try temporary()
        let script = """
        request=$(/bin/cat)
        action=$(printf '%s' "$request" | /usr/bin/plutil -extract action raw -o - -)
        case "$action" in
        search)
          printf '%s' '{"ok":true,"data":{"page":1,"pageSize":20,"total":1,"hasMore":false,"items":[{"externalId":"external-1","slug":"review","name":"review","title":"Review"}]}}'
          ;;
        checkUpdates)
          printf '%s' '{"ok":true,"data":{"updates":[{"externalId":"external-1","latestVersion":"2","hasUpdate":true}]}}'
          ;;
        fetch)
          stage=$(printf '%s' "$request" | /usr/bin/plutil -extract payload.stagingDir raw -o - -)
          [ "$(/usr/bin/stat -f %OLp "$stage")" = 700 ] || exit 3
          /bin/mkdir "$stage/review"
          printf '%s\\n' '---' 'name: review' 'description: Example' '---' 'Body' > "$stage/review/SKILL.md"
          printf '{"ok":true,"data":{"skillDir":"%s/review","externalId":"external-1","externalName":"review","slug":"review","title":"Review","upstreamVersion":"2","locatorHints":{}}}' "$stage"
          ;;
        esac
        """
        let provider = ExecSkillSourceProvider(runner: try shell(script, root: root))
        let search = try await provider.search(.init(query: "review"))
        XCTAssertEqual(search.items.map(\.externalId), ["external-1"])
        let updates = try await provider.checkUpdates([.init(externalId: "external-1", externalName: "review", upstreamVersion: "1")])
        XCTAssertEqual(updates.first?.hasUpdate, true)
        let fetch = try await provider.fetch(.init(externalId: "external-1", name: "review"))
        XCTAssertTrue(fetch.skillDirectory.path.hasPrefix(fetch.stagingDirectory.path + "/"))
        XCTAssertEqual(try fetch.readPackage().suggestedSlug, "review")
        try fetch.cleanup()
        XCTAssertFalse(FileManager.default.fileExists(atPath: fetch.stagingDirectory.path))
    }
    func testTarParserRejectsTraversalAndLinksWithoutExtraction() throws {
        let safe = try UstarArchive.encode(files: [.init(path: "provider.json", bytes: Data("{}".utf8))])
        XCTAssertEqual(try PluginArchive.tar(safe).count, 1)
        let traversal = try UstarArchive.encode(files: [.init(path: "../escape", bytes: Data())])
        XCTAssertThrowsError(try PluginArchive.tar(traversal))
        var link = safe
        link[156] = UInt8(ascii: "2")
        for i in 148..<156 { link[i] = 32 }
        let checksum = String(link.prefix(512).reduce(0) { $0 + Int($1) }, radix: 8)
        let padded = String(repeating: "0", count: 6 - checksum.count) + checksum
        link.replaceSubrange(148..<156, with: Data((padded + "\0 ").utf8))
        XCTAssertThrowsError(try PluginArchive.tar(link))
    }
}
