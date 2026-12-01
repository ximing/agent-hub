import AgentHubContract
import AgentHubCore
import CryptoKit
import Darwin
@testable import AgentHubCLICore
import XCTest

final class ProjectBindingInventoryCommandTests: XCTestCase {
    private var home: URL!
    private var runtime: CLIRuntime!
    private var session: URLSession!
    private var world: T3World!

    override func setUp() async throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("ah-cli-t3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        runtime = CLIRuntime.isolated(home: home)
        try LocalInstallationStore(directory: runtime.paths.deviceLedgerDirectory)
            .record(serviceURL: "http://hub.test", accountID: t3Account, deviceID: t3Device)
        world = T3World()
        session = HubAPIClient.ephemeralSession(protocolClasses: [T3HTTP.self])
        T3HTTP.install(world)
    }

    override func tearDown() {
        T3HTTP.install(nil)
        let support = runtime.paths.applicationSupport
        _ = chmod(support.path, 0o700)
        try? FileManager.default.removeItem(at: home)
    }

    func testProjectsStayOnOnePageAndMapKeepsThePathLocal() async throws {
        world.projectNext = "2"
        let listed = await run(["projects", "list", "--cursor", "2", "--json"])
        XCTAssertEqual(listed.code, 0, listed.stdout + listed.stderr)
        let projectGets = world.posts.filter { $0.method == "GET" && $0.path == "/api/v1/projects" }
        XCTAssertEqual(projectGets.count, 1)
        XCTAssertEqual(projectGets[0].query["cursor"], "2")
        XCTAssertEqual(try dataObject(listed)["nextCursor"] as? String, "2")
        XCTAssertFalse(world.posts.contains { $0.path == "/api/v1/projects" && $0.query["cursor"] == nil && $0.method == "GET" && world.posts.filter { $0.path == "/api/v1/projects" }.count > 1 })

        world.posts.removeAll()
        let created = await run(["projects", "create", "--name", "Atlas", "--json"])
        XCTAssertEqual(created.code, 0, created.stdout)
        let post = try XCTUnwrap(world.posts.first { $0.method == "POST" && $0.path == "/api/v1/projects" })
        XCTAssertEqual(post.body?["name"] as? String, "Atlas")
        XCTAssertNil(post.body?["directoryPath"])
        XCTAssertFalse(post.rawText.contains("/"))

        world.posts.removeAll()
        let directory = try makeDirectory("T3-MAP-DIR-MARKER")
        let mapped = await run(["projects", "map", "--project-id", t3Project, "--directory", directory.path, "--json"])
        XCTAssertEqual(mapped.code, 0, mapped.stdout + mapped.stderr)
        let put = try XCTUnwrap(world.posts.first { $0.method == "PUT" && $0.path.hasPrefix("/api/v1/device-projects/") })
        XCTAssertEqual(put.body?["baseGeneration"] as? String, "0")
        XCTAssertEqual(put.body?["deviceId"] as? String, t3Device)
        XCTAssertEqual(put.body?["projectId"] as? String, t3Project)
        XCTAssertNil(put.body?["directoryPath"])
        XCTAssertNil(put.body?["directory"])
        XCTAssertNil(put.body?["path"])
        XCTAssertFalse(put.rawText.contains("T3-MAP-DIR-MARKER"))
        XCTAssertFalse(world.posts.contains { $0.path.contains("/desired-state") })
        XCTAssertEqual(try dataObject(mapped)["localSaved"] as? Bool, true)
        XCTAssertEqual(try dataObject(mapped)["serverSaved"] as? Bool, true)
        let saved = try LocalCheckoutStore(directory: runtime.paths.projectMappingDirectory).checkout(projectID: t3Project)
        XCTAssertEqual(saved?.directoryPath, directory.standardizedFileURL.path)

        world.deviceProjectID = saved?.deviceProjectID
        world.localInstanceID = saved?.localInstanceID
        world.mappingGeneration = "4"
        world.posts.removeAll()
        let remapped = await run(["projects", "map", "--project-id", t3Project, "--directory", directory.path, "--json"])
        XCTAssertEqual(remapped.code, 0, remapped.stdout + remapped.stderr)
        let again = try XCTUnwrap(world.posts.first { $0.method == "PUT" })
        XCTAssertEqual(again.body?["baseGeneration"] as? String, "4")
        XCTAssertFalse(again.rawText.contains("T3-MAP-DIR-MARKER"))
        XCTAssertTrue(world.posts.contains { $0.path.contains("/desired-state") })

        let before = try Data(contentsOf: runtime.paths.projectMappingDirectory.appendingPathComponent("checkouts.json"))
        XCTAssertEqual(chmod(runtime.paths.applicationSupport.path, 0o555), 0)
        defer { _ = chmod(runtime.paths.applicationSupport.path, 0o700) }
        world.posts.removeAll()
        let partial = await run(["projects", "map", "--project-id", t3Project, "--directory", directory.path, "--json"])
        XCTAssertEqual(partial.code, 5, partial.stdout + partial.stderr)
        let details = try errorDetails(partial)
        XCTAssertEqual(details["serverSaved"] as? Bool, true)
        XCTAssertEqual(details["localSaved"] as? Bool, false)
        XCTAssertTrue(world.posts.contains { $0.method == "PUT" })
        XCTAssertTrue(world.posts.filter { $0.method == "PUT" }.allSatisfy { !$0.rawText.contains("T3-MAP-DIR-MARKER") })
        XCTAssertEqual(try Data(contentsOf: runtime.paths.projectMappingDirectory.appendingPathComponent("checkouts.json")), before)
        var info = stat()
        XCTAssertEqual(lstat(runtime.paths.applicationSupport.path, &info), 0)
        XCTAssertEqual(mode_t(info.st_mode) & 0o777, 0o555)
    }

    func testUnsafeCheckoutIsNotSent() async throws {
        let directory = try makeDirectory("T3-MAP-DIR-MARKER")
        let support = runtime.paths.applicationSupport
        let outside = support.appendingPathComponent("outside.json")
        let original = Data("[]".utf8)
        try original.write(to: outside)
        try FileManager.default.createSymbolicLink(at: support.appendingPathComponent("checkouts.json"), withDestinationURL: outside)
        let result = await run(["projects", "map", "--project-id", t3Project, "--directory", directory.path, "--json"])
        XCTAssertEqual(result.code, 2, result.stdout + result.stderr)
        XCTAssertFalse(world.posts.contains { $0.method == "PUT" })
        XCTAssertEqual(try Data(contentsOf: outside), original)
        var info = stat()
        XCTAssertEqual(lstat(support.appendingPathComponent("checkouts.json").path, &info), 0)
        XCTAssertEqual(mode_t(info.st_mode) & S_IFMT, S_IFLNK)
    }

    func testProfileDoesNotClaimRuntimeVerification() async throws {
        let put = await run([
            "devices", "profile-put", "--profile-id", t3Profile, "--product", "claude", "--surface", "user",
            "--version", "1", "--adapter-version", "0", "--support", "native", "--json",
        ])
        XCTAssertEqual(put.code, 0, put.stdout + put.stderr)
        let body = try XCTUnwrap(world.posts.first { $0.method == "PUT" }?.body)
        XCTAssertEqual(body["runtimeVerified"] as? Bool, false)
        XCTAssertEqual(body["baseGeneration"] as? String, "0")
        XCTAssertEqual(try dataObject(put)["requestedRuntimeVerified"] as? Bool, false)
        XCTAssertEqual(try dataObject(put)["verifiedByCommand"] as? Bool, false)
        XCTAssertTrue(world.posts.contains { $0.path.contains("/desired-state") })

        world.posts.removeAll()
        world.skipDesired = true
        let explicit = await run([
            "devices", "profile-put", "--profile-id", t3Profile, "--product", "claude", "--surface", "user",
            "--version", "1", "--adapter-version", "0", "--support", "native", "--base-generation", "3", "--json",
        ])
        XCTAssertEqual(explicit.code, 0, explicit.stdout)
        XCTAssertEqual(world.posts.first { $0.method == "PUT" }?.body?["baseGeneration"] as? String, "3")
        XCTAssertEqual(world.posts.first { $0.method == "PUT" }?.body?["runtimeVerified"] as? Bool, false)
        XCTAssertFalse(world.posts.contains { $0.path.contains("/desired-state") })

        world.skipDesired = false
        world.posts.removeAll()
        world.profileRuntimeVerified = true
        let listed = await run(["devices", "profiles", "--json"])
        XCTAssertEqual(listed.code, 0, listed.stdout)
        let rows = try dataArray(listed)
        XCTAssertEqual(rows.first?["runtimeVerified"] as? Bool, true)
        XCTAssertEqual(rows.first?["verifiedByCommand"] as? Bool, false)
        let desired = await run(["devices", "desired-state", "--json"])
        XCTAssertEqual(desired.code, 0, desired.stdout)
        XCTAssertEqual(try dataObject(desired)["installed"] as? Bool, false)
        XCTAssertEqual(try dataObject(desired)["deployStatus"] as? Bool, false)
    }

    func testBindingListRestartsAStaleCursorAndDoesNotTurnThePage() async throws {
        let missing = await run(["bindings", "list", "--cursor", "2", "--json"])
        XCTAssertEqual(missing.code, 2, missing.stdout)
        XCTAssertTrue(world.posts.isEmpty)

        world.staleLists = 1
        world.listGeneration = "1"
        world.nextCursor = "9"
        let restarted = await run(["bindings", "list", "--cursor", "2", "--snapshot-cursor", "8", "--asset-id", t3Asset, "--include-deleted", "--json"])
        XCTAssertEqual(restarted.code, 0, restarted.stdout + restarted.stderr)
        let lists = world.posts.filter { $0.method == "GET" && $0.path == "/api/v1/bindings" }
        XCTAssertEqual(lists.count, 2)
        XCTAssertEqual(lists[0].query["cursor"], "2")
        XCTAssertEqual(lists[0].query["snapshotCursor"], "8")
        XCTAssertEqual(lists[0].query["assetId"], t3Asset)
        XCTAssertEqual(lists[0].query["includeDeleted"], "true")
        XCTAssertNil(lists[1].query["cursor"])
        XCTAssertNil(lists[1].query["snapshotCursor"])
        XCTAssertEqual(try dataObject(restarted)["restarted"] as? Bool, true)
        let items = try XCTUnwrap(try dataObject(restarted)["items"] as? [[String: Any]])
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0]["id"] as? String, t3Binding)
        XCTAssertEqual(items[0]["installed"] as? Bool, false)

        world.posts.removeAll()
        world.staleLists = 0
        world.nextCursor = "3"
        let page = await run(["bindings", "list", "--cursor", "2", "--snapshot-cursor", "8", "--json"])
        XCTAssertEqual(page.code, 0, page.stdout)
        XCTAssertEqual(world.posts.filter { $0.path == "/api/v1/bindings" }.count, 1)
        XCTAssertEqual(try dataObject(page)["nextCursor"] as? String, "3")
        XCTAssertEqual(try dataObject(page)["restarted"] as? Bool, false)
    }

    func testBindingMutationsDoNotClaimFilesChanged() async throws {
        world.listGeneration = "2"
        let mismatch = await run(["bindings", "remove", "--id", t3Binding, "--generation", "1", "--json"])
        XCTAssertEqual(mismatch.code, 4, mismatch.stdout + mismatch.stderr)
        XCTAssertFalse(world.posts.contains { $0.method == "DELETE" })

        world.posts.removeAll()
        world.tombstoned = true
        world.listGeneration = "1"
        let tombstone = await run(["bindings", "remove", "--id", t3Binding, "--generation", "1", "--json"])
        XCTAssertEqual(tombstone.code, 2, tombstone.stdout + tombstone.stderr)
        XCTAssertFalse(world.posts.contains { $0.method == "DELETE" })
        let tombstoneMessage = try errorObject(tombstone)["message"] as? String
        XCTAssertTrue(tombstoneMessage?.contains("没有卸载") == true)

        world.posts.removeAll()
        world.tombstoned = false
        let removed = await run(["bindings", "remove", "--id", t3Binding, "--generation", "1"])
        XCTAssertEqual(removed.code, 0, removed.stdout + removed.stderr)
        let deleted = try XCTUnwrap(world.posts.first { $0.method == "DELETE" })
        XCTAssertEqual(deleted.headers["If-Match"], "\"1\"")
        XCTAssertTrue(removed.stdout.contains("没有卸载"))

        world.posts.removeAll()
        let legacy = await run(["bindings", "remove", "--id", t3Binding])
        XCTAssertEqual(legacy.code, 0, legacy.stdout)
        XCTAssertNil(world.posts.first { $0.method == "DELETE" }?.headers["If-Match"])
        XCTAssertFalse(world.posts.contains { $0.method == "GET" && $0.path == "/api/v1/bindings/\(t3Binding)" })
        XCTAssertTrue(legacy.stdout.contains("没有卸载"))

        world.posts.removeAll()
        world.targets = [t3Target("claude", "user", "skill")]
        let last = await run(["bindings", "remove-target", "--id", t3Binding, "--index", "0"])
        XCTAssertEqual(last.code, 0, last.stdout + last.stderr)
        XCTAssertTrue(world.posts.contains { $0.method == "DELETE" })
        XCTAssertFalse(world.posts.contains { $0.method == "PATCH" })
        XCTAssertTrue(last.stdout.contains("没有卸载"))

        world.posts.removeAll()
        world.targets = [t3Target("claude", "user", "skill"), t3Target("codex", "project", "native-slot")]
        let kept = await run(["bindings", "remove-target", "--id", t3Binding, "--index", "0", "--json"])
        XCTAssertEqual(kept.code, 0, kept.stdout + kept.stderr)
        let patched = try XCTUnwrap(world.posts.first { $0.method == "PATCH" })
        let targets = try XCTUnwrap(patched.body?["targets"] as? [[String: Any]])
        XCTAssertEqual(targets.count, 1)
        XCTAssertEqual(targets[0]["product"] as? String, "codex")
        XCTAssertEqual(targets[0]["nativeEntry"] as? String, "native-slot")
        XCTAssertFalse(world.posts.contains { $0.method == "DELETE" })

        world.posts.removeAll()
        world.targets = [t3Target("future-agent", "user", "preserve-me")]
        let blocked = await run(["bindings", "update", "--id", t3Binding, "--generation", "1", "--enabled", "true", "--json"])
        XCTAssertEqual(blocked.code, 2, blocked.stdout)
        XCTAssertFalse(world.posts.contains { $0.method == "PATCH" })
        world.posts.removeAll()
        let disabled = await run(["bindings", "update", "--id", t3Binding, "--generation", "1", "--enabled", "false"])
        XCTAssertEqual(disabled.code, 0, disabled.stdout + disabled.stderr)
        XCTAssertEqual(world.posts.first { $0.method == "PATCH" }?.body?["enabled"] as? Bool, false)
        XCTAssertNil(world.posts.first { $0.method == "PATCH" }?.body?["targets"])
        XCTAssertTrue(disabled.stdout.contains("没有改变"))

        world.posts.removeAll()
        world.targets = [t3Target("claude", "user", "skill")]
        world.revisionAsset = t3OtherAsset
        let pinned = await run(["bindings", "update", "--id", t3Binding, "--generation", "1", "--selector", "pinned", "--revision-id", t3Revision, "--json"])
        XCTAssertEqual(pinned.code, 2, pinned.stdout + pinned.stderr)
        XCTAssertTrue(world.posts.contains { $0.path.contains("/revisions/\(t3Revision)") })
        XCTAssertFalse(world.posts.contains { $0.method == "PATCH" })
        XCTAssertTrue((try errorObject(pinned)["message"] as? String)?.contains("不属于") == true)
    }

    func testSubscribeIsSeparateFromCreateAndDoesNotInstall() async throws {
        world.subscriptionStatus = 409
        let partial = await run([
            "bindings", "add", "--asset-id", t3Asset, "--scope", "user", "--generation", "0", "--product", "claude",
            "--surface", "user", "--native-entry", "skill", "--subscribe-this-device", "--json",
        ])
        XCTAssertEqual(partial.code, 4, partial.stdout + partial.stderr)
        XCTAssertEqual(world.posts.filter { $0.method == "POST" && $0.path == "/api/v1/bindings" }.count, 1)
        let details = try errorDetails(partial)
        XCTAssertEqual(details["bindingCreated"] as? Bool, true)
        XCTAssertEqual(details["bindingId"] as? String, t3Binding)
        XCTAssertEqual(details["subscribed"] as? Bool, false)
        XCTAssertEqual(details["installed"] as? Bool, false)
        XCTAssertEqual(details["filesChanged"] as? Bool, false)
        XCTAssertTrue((details["retry"] as? String)?.contains("bindings subscribe --id \(t3Binding)") == true)

        world.posts.removeAll()
        world.subscriptionStatus = 200
        let subscribed = await run(["bindings", "subscribe", "--id", t3Binding, "--json"])
        XCTAssertEqual(subscribed.code, 0, subscribed.stdout + subscribed.stderr)
        let put = try XCTUnwrap(world.posts.first { $0.method == "PUT" && $0.path.contains("/subscriptions/") })
        XCTAssertEqual(put.body?["baseGeneration"] as? String, "0")
        XCTAssertEqual(put.body?["enabled"] as? Bool, true)
        XCTAssertEqual(put.body?["tombstone"] as? Bool, false)
        XCTAssertEqual(put.body?["localInstanceIds"] as? [String], [t3Device])
        XCTAssertEqual(try dataObject(subscribed)["installed"] as? Bool, false)
        XCTAssertEqual(try dataObject(subscribed)["filesChanged"] as? Bool, false)
        XCTAssertFalse(world.posts.contains { $0.method == "POST" && $0.path == "/api/v1/bindings" })

        world.posts.removeAll()
        world.subscriptionGeneration = "3"
        let closed = await run(["bindings", "unsubscribe", "--id", t3Binding])
        XCTAssertEqual(closed.code, 0, closed.stdout + closed.stderr)
        let off = try XCTUnwrap(world.posts.first { $0.method == "PUT" && $0.path.contains("/subscriptions/") })
        XCTAssertEqual(off.body?["enabled"] as? Bool, false)
        XCTAssertEqual(off.body?["tombstone"] as? Bool, false)
        XCTAssertEqual(off.body?["baseGeneration"] as? String, "3")
        XCTAssertTrue(closed.stdout.contains("没有卸载"))

        world.posts.removeAll()
        world.scope = "project"
        world.projectID = t3Project
        world.subscriptionGeneration = nil
        let unmapped = await run(["bindings", "subscribe", "--id", t3Binding, "--json"])
        XCTAssertEqual(unmapped.code, 2, unmapped.stdout + unmapped.stderr)
        XCTAssertFalse(world.posts.contains { $0.path.contains("/subscriptions/") })
        XCTAssertTrue((try errorObject(unmapped)["message"] as? String)?.contains("先为这个项目选择本机目录") == true)
    }

    func testBindingsGetReadsOneBindingAndDoesNotUninstall() async throws {
        world.posts.removeAll()
        let missing = await run(["bindings", "get", "--json"])
        XCTAssertEqual(missing.code, 2, missing.stdout + missing.stderr)
        XCTAssertTrue(world.posts.isEmpty)

        let got = await run(["bindings", "get", "--id", t3Binding, "--json"])
        XCTAssertEqual(got.code, 0, got.stdout + got.stderr)
        XCTAssertEqual(try dataObject(got)["id"] as? String, t3Binding)
        XCTAssertEqual(try dataObject(got)["generation"] as? String, "1")
        XCTAssertEqual(world.posts.filter { $0.method == "GET" && $0.path == "/api/v1/bindings/\(t3Binding)" }.count, 1)
        XCTAssertFalse(world.posts.contains { $0.method == "DELETE" || $0.method == "PATCH" || $0.method == "POST" })
        let plain = await run(["bindings", "get", "--id", t3Binding])
        XCTAssertEqual(plain.code, 0, plain.stdout + plain.stderr)
        XCTAssertTrue(plain.stdout.contains("不会卸载"))
    }

    func testInventoryMutationsRemoveRevokeAndHistoryStayLocal() async throws {
        let config = try makeDirectory("claude-config")
        let added = await run(["inventory", "profiles", "--action", "add", "--product", "claude", "--directory", config.path, "--json"])
        XCTAssertEqual(added.code, 0, added.stdout + added.stderr)
        let profiles = try dataArray(await run(["inventory", "profiles", "--json"]))
        let profileID = try XCTUnwrap(profiles.first?["id"] as? String)
        let removedProfile = await run(["inventory", "profiles", "--action", "remove", "--id", profileID, "--json"])
        XCTAssertEqual(removedProfile.code, 0, removedProfile.stdout + removedProfile.stderr)
        let profilesAfter = try dataArray(await run(["inventory", "profiles", "--json"]))
        XCTAssertEqual(profilesAfter.count, 0)

        let projectDir = try makeDirectory("project-dir")
        let projectAdded = await run(["inventory", "projects", "--action", "add", "--directory", projectDir.path, "--json"])
        XCTAssertEqual(projectAdded.code, 0, projectAdded.stdout + projectAdded.stderr)
        let projects = try dataArray(await run(["inventory", "projects", "--json"]))
        let projectID = try XCTUnwrap(projects.first?["id"] as? String)
        let projectRemoved = await run(["inventory", "projects", "--action", "remove", "--id", projectID, "--json"])
        XCTAssertEqual(projectRemoved.code, 0, projectRemoved.stdout + projectRemoved.stderr)
        let projectsAfter = try dataArray(await run(["inventory", "projects", "--json"]))
        XCTAssertEqual(projectsAfter.count, 0)

        let manifest = home.appendingPathComponent("history.json")
        try Data("{}\n".utf8).write(to: manifest)
        let historyAdded = await run(["inventory", "history", "--action", "add", "--file", manifest.path, "--json"])
        XCTAssertEqual(historyAdded.code, 0, historyAdded.stdout + historyAdded.stderr)
        let historyListed = try stringData(await run(["inventory", "history", "--json"]))
        XCTAssertEqual(historyListed, [manifest.path])
        let historyRemoved = await run(["inventory", "history", "--action", "remove", "--file", manifest.path, "--json"])
        XCTAssertEqual(historyRemoved.code, 0, historyRemoved.stdout + historyRemoved.stderr)
        let historyAfter = try stringData(await run(["inventory", "history", "--json"]))
        XCTAssertEqual(historyAfter, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: manifest.path))

        let extra = try makeDirectory("extra-root")
        let rootAdded = await run(["inventory", "roots", "--action", "add", "--directory", extra.path, "--json"])
        XCTAssertEqual(rootAdded.code, 0, rootAdded.stdout + rootAdded.stderr)
        let stored = try String(contentsOf: runtime.paths.inventoryConfigurationFile, encoding: .utf8)
        XCTAssertTrue(stored.contains("extra-root"))
        let bare = await run(["inventory", "roots", "--action", "revoke", "--json"])
        XCTAssertEqual(bare.code, 2, bare.stdout + bare.stderr)
        let revoked = await run(["inventory", "roots", "--action", "revoke", "--directory", extra.path, "--json"])
        XCTAssertEqual(revoked.code, 0, revoked.stdout + revoked.stderr)
        let afterRevoke = try String(contentsOf: runtime.paths.inventoryConfigurationFile, encoding: .utf8)
        XCTAssertFalse(afterRevoke.contains("extra-root"))

        let restored = await run(["inventory", "profiles", "--action", "add", "--product", "claude", "--directory", config.path, "--json"])
        XCTAssertEqual(restored.code, 0, restored.stdout + restored.stderr)
        let roots = try dataArray(await run(["inventory", "roots", "--json"]))
        let skillsID = try XCTUnwrap(roots.first { ($0["directory"] as? String)?.hasSuffix("/skills") == true }?["id"] as? String)
        let granted = await run(["inventory", "roots", "--action", "authorize", "--id", skillsID, "--json"])
        XCTAssertEqual(granted.code, 0, granted.stdout + granted.stderr)
        let authorized = try dataArray(await run(["inventory", "roots", "--json"]))
        XCTAssertEqual(authorized.first { ($0["id"] as? String) == skillsID }?["authorized"] as? Bool, true)
        let revokedID = await run(["inventory", "roots", "--action", "revoke", "--id", skillsID, "--json"])
        XCTAssertEqual(revokedID.code, 0, revokedID.stdout + revokedID.stderr)
        let afterID = try dataArray(await run(["inventory", "roots", "--json"]))
        XCTAssertEqual(afterID.first { ($0["id"] as? String) == skillsID }?["authorized"] as? Bool, false)
        let still = try dataArray(await run(["inventory", "profiles", "--json"]))
        XCTAssertEqual(still.count, 1)
        XCTAssertTrue(world.posts.isEmpty)
    }

    func testInventoryRevokesMissingPathsAndSetsProfileVersion() async throws {
        let config = try makeDirectory("claude-config")
        let added = await run(["inventory", "profiles", "--action", "add", "--product", "claude", "--directory", config.path, "--version", "1", "--json"])
        XCTAssertEqual(added.code, 0, added.stdout + added.stderr)
        let again = await run(["inventory", "profiles", "--action", "add", "--product", "claude", "--directory", config.path, "--version", "9", "--json"])
        XCTAssertEqual(again.code, 0, again.stdout + again.stderr)
        let profiles = try dataArray(await run(["inventory", "profiles", "--json"]))
        let profile = try XCTUnwrap(profiles.first)
        XCTAssertEqual(profile["version"] as? String, "1")
        let profileID = try XCTUnwrap(profile["id"] as? String)
        let roots = try dataArray(await run(["inventory", "roots", "--json"]))
        let skillsID = try XCTUnwrap(roots.first { ($0["directory"] as? String)?.hasSuffix("/skills") == true }?["id"] as? String)
        let granted = await run(["inventory", "roots", "--action", "authorize", "--id", skillsID, "--json"])
        XCTAssertEqual(granted.code, 0, granted.stdout + granted.stderr)

        let changed = await run(["inventory", "profiles", "--action", "set-version", "--id", profileID, "--version", "2", "--json"])
        XCTAssertEqual(changed.code, 0, changed.stdout + changed.stderr)
        let afterVersion = try dataArray(await run(["inventory", "profiles", "--json"]))
        XCTAssertEqual(afterVersion.first?["id"] as? String, profileID)
        XCTAssertEqual(afterVersion.first?["version"] as? String, "2")
        let stillAuthorized = try dataArray(await run(["inventory", "roots", "--json"]))
        XCTAssertEqual(stillAuthorized.first { ($0["id"] as? String) == skillsID }?["authorized"] as? Bool, true)
        let missingVersion = await run(["inventory", "profiles", "--action", "set-version", "--id", profileID, "--json"])
        XCTAssertEqual(missingVersion.code, 2, missingVersion.stdout + missingVersion.stderr)
        let unknown = await run(["inventory", "profiles", "--action", "set-version", "--id", "missing-profile", "--version", "3", "--json"])
        XCTAssertEqual(unknown.code, 2, unknown.stdout + unknown.stderr)
        let cleared = await run(["inventory", "profiles", "--action", "set-version", "--id", profileID, "--clear-version", "--json"])
        XCTAssertEqual(cleared.code, 0, cleared.stdout + cleared.stderr)
        let afterClear = try dataArray(await run(["inventory", "profiles", "--json"]))
        XCTAssertEqual(afterClear.first?["version"] as? String, "")
        let rootsAfterClear = try dataArray(await run(["inventory", "roots", "--json"]))
        XCTAssertEqual(rootsAfterClear.first { ($0["id"] as? String) == skillsID }?["authorized"] as? Bool, true)

        let kept = try makeDirectory("kept-root")
        let keptAdded = await run(["inventory", "roots", "--action", "add", "--directory", kept.path, "--json"])
        XCTAssertEqual(keptAdded.code, 0, keptAdded.stdout + keptAdded.stderr)
        let link = home.appendingPathComponent("kept-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: kept)
        let followed = await run(["inventory", "roots", "--action", "revoke", "--directory", link.path, "--json"])
        XCTAssertEqual(followed.code, 0, followed.stdout + followed.stderr)
        let afterLink = try String(contentsOf: runtime.paths.inventoryConfigurationFile, encoding: .utf8)
        XCTAssertTrue(afterLink.contains("kept-root"))

        let gone = try makeDirectory("gone-root")
        let goneAdded = await run(["inventory", "roots", "--action", "add", "--directory", gone.path, "--json"])
        XCTAssertEqual(goneAdded.code, 0, goneAdded.stdout + goneAdded.stderr)
        try FileManager.default.removeItem(at: gone)
        let revokedGone = await run(["inventory", "roots", "--action", "revoke", "--directory", gone.path, "--json"])
        XCTAssertEqual(revokedGone.code, 0, revokedGone.stdout + revokedGone.stderr)
        let afterGone = try String(contentsOf: runtime.paths.inventoryConfigurationFile, encoding: .utf8)
        XCTAssertFalse(afterGone.contains("gone-root"))
        XCTAssertTrue(afterGone.contains("kept-root"))

        let sealed = try makeDirectory("sealed")
        let hidden = sealed.appendingPathComponent("hidden-root", isDirectory: true)
        try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        defer { _ = chmod(sealed.path, 0o700) }
        let hiddenAdded = await run(["inventory", "roots", "--action", "add", "--directory", hidden.path, "--json"])
        XCTAssertEqual(hiddenAdded.code, 0, hiddenAdded.stdout + hiddenAdded.stderr)
        XCTAssertEqual(chmod(sealed.path, 0), 0)
        let revokedHidden = await run(["inventory", "roots", "--action", "revoke", "--directory", hidden.path, "--json"])
        XCTAssertEqual(chmod(sealed.path, 0o700), 0)
        XCTAssertEqual(revokedHidden.code, 0, revokedHidden.stdout + revokedHidden.stderr)
        let afterHidden = try String(contentsOf: runtime.paths.inventoryConfigurationFile, encoding: .utf8)
        XCTAssertFalse(afterHidden.contains("hidden-root"))

        let stay = home.appendingPathComponent("stay.json")
        let missing = home.appendingPathComponent("missing.json")
        try Data("{}\n".utf8).write(to: stay)
        try Data("{}\n".utf8).write(to: missing)
        let stayAdded = await run(["inventory", "history", "--action", "add", "--file", stay.path, "--json"])
        XCTAssertEqual(stayAdded.code, 0, stayAdded.stdout + stayAdded.stderr)
        let missingAdded = await run(["inventory", "history", "--action", "add", "--file", missing.path, "--json"])
        XCTAssertEqual(missingAdded.code, 0, missingAdded.stdout + missingAdded.stderr)
        try FileManager.default.removeItem(at: missing)
        let removedMissing = await run(["inventory", "history", "--action", "remove", "--file", missing.path, "--json"])
        XCTAssertEqual(removedMissing.code, 0, removedMissing.stdout + removedMissing.stderr)
        let historyLeft = try stringData(await run(["inventory", "history", "--json"]))
        XCTAssertEqual(historyLeft, [stay.path])
        XCTAssertTrue(FileManager.default.fileExists(atPath: stay.path))
        XCTAssertTrue(world.posts.isEmpty)
    }

    func testInventoryScanDoesNotWriteAuthorizeOrUpload() async throws {
        let config = try makeDirectory("claude-config")
        let skills = config.appendingPathComponent("skills", isDirectory: true)
        for folder in ["review-a", "review-b"] {
            let file = skills.appendingPathComponent("\(folder)/SKILL.md")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try skillText(name: "review").write(to: file)
        }
        let outside = try makeDirectory("outside")
        let secret = outside.appendingPathComponent("SKILL.md")
        try skillText(name: "secret").write(to: secret)
        try FileManager.default.createSymbolicLink(at: skills.appendingPathComponent("linked"), withDestinationURL: outside)
        let extra = try makeDirectory("extra-root")
        try skillText(name: "extra").write(to: extra.appendingPathComponent("SKILL.md"))

        let unknown = await run(["inventory", "profiles", "--action", "add", "--product", "widget", "--directory", config.path, "--json"])
        XCTAssertEqual(unknown.code, 2, unknown.stdout + unknown.stderr)
        XCTAssertFalse(FileManager.default.fileExists(atPath: runtime.paths.inventoryConfigurationFile.path))

        let link = home.appendingPathComponent("root-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: extra)
        let escaped = await run(["inventory", "roots", "--action", "add", "--directory", link.path, "--json"])
        XCTAssertEqual(escaped.code, 2, escaped.stdout + escaped.stderr)
        XCTAssertFalse(FileManager.default.fileExists(atPath: runtime.paths.inventoryConfigurationFile.path))

        let added = await run(["inventory", "profiles", "--action", "add", "--product", "claude", "--directory", config.path, "--json"])
        XCTAssertEqual(added.code, 0, added.stdout + added.stderr)
        XCTAssertEqual(try dataObject(added)["authorizedRootCount"] as? Int, 0)
        let projectAdded = await run(["inventory", "projects", "--action", "add", "--directory", extra.path, "--json"])
        XCTAssertEqual(projectAdded.code, 0, projectAdded.stdout)
        XCTAssertEqual(try dataObject(projectAdded)["authorizedRootCount"] as? Int, 0)

        let before = try treeBytes(home)
        let idle = await run(["inventory", "scan", "--json"])
        XCTAssertEqual(idle.code, 0, idle.stdout + idle.stderr)
        XCTAssertEqual(try dataObject(idle)["scanned"] as? Bool, false)
        XCTAssertEqual(try dataObject(idle)["filesChanged"] as? Bool, false)
        XCTAssertEqual(try dataObject(idle)["uploaded"] as? Bool, false)
        XCTAssertEqual(try dataObject(idle)["adopted"] as? Bool, false)
        XCTAssertTrue(world.posts.isEmpty)
        XCTAssertEqual(try treeBytes(home), before)

        let denied = await run(["inventory", "roots", "--action", "authorize", "--id", "not-a-root", "--json"])
        XCTAssertEqual(denied.code, 2, denied.stdout)
        let roots = try dataArray(await run(["inventory", "roots", "--json"]))
        XCTAssertTrue(roots.allSatisfy { $0["authorized"] as? Bool == false })
        XCTAssertTrue(roots.allSatisfy { $0["readerVerifiedMeansExecution"] as? Bool == false })
        let skillsID = try XCTUnwrap(roots.first { ($0["directory"] as? String)?.hasSuffix("/skills") == true }?["id"] as? String)
        let granted = await run(["inventory", "roots", "--action", "authorize", "--id", skillsID, "--json"])
        XCTAssertEqual(granted.code, 0, granted.stdout)
        XCTAssertEqual(try dataObject(granted)["authorizedRootCount"] as? Int, 1)

        let digestBefore = SHA256.hash(data: try Data(contentsOf: skills.appendingPathComponent("review-a/SKILL.md")))
        let scannedTree = try treeBytes(config)
        let scanned = await run(["inventory", "scan", "--json"])
        XCTAssertEqual(scanned.code, 0, scanned.stdout + scanned.stderr)
        let report = try dataObject(scanned)
        XCTAssertEqual(report["scanned"] as? Bool, true)
        XCTAssertEqual(report["filesChanged"] as? Bool, false)
        XCTAssertEqual(report["uploaded"] as? Bool, false)
        XCTAssertEqual(report["adopted"] as? Bool, false)
        XCTAssertEqual(report["runtimeVerifiedMeansExecution"] as? Bool, false)
        XCTAssertEqual(SHA256.hash(data: try Data(contentsOf: skills.appendingPathComponent("review-a/SKILL.md"))), digestBefore)
        XCTAssertEqual(try treeBytes(config), scannedTree)
        XCTAssertEqual(try Data(contentsOf: secret), skillText(name: "secret"))
        XCTAssertTrue(world.posts.isEmpty)
        let duplicates = try XCTUnwrap(report["duplicateAssetIDs"] as? [String])
        XCTAssertEqual(duplicates.count, 2)

        let listed = await run(["inventory", "list", "--kind", "skill", "--status", "duplicate", "--query", "review", "--json"])
        XCTAssertEqual(listed.code, 0, listed.stdout + listed.stderr)
        XCTAssertEqual(try dataArray(listed).count, 2)
        let hidden = await run(["inventory", "list", "--query", "secret", "--json"])
        XCTAssertEqual(try dataArray(hidden).count, 0)
        let shown = await run(["inventory", "show", "--id", duplicates[0], "--json"])
        XCTAssertEqual(shown.code, 0, shown.stdout + shown.stderr)
        XCTAssertEqual(try dataObject(shown)["instances"] as? [[String: Any]] != nil, true)
        let instances = try XCTUnwrap(try dataObject(shown)["instances"] as? [[String: Any]])
        XCTAssertTrue(instances.allSatisfy { $0["runtimeVerifiedMeansExecution"] as? Bool == false })
        let profileID = try XCTUnwrap(roots.first?["profileID"] as? String)
        let byProfile = try dataArray(await run(["inventory", "list", "--profile", profileID, "--json"]))
        XCTAssertEqual(byProfile.count, 2)
        let otherProfile = try dataArray(await run(["inventory", "list", "--profile", "not-this-profile", "--json"]))
        XCTAssertEqual(otherProfile.count, 0)
        let commands = try dataArray(await run(["inventory", "list", "--kind", "command", "--json"]))
        XCTAssertEqual(commands.count, 0)
        let sourced = try dataArray(await run(["inventory", "list", "--source", "本机发现／未纳管", "--json"]))
        XCTAssertEqual(sourced.count, 2)
        let wrongSource = try dataArray(await run(["inventory", "list", "--source", "cloud", "--json"]))
        XCTAssertEqual(wrongSource.count, 0)
        let global = try dataArray(await run(["inventory", "list", "--project", "global", "--json"]))
        XCTAssertEqual(global.count, 2)
        let missingProject = try dataArray(await run(["inventory", "list", "--project", "missing-project", "--json"]))
        XCTAssertEqual(missingProject.count, 0)
        try writePrivate(runtime.paths.inventoryConfigurationFile, Data("{".utf8))
        let corrupt = await run(["inventory", "scan", "--json"])
        XCTAssertEqual(corrupt.code, 2, corrupt.stdout + corrupt.stderr)
        XCTAssertEqual(try Data(contentsOf: secret), skillText(name: "secret"))
        XCTAssertTrue(world.posts.isEmpty)
    }

    private func run(_ arguments: [String]) async -> CLIResult {
        let command = ["--base-url", "http://hub.test"] + arguments
        return await AgentHubCLI.run(
            arguments: command,
            environment: ["HOME": home.path, "AGENT_HUB_TOKEN": "pat-test", "AGENT_HUB_REQUEST_ID": "t3-test"],
            session: session,
            runtime: runtime
        )
    }

    private func makeDirectory(_ name: String) throws -> URL {
        let url = home.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func skillText(name: String) -> Data {
        Data("---\nname: \(name)\ndescription: Review the change.\n---\nInstructions\n".utf8)
    }

    private func treeBytes(_ root: URL) throws -> [String: Data] {
        var result: [String: Data] = [:]
        try walk(root, into: &result)
        return result
    }

    private func walk(_ url: URL, into result: inout [String: Data]) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return }
        let kind = mode_t(info.st_mode) & S_IFMT
        if kind == S_IFLNK {
            result[url.path] = Data(try FileManager.default.destinationOfSymbolicLink(atPath: url.path).utf8)
            return
        }
        if kind == S_IFREG {
            result[url.path] = try Data(contentsOf: url)
            return
        }
        if kind == S_IFDIR {
            for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                try walk(child, into: &result)
            }
        }
    }

    private func writePrivate(_ url: URL, _ data: Data) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = url.path.withCString { Darwin.open($0, O_CREAT | O_WRONLY | O_TRUNC | O_CLOEXEC, mode_t(0o600)) }
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { _ = Darwin.close(fd) }
        data.withUnsafeBytes { raw in _ = Darwin.write(fd, raw.baseAddress, raw.count) }
        XCTAssertEqual(Darwin.fchmod(fd, mode_t(0o600)), 0)
    }

    private func jsonObject(_ result: CLIResult) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
    }

    private func dataObject(_ result: CLIResult) throws -> [String: Any] {
        try XCTUnwrap(try jsonObject(result)["data"] as? [String: Any])
    }

    private func stringData(_ result: CLIResult) throws -> [String] {
        let object = try JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any]
        return try XCTUnwrap(object?["data"] as? [String])
    }

    private func dataArray(_ result: CLIResult) throws -> [[String: Any]] {
        try XCTUnwrap(try jsonObject(result)["data"] as? [[String: Any]])
    }

    private func errorObject(_ result: CLIResult) throws -> [String: Any] {
        try XCTUnwrap(try jsonObject(result)["error"] as? [String: Any])
    }

    private func errorDetails(_ result: CLIResult) throws -> [String: Any] {
        try XCTUnwrap(try errorObject(result)["details"] as? [String: Any])
    }
}

private let t3Account = "11111111-1111-4111-8111-111111111111"
private let t3Device = "22222222-2222-4222-8222-222222222222"
private let t3Project = "33333333-3333-4333-8333-333333333333"
private let t3Asset = "44444444-4444-4444-8444-444444444444"
private let t3Binding = "55555555-5555-4555-8555-555555555555"
private let t3Revision = "66666666-6666-4666-8666-666666666666"
private let t3OtherAsset = "77777777-7777-4777-8777-777777777777"
private let t3Profile = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
private let t3Subscription = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
private let t3Stamp = "2026-11-22T12:00:00.000Z"
private let t3Digest = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

private func t3Target(_ product: String, _ surface: String, _ entry: String) -> String {
    #"{"product":"\#(product)","surface":"\#(surface)","nativeEntry":"\#(entry)"}"#
}

private struct T3Post {
    var method: String
    var path: String
    var query: [String: String]
    var body: [String: Any]?
    var headers: [String: String]
    var rawText: String
}

private final class T3World: @unchecked Sendable {
    var posts: [T3Post] = []
    var projectNext: String? = "2"
    var deviceProjectID: String?
    var localInstanceID: String?
    var mappingGeneration = "4"
    var skipDesired = false
    var profileRuntimeVerified = false
    var staleLists = 0
    var listGeneration = "1"
    var nextCursor: String?
    var tombstoned = false
    var targets = [t3Target("claude", "user", "skill")]
    var scope = "user"
    var projectID: String?
    var revisionAsset = t3Asset
    var subscriptionStatus = 200
    var subscriptionGeneration: String?

    func handle(_ request: URLRequest) -> (Int, String) {
        let path = request.url?.path ?? ""
        let method = request.httpMethod ?? "GET"
        let raw = t3BodyData(request)
        let body = (try? JSONSerialization.jsonObject(with: raw) as? [String: Any]) ?? nil
        var query: [String: String] = [:]
        for item in URLComponents(url: request.url ?? URL(string: "http://hub.test")!, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            query[item.name] = item.value
        }
        var headers: [String: String] = [:]
        request.allHTTPHeaderFields?.forEach { headers[$0.key] = $0.value }
        posts.append(T3Post(method: method, path: path, query: query, body: body, headers: headers, rawText: String(decoding: raw, as: UTF8.self)))
        if path == "/api/v1/me" { return (200, t3Me) }
        if path == "/api/v1/projects" && method == "GET" {
            let next = projectNext.map { "\"\($0)\"" } ?? "null"
            return (200, #"{"items":[\#(t3ProjectJSON)],"nextCursor":\#(next)}"#)
        }
        if path == "/api/v1/projects" && method == "POST" { return (201, t3ProjectJSON) }
        if method == "PUT", path.hasPrefix("/api/v1/device-projects/") {
            let id = path.split(separator: "/").last.map(String.init) ?? t3Device
            let instance = body?["localInstanceId"] as? String ?? t3Device
            let project = body?["projectId"] as? String ?? t3Project
            let device = body?["deviceId"] as? String ?? t3Device
            return (200, t3DeviceProject(id: id, device: device, project: project, instance: instance, generation: "7"))
        }
        if path.contains("/desired-state") {
            if skipDesired { return (500, t3Error("UNAVAILABLE", "offline", "null")) }
            return (200, t3Desired)
        }
        if method == "PUT", path.contains("/agent-profiles/") {
            return (200, t3ProfileJSON(runtimeVerified: false))
        }
        if path == "/api/v1/bindings" && method == "GET" {
            if staleLists > 0 {
                staleLists -= 1
                return (409, t3Error("CONFLICT", "changed", #"{"reason":"BINDING_LIST_STALE"}"#))
            }
            return (200, t3Page)
        }
        if path == "/api/v1/bindings" && method == "POST" { return (201, t3BindingJSON(generation: "1")) }
        if path == "/api/v1/bindings/\(t3Binding)" && method == "GET" { return (200, t3BindingJSON(generation: listGeneration)) }
        if path == "/api/v1/bindings/\(t3Binding)" && method == "PATCH" { return (200, t3BindingJSON(generation: "2")) }
        if path == "/api/v1/bindings/\(t3Binding)" && method == "DELETE" { return (200, t3BindingJSON(generation: listGeneration)) }
        if method == "PUT", path.contains("/subscriptions/") {
            if subscriptionStatus != 200 { return (subscriptionStatus, t3Error("CONFLICT", "subscription conflict", "null")) }
            return (200, t3SubscriptionJSON(enabled: (body?["enabled"] as? Bool) ?? true, generation: (body?["baseGeneration"] as? String) ?? "1"))
        }
        if path.contains("/revisions/") { return (200, t3RevisionJSON(asset: revisionAsset)) }
        return (500, t3Error("UNAVAILABLE", "unhandled \(method) \(path)", "null"))
    }

    private var t3Desired: String {
        let mapping: String
        if let deviceProjectID, let localInstanceID {
            mapping = t3DeviceProject(id: deviceProjectID, device: t3Device, project: t3Project, instance: localInstanceID, generation: mappingGeneration)
        } else {
            mapping = ""
        }
        let profiles = profileRuntimeVerified || !skipDesired ? t3ProfileJSON(runtimeVerified: profileRuntimeVerified) : ""
        let profileList = (profileRuntimeVerified || posts.contains { $0.path.contains("agent-profiles") }) ? profiles : ""
        let mappings = mapping.isEmpty ? "[]" : "[\(mapping)]"
        let profileJSON = profileList.isEmpty ? "[]" : "[\(profileList)]"
        return """
        {"deviceId":"\(t3Device)","cursor":"0","generatedAt":"\(t3Stamp)","bindings":[],"subscriptions":[],"deviceProjects":\(mappings),"agentProfiles":\(profileJSON),"artifacts":[]}
        """
    }

    private var t3Page: String {
        let next = nextCursor.map { "\"\($0)\"" } ?? "null"
        let tombstone = tombstoned ? "\"\(t3Stamp)\"" : "null"
        let subscription: String
        if let subscriptionGeneration {
            subscription = t3SubscriptionJSON(enabled: true, generation: subscriptionGeneration)
        } else {
            subscription = "null"
        }
        return """
        {"items":[{"binding":\(t3BindingJSON(generation: listGeneration)),"tombstonedAt":\(tombstone),"resolvedRevisionId":null,"asset":null,"subscription":\(subscription)}],"nextCursor":\(next),"total":1,"deviceId":null,"snapshotCursor":"8"}
        """
    }

    private func t3BindingJSON(generation: String) -> String {
        let project = projectID.map { "\"\($0)\"" } ?? "null"
        return """
        {"id":"\(t3Binding)","assetId":"\(t3Asset)","scope":"\(scope)","projectId":\(project),"targets":[\(targets.joined(separator: ","))],"revisionSelector":{"kind":"followLatest","revisionId":null},"enabled":true,"generation":"\(generation)","requiredSemantics":null,"createdAt":"\(t3Stamp)","updatedAt":"\(t3Stamp)"}
        """
    }
}

private final class T3HTTP: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var world: T3World?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    static func install(_ world: T3World?) { self.world = world }
    override func startLoading() {
        guard let world = Self.world, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let stub = world.handle(request)
        guard let http = HTTPURLResponse(url: url, statusCode: stub.0, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(stub.1.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private let t3Me = """
{"account":{"id":"\(t3Account)","displayName":null,"createdAt":"\(t3Stamp)"},"devices":[{"id":"\(t3Device)","userId":"\(t3Account)","name":"cli-mac","credentialId":null,"lastSeenAt":null,"createdAt":"\(t3Stamp)"}]}
"""

private let t3ProjectJSON = """
{"id":"\(t3Project)","name":"Atlas","repositoryHint":null,"createdAt":"\(t3Stamp)","updatedAt":"\(t3Stamp)"}
"""

private func t3DeviceProject(id: String, device: String, project: String, instance: String, generation: String) -> String {
    """
    {"id":"\(id)","deviceId":"\(device)","projectId":"\(project)","localInstanceId":"\(instance)","generation":"\(generation)","createdAt":"\(t3Stamp)","updatedAt":"\(t3Stamp)"}
    """
}

private func t3ProfileJSON(runtimeVerified: Bool) -> String {
    """
    {"id":"\(t3Profile)","deviceId":"\(t3Device)","product":"claude","surface":"user","version":"1","adapterVersion":"0","generation":"1","support":"native","evidence":[],"runtimeVerified":\(runtimeVerified),"capabilitiesDigest":null,"createdAt":"\(t3Stamp)","updatedAt":"\(t3Stamp)"}
    """
}

private func t3SubscriptionJSON(enabled: Bool, generation: String) -> String {
    """
    {"id":"\(t3Subscription)","deviceId":"\(t3Device)","bindingId":"\(t3Binding)","localInstanceIds":["\(t3Device)"],"enabled":\(enabled),"generation":"\(generation)","tombstonedAt":null,"updatedAt":"\(t3Stamp)"}
    """
}

private func t3RevisionJSON(asset: String) -> String {
    """
    {"id":"\(t3Revision)","assetId":"\(asset)","kind":"prompt","baseRevisionId":null,"contentDigest":"\(t3Digest)","sourceObjectKey":null,"manifest":[],"content":{"kind":"prompt","description":"Review prompt","body":"Review","variables":[{"name":"topic","description":null,"required":true}]},"createdAt":"\(t3Stamp)"}
    """
}

private func t3Error(_ code: String, _ message: String, _ details: String) -> String {
    #"{"error":{"code":"\#(code)","message":"\#(message)","details":\#(details)}}"#
}

private func t3BodyData(_ request: URLRequest) -> Data {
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
