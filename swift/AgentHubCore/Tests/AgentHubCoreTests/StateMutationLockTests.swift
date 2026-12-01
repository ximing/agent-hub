import AgentHubContract
import Darwin
import Foundation
import XCTest
@testable import AgentHubCore

/// Two OS processes mutate one outbox or inventory file. An in-process actor is not this evidence.
final class StateMutationLockTests: XCTestCase {
    func testTwoProcessesKeepEveryDistinctOutboxEnqueue() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let binary = try probeBinary()
        let pair = try fixture.runPair(binary: binary, left: [
            "outbox-enqueue", "--home", fixture.home.path, "--prefix", "a", "--count", "40",
        ], right: [
            "outbox-enqueue", "--home", fixture.home.path, "--prefix", "b", "--count", "40",
        ])
        let snapshot = try ExternalMetadataOutboxStore(home: fixture.home).load()
        let ids = Set(snapshot.entries.map(\.id))
        XCTAssertEqual(snapshot.entries.count, 80)
        for index in 0..<40 {
            XCTAssertTrue(ids.contains("a-\(index)"))
            XCTAssertTrue(ids.contains("b-\(index)"))
        }
        XCTAssertNotEqual(pair.left, pair.right)
    }

    func testRevokeDoesNotEraseConcurrentEnqueuesOrRestoreTheRevokedInstallation() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = ExternalMetadataOutboxStore(home: fixture.home)
        try store.enqueue(try metadataEntry(id: "seed-entry", installationID: "seed-install"))
        try store.enqueue(try metadataEntry(id: "keep-entry", installationID: "keep-install"))
        let binary = try probeBinary()
        _ = try fixture.runPair(binary: binary, left: [
            "outbox-revoke", "--home", fixture.home.path, "--installation", "seed-install", "--repeat", "40",
        ], right: [
            "outbox-enqueue", "--home", fixture.home.path, "--prefix", "fresh", "--count", "40",
        ])
        let snapshot = try store.load()
        let ids = Set(snapshot.entries.map(\.id))
        XCTAssertFalse(ids.contains("seed-entry"))
        XCTAssertNil(snapshot.consents["seed-install"])
        XCTAssertTrue(ids.contains("keep-entry"))
        XCTAssertNotNil(snapshot.consents["keep-install"])
        XCTAssertEqual(snapshot.entries.filter { $0.id.hasPrefix("fresh-") }.count, 40)
        XCTAssertEqual(snapshot.consents["fresh-0"]?.accountID, "11111111-1111-4111-8111-111111111111")
    }

    func testDropDoesNotDeleteConcurrentEnqueuesOrRestoreTheDroppedEntry() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = ExternalMetadataOutboxStore(home: fixture.home)
        try store.enqueue(try metadataEntry(id: "drop-me", installationID: "drop-install"))
        try store.enqueue(try metadataEntry(id: "keep-entry", installationID: "keep-install"))
        let binary = try probeBinary()
        _ = try fixture.runPair(binary: binary, left: [
            "outbox-drop", "--home", fixture.home.path, "--entry", "drop-me", "--repeat", "40",
        ], right: [
            "outbox-enqueue", "--home", fixture.home.path, "--prefix", "added", "--count", "40",
        ])
        let snapshot = try store.load()
        let ids = Set(snapshot.entries.map(\.id))
        XCTAssertFalse(ids.contains("drop-me"))
        XCTAssertTrue(ids.contains("keep-entry"))
        XCTAssertEqual(snapshot.entries.filter { $0.id.hasPrefix("added-") }.count, 40)
        XCTAssertNil(snapshot.entries.first { $0.installationID == "drop-install" })
    }

    func testTwoProcessesAuthorizingDifferentRootsBothRemain() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let seeded = try fixture.seedClaudeProfile()
        let binary = try probeBinary()
        _ = try fixture.runPair(binary: binary, left: [
            "inventory-authorize", "--home", fixture.home.path, "--file", seeded.file.path, "--root", seeded.roots[0], "--repeat", "40",
        ], right: [
            "inventory-authorize", "--home", fixture.home.path, "--file", seeded.file.path, "--root", seeded.roots[1], "--repeat", "40",
        ])
        let state = try InventoryConfigurationStore(file: seeded.file).load(home: fixture.home)
        XCTAssertTrue(state.authorizedRootIDs.contains(seeded.roots[0]))
        XCTAssertTrue(state.authorizedRootIDs.contains(seeded.roots[1]))
        XCTAssertFalse(state.authorizedRootIDs.contains(seeded.roots[2]))
    }

    func testRevokingARootDoesNotDropAConcurrentReadRootOrRestoreAuthorization() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let seeded = try fixture.seedClaudeProfile()
        let store = InventoryConfigurationStore(file: seeded.file)
        try store.mutate(home: fixture.home) { state in
            InventoryConfigurationEditor.authorize(&state, rootIDs: [seeded.roots[0]])
        }
        let readRoot = fixture.home.appendingPathComponent("read-root", isDirectory: true)
        try FileManager.default.createDirectory(at: readRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let binary = try probeBinary()
        _ = try fixture.runPair(binary: binary, left: [
            "inventory-revoke", "--home", fixture.home.path, "--file", seeded.file.path, "--root", seeded.roots[0], "--repeat", "40",
        ], right: [
            "inventory-add-read-root", "--home", fixture.home.path, "--file", seeded.file.path, "--directory", readRoot.path, "--repeat", "40",
        ])
        let state = try store.load(home: fixture.home)
        XCTAssertFalse(state.authorizedRootIDs.contains(seeded.roots[0]))
        XCTAssertFalse(state.authorizedRootIDs.contains(seeded.roots[1]))
        XCTAssertTrue(state.additionalReadRoots.contains { $0.standardizedFileURL.path == readRoot.standardizedFileURL.path })
    }

    func testRefreshAfterRevokeDoesNotResurrectConsent() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = ExternalMetadataOutboxStore(home: fixture.home)
        try store.enqueue(try metadataEntry(id: "seed-entry", installationID: "seed-install"))
        let consent = try XCTUnwrap(try store.load().consents["seed-install"])
        let expected = ExternalMetadataAuthorization(installationID: "seed-install", serviceURL: consent.serviceURL,
            accountID: consent.accountID, generation: consent.generation)
        let binary = try probeBinary()
        let armed = fixture.root.appendingPathComponent("armed")
        let seen = fixture.root.appendingPathComponent("seen")
        let stop = fixture.root.appendingPathComponent("stop")
        let did = fixture.root.appendingPathComponent("did-revoke")
        let refresh = try fixture.start(binary, [
            "outbox-refresh", "--home", fixture.home.path, "--installation", "seed-install",
            "--armed", armed.path, "--seen", seen.path, "--stop", stop.path,
        ])
        XCTAssertTrue(waitForPath(armed))
        let revoke = try fixture.start(binary, [
            "outbox-revoke", "--home", fixture.home.path, "--installation", "seed-install", "--did", did.path,
        ])
        XCTAssertTrue(waitForPath(did))
        XCTAssertTrue(waitForPath(seen))
        XCTAssertTrue(FileManager.default.createFile(atPath: stop.path, contents: Data("stop\n".utf8)))
        let refreshResult = try fixture.finish(refresh)
        let revokeResult = try fixture.finish(revoke)
        XCTAssertEqual(refresh.process.terminationStatus, 0, refreshResult.stderr)
        XCTAssertEqual(revoke.process.terminationStatus, 0, revokeResult.stderr)
        XCTAssertNil(try store.load().consents["seed-install"])
        XCTAssertFalse(try store.refresh(try metadataEntry(id: "seed-entry", installationID: "seed-install"), expected: expected))
        let final = try store.load()
        XCTAssertNil(final.consents["seed-install"])
        XCTAssertFalse(final.entries.contains { $0.installationID == "seed-install" })
        XCTAssertGreaterThanOrEqual(final.revokedGenerations["seed-install"] ?? 0, consent.generation)
    }

    func testPruneKeepsACheckoutInstalledWhileTheLedgerLockIsHeld() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let store = LocalExternalSkillCheckoutStore(home: fixture.home)
        let orphan = Data("---\nname: sample-skill\ndescription: upstream\n---\nBody.\n".utf8)
        XCTAssertNil(ExternalCheckoutSync.remember(store: store, pluginID: "example-skills", externalID: "orphan", slug: "sample-skill",
            files: [LocalExternalSkillCheckoutFile(relativePath: "SKILL.md", data: orphan, executable: false)]))
        let orphanURL = fixture.home.appendingPathComponent(".agent-hub/external/example-skills/sample-skill/SKILL.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphanURL.path))
        let source = fixture.root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let body = Data("---\nname: other-skill\ndescription: upstream\n---\nBody.\n".utf8)
        try body.write(to: source.appendingPathComponent("SKILL.md"))
        let readFile = fixture.root.appendingPathComponent("read")
        let goFile = fixture.root.appendingPathComponent("go")
        let blocked = fixture.root.appendingPathComponent("blocked")
        let binary = try probeBinary()
        let prune = try fixture.start(binary, [
            "checkout-prune", "--home", fixture.home.path, "--state", state.path, "--read", readFile.path, "--go", goFile.path,
        ])
        XCTAssertTrue(waitForPath(readFile))
        let install = try fixture.start(binary, [
            "checkout-install", "--home", fixture.home.path, "--state", state.path, "--source", source.path,
            "--external", "external-b", "--blocked", blocked.path,
        ])
        XCTAssertTrue(waitForPath(blocked))
        XCTAssertTrue(FileManager.default.createFile(atPath: goFile.path, contents: Data("go\n".utf8)))
        let pruneResult = try fixture.finish(prune)
        let installResult = try fixture.finish(install)
        XCTAssertEqual(prune.process.terminationStatus, 0, pruneResult.stderr)
        XCTAssertEqual(install.process.terminationStatus, 0, installResult.stderr)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanURL.path))
        let kept = fixture.home.appendingPathComponent(".agent-hub/external/example-skills/other-skill/SKILL.md")
        XCTAssertEqual(try Data(contentsOf: kept), body)
        let records = try await ManagedInstallationStore(directory: state).records()
        XCTAssertTrue(records.contains { record in
            guard case .externalPlugin(let plugin, let external, _, _, _, _) = record.origin else { return false }
            return plugin == "example-skills" && external == "external-b"
        })
    }

    /// The CLI uninstall tail uses this locked read-then-delete. A second process reinstalls the same source while the lock is held.
    func testRemoveSourceKeepsACheckoutInstalledWhileTheLedgerLockIsHeld() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let store = LocalExternalSkillCheckoutStore(home: fixture.home)
        let orphan = Data("---\nname: sample-skill\ndescription: upstream\n---\nBody.\n".utf8)
        XCTAssertNil(ExternalCheckoutSync.remember(store: store, pluginID: "example-skills", externalID: "orphan", slug: "sample-skill",
            files: [LocalExternalSkillCheckoutFile(relativePath: "SKILL.md", data: orphan, executable: false)]))
        let stale = Data("---\nname: other-skill\ndescription: upstream\n---\nstale-before\n".utf8)
        XCTAssertNil(ExternalCheckoutSync.remember(store: store, pluginID: "example-skills", externalID: "external-b", slug: "other-skill",
            files: [LocalExternalSkillCheckoutFile(relativePath: "SKILL.md", data: stale, executable: false)]))
        let orphanURL = fixture.home.appendingPathComponent(".agent-hub/external/example-skills/sample-skill/SKILL.md")
        let source = fixture.root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let body = Data("---\nname: other-skill\ndescription: upstream\n---\nBody.\n".utf8)
        try body.write(to: source.appendingPathComponent("SKILL.md"))
        let readFile = fixture.root.appendingPathComponent("read")
        let goFile = fixture.root.appendingPathComponent("go")
        let blocked = fixture.root.appendingPathComponent("blocked")
        let binary = try probeBinary()
        let remove = try fixture.start(binary, [
            "checkout-remove-source", "--home", fixture.home.path, "--state", state.path,
            "--plugin", "example-skills", "--external", "external-b", "--read", readFile.path, "--go", goFile.path,
        ])
        XCTAssertTrue(waitForPath(readFile))
        let install = try fixture.start(binary, [
            "checkout-install", "--home", fixture.home.path, "--state", state.path, "--source", source.path,
            "--external", "external-b", "--blocked", blocked.path,
        ])
        XCTAssertTrue(waitForPath(blocked))
        XCTAssertTrue(FileManager.default.createFile(atPath: goFile.path, contents: Data("go\n".utf8)))
        let removeResult = try fixture.finish(remove)
        let installResult = try fixture.finish(install)
        XCTAssertEqual(remove.process.terminationStatus, 0, removeResult.stderr)
        XCTAssertEqual(install.process.terminationStatus, 0, installResult.stderr)
        XCTAssertNotEqual(removeResult.pid, installResult.pid)
        XCTAssertEqual(try Data(contentsOf: orphanURL), orphan)
        let kept = fixture.home.appendingPathComponent(".agent-hub/external/example-skills/other-skill/SKILL.md")
        XCTAssertEqual(try Data(contentsOf: kept), body)
        let records = try await ManagedInstallationStore(directory: state).records()
        XCTAssertTrue(records.contains { record in
            guard case .externalPlugin(let plugin, let external, _, _, _, _) = record.origin else { return false }
            return plugin == "example-skills" && external == "external-b"
        })
    }

    func testRemoveSourceFailsClosedWhenTheLedgerIsCorruptOrBusy() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let state = fixture.root.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let store = LocalExternalSkillCheckoutStore(home: fixture.home)
        let body = Data("---\nname: other-skill\ndescription: upstream\n---\nBody.\n".utf8)
        XCTAssertNil(ExternalCheckoutSync.remember(store: store, pluginID: "example-skills", externalID: "external-b", slug: "other-skill",
            files: [LocalExternalSkillCheckoutFile(relativePath: "SKILL.md", data: body, executable: false)]))
        let kept = fixture.home.appendingPathComponent(".agent-hub/external/example-skills/other-skill/SKILL.md")
        let ledger = state.appendingPathComponent("managed-installations.json")
        try Data("{".utf8).write(to: ledger)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: ledger.path)
        let corrupt = await ExternalCheckoutSync.coordinatedRemoveIfUnused(installationDirectory: state, store: store,
            pluginID: "example-skills", externalID: "external-b")
        XCTAssertTrue(corrupt.ledgerUnavailable)
        XCTAssertEqual(corrupt.removed, [])
        XCTAssertEqual(try Data(contentsOf: kept), body)

        try FileManager.default.removeItem(at: ledger)
        let held = try ManagedRecordFiles(directory: state).lock(blocking: true)
        defer { held.release() }
        let busy = await ExternalCheckoutSync.coordinatedRemoveIfUnused(installationDirectory: state, store: store,
            pluginID: "example-skills", externalID: "external-b", blocking: false)
        XCTAssertTrue(busy.ledgerUnavailable)
        XCTAssertEqual(busy.removed, [])
        XCTAssertEqual(try Data(contentsOf: kept), body)
    }

    func testHardLinkedStateLockDoesNotChangeTheSentinel() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let directory = fixture.home.appendingPathComponent("inventory-lock", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let sentinel = directory.appendingPathComponent("unrelated")
        let bytes = Data("sentinel-bytes".utf8)
        try bytes.write(to: sentinel)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: sentinel.path)
        let lock = directory.appendingPathComponent(".cli-state.lock")
        XCTAssertEqual(link(sentinel.path, lock.path), 0)
        let store = InventoryConfigurationStore(file: directory.appendingPathComponent("inventory.json"))
        XCTAssertThrowsError(try store.mutate(home: fixture.home) { _ in }) { error in
            XCTAssertEqual(error as? InventoryConfigurationError, .unsafe)
        }
        XCTAssertEqual(permissionBits(sentinel), 0o644)
        XCTAssertEqual(try Data(contentsOf: sentinel), bytes)
    }

    func testFifoStateLockDoesNotBlockOrChangeMode() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let directory = fixture.home.appendingPathComponent("inventory-fifo", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let lock = directory.appendingPathComponent(".cli-state.lock")
        XCTAssertEqual(mkfifo(lock.path, 0o644), 0)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: lock.path)
        let store = InventoryConfigurationStore(file: directory.appendingPathComponent("inventory.json"))
        let started = Date()
        XCTAssertThrowsError(try store.mutate(home: fixture.home) { _ in }) { error in
            XCTAssertEqual(error as? InventoryConfigurationError, .unsafe)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        XCTAssertEqual(permissionBits(lock), 0o644)
    }

    func testSymlinkedStateLockIsNotFollowed() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let directory = fixture.home.appendingPathComponent("inventory-link", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let sentinel = directory.appendingPathComponent("unrelated")
        let bytes = Data("sentinel-bytes".utf8)
        try bytes.write(to: sentinel)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: sentinel.path)
        let lock = directory.appendingPathComponent(".cli-state.lock")
        XCTAssertEqual(symlink(sentinel.path, lock.path), 0)
        let store = InventoryConfigurationStore(file: directory.appendingPathComponent("inventory.json"))
        XCTAssertThrowsError(try store.mutate(home: fixture.home) { _ in }) { error in
            XCTAssertEqual(error as? InventoryConfigurationError, .unsafe)
        }
        XCTAssertEqual(permissionBits(sentinel), 0o644)
        XCTAssertEqual(try Data(contentsOf: sentinel), bytes)
    }
}

private struct ChildResult {
    var pid: Int32
    var stdout: String
    var stderr: String
}

private struct Fixture {
    var root: URL
    var home: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("agent-hub-state-lock-\(UUID().uuidString)", isDirectory: true)
        home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }

    func seedClaudeProfile() throws -> (file: URL, roots: [String]) {
        let file = StatePaths(home: home).inventoryConfigurationFile
        let store = InventoryConfigurationStore(file: file)
        let config = home.appendingPathComponent(".claude", isDirectory: true)
        try store.mutate(home: home) { state in
            InventoryConfigurationEditor.addProfile(&state, product: .claude, directory: config, home: home, authorizeNewRoots: false)
        }
        let roots = try store.load(home: home).roots.map(\.id).sorted()
        if roots.count < 3 {
            throw NSError(domain: "StateMutationLockTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "claude profile produced \(roots.count) roots"])
        }
        return (file, roots)
    }

    func start(_ binary: String, _ arguments: [String]) throws -> RunningChild {
        try launch(binary, arguments)
    }

    func finish(_ child: RunningChild) throws -> ChildResult {
        child.process.waitUntilExit()
        return try collect(child)
    }

    func runPair(binary: String, left: [String], right: [String]) throws -> (left: Int32, right: Int32) {
        let token = UUID().uuidString
        let start = root.appendingPathComponent("start-\(token)")
        let readyLeft = root.appendingPathComponent("ready-left-\(token)")
        let readyRight = root.appendingPathComponent("ready-right-\(token)")
        let first = try launch(binary, left + ["--ready", readyLeft.path, "--start", start.path])
        let second = try launch(binary, right + ["--ready", readyRight.path, "--start", start.path])
        let deadline = Date().addingTimeInterval(20)
        while (!FileManager.default.fileExists(atPath: readyLeft.path) || !FileManager.default.fileExists(atPath: readyRight.path)), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        let ready = FileManager.default.fileExists(atPath: readyLeft.path) && FileManager.default.fileExists(atPath: readyRight.path)
        if ready {
            FileManager.default.createFile(atPath: start.path, contents: Data("go\n".utf8))
        } else {
            first.process.terminate()
            second.process.terminate()
        }
        first.process.waitUntilExit()
        second.process.waitUntilExit()
        let leftResult = try collect(first)
        let rightResult = try collect(second)
        if !ready {
            XCTFail("children did not reach the start barrier\n\(leftResult.stderr)\n\(rightResult.stderr)")
            return (0, 0)
        }
        XCTAssertEqual(first.process.terminationStatus, 0, leftResult.stderr)
        XCTAssertEqual(second.process.terminationStatus, 0, rightResult.stderr)
        XCTAssertNotEqual(leftResult.pid, rightResult.pid)
        XCTAssertNotEqual(leftResult.pid, Int32(ProcessInfo.processInfo.processIdentifier))
        XCTAssertNotEqual(rightResult.pid, Int32(ProcessInfo.processInfo.processIdentifier))
        return (leftResult.pid, rightResult.pid)
    }

    private func launch(_ binary: String, _ arguments: [String]) throws -> RunningChild {
        let child = RunningChild()
        child.process.executableURL = URL(fileURLWithPath: binary)
        child.process.arguments = arguments
        child.process.standardOutput = child.out
        child.process.standardError = child.err
        try child.process.run()
        return child
    }

    private func collect(_ child: RunningChild) throws -> ChildResult {
        let stdout = String(decoding: child.out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let stderr = String(decoding: child.err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard child.process.terminationStatus == 0 else {
            return ChildResult(pid: 0, stdout: stdout, stderr: stderr)
        }
        guard let line = stdout.split(separator: "\n").first(where: { $0.hasPrefix("ok pid=") }) else {
            XCTFail("missing pid line: \(stdout)")
            return ChildResult(pid: 0, stdout: stdout, stderr: stderr)
        }
        let pid = Int32(line.dropFirst("ok pid=".count)) ?? 0
        XCTAssertGreaterThan(pid, 0)
        return ChildResult(pid: pid, stdout: stdout, stderr: stderr)
    }
}

private final class RunningChild {
    let process = Process()
    let out = Pipe()
    let err = Pipe()
}

private func waitForPath(_ url: URL) -> Bool {
    let deadline = Date().addingTimeInterval(20)
    while !FileManager.default.fileExists(atPath: url.path) {
        if Date() > deadline { return false }
        Thread.sleep(forTimeInterval: 0.01)
    }
    return true
}

private func permissionBits(_ url: URL) -> Int {
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
          let mode = attributes[.posixPermissions] as? NSNumber else { return -1 }
    return mode.intValue
}

private func metadataEntry(id: String, installationID: String) throws -> ExternalMetadataEntry {
    let reference = try ExternalReference(
        pluginId: "example-skills", externalId: id, externalName: "sample",
        upstreamVersion: nil, expectedDigest: nil, locatorHints: [:])
    return ExternalMetadataEntry(
        id: id, installationID: installationID, identity: .localOnly,
        serviceURL: "https://example.test", accountID: "11111111-1111-4111-8111-111111111111",
        hubAssetID: nil, slug: "sample", title: "Sample", tags: [], note: "", reference: reference)
}

private func probeBinary() throws -> String {
    let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    if let found = findExecutable(named: "AgentHubStateProbe", under: packageRoot.appendingPathComponent(".build")) {
        return found
    }
    var executable = packageRoot
    for _ in 0..<8 {
        executable.deleteLastPathComponent()
        if let found = findExecutable(named: "AgentHubStateProbe", under: executable.appendingPathComponent(".build")) {
            return found
        }
    }
    throw NSError(domain: "StateMutationLockTests", code: 1, userInfo: [
        NSLocalizedDescriptionKey: "AgentHubStateProbe was not built. swift test should build it because AgentHubCoreTests depends on that executable target.",
    ])
}

private func findExecutable(named name: String, under root: URL) -> String? {
    guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isExecutableKey]) else {
        return nil
    }
    for case let url as URL in enumerator {
        var isDirectory: ObjCBool = false
        guard url.lastPathComponent == name,
              FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue,
              FileManager.default.isExecutableFile(atPath: url.path) else { continue }
        return url.path
    }
    return nil
}
