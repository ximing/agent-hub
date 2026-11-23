import AgentHubCore
import Darwin
import Foundation
import XCTest

final class LocalStateStoreTests: XCTestCase {
    private var directory: URL?

    override func tearDown() async throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
        directory = nil
    }

    func testMissingManifestIsRecoveryRequired() async throws {
        let directory = try makeDirectory()
        let store = LocalStateStore(directory: directory)
        let manifest = try await store.readManifest()
        guard case .recoveryRequired(.missing) = manifest else {
            return XCTFail("missing manifest must not look installed: \(manifest)")
        }
        let journal = try await store.readJournal()
        guard case .recoveryRequired(.missing) = journal else {
            return XCTFail("missing journal must not look empty: \(journal)")
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertFalse(names.contains(LocalStateStore.manifestFileName))
        XCTAssertFalse(names.contains(LocalStateStore.journalFileName))
    }

    func testCorruptManifestIsRecoveryRequired() async throws {
        let directory = try makeDirectory()
        let manifestURL = directory.appendingPathComponent(LocalStateStore.manifestFileName)
        let garbage = Data("{".utf8)
        try garbage.write(to: manifestURL)
        let store = LocalStateStore(directory: directory)
        let loaded = try await store.readManifest()
        guard case .recoveryRequired(.corrupt) = loaded else {
            return XCTFail("corrupt manifest must be recoveryRequired, got \(loaded)")
        }
        XCTAssertEqual(try Data(contentsOf: manifestURL), garbage)

        let numeric = Data(
            #"{"schemaVersion":1,"entries":[{"logicalRoot":"claudeUserCommands","relativePath":"ah-review.md","revisionId":"33333333-3333-4333-8333-333333333333","contentDigest":"abc","generation":1,"ownerIds":[]}]}"#
                .utf8
        )
        try numeric.write(to: manifestURL)
        let numericLoad = try await store.readManifest()
        guard case .recoveryRequired(.corrupt) = numericLoad else {
            return XCTFail("numeric generation must not become an install record: \(numericLoad)")
        }
    }

    func testWriteThenReadManifestAndJournal() async throws {
        let directory = try makeDirectory()
        let store = LocalStateStore(directory: directory)
        let generation = "999999999999999999999999999999"
        let manifest = InstallManifest(entries: [
            InstallRecord(
                logicalRoot: "claudeUserCommands",
                relativePath: "ah-review.md",
                revisionId: "33333333-3333-4333-8333-333333333333",
                contentDigest: "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
                generation: generation,
                ownerIds: ["77777777-7777-4777-8777-777777777777"]
            ),
        ])
        let journal = LocalJournal(records: [
            JournalRecord(id: "attempt-1", phase: "applying", planId: "plan-1", generation: generation),
        ])
        try await store.writeManifest(manifest)
        try await store.writeJournal(journal)

        let loadedManifest = try await store.readManifest()
        guard case let .ready(readManifest) = loadedManifest else {
            return XCTFail("expected manifest, got \(loadedManifest)")
        }
        XCTAssertEqual(readManifest, manifest)
        XCTAssertEqual(readManifest.entries[0].generation, generation)
        XCTAssertNil(Int(readManifest.entries[0].generation))

        let loadedJournal = try await store.readJournal()
        guard case let .ready(readJournal) = loadedJournal else {
            return XCTFail("expected journal, got \(loadedJournal)")
        }
        XCTAssertEqual(readJournal, journal)

        let raw = try String(contentsOf: directory.appendingPathComponent(LocalStateStore.manifestFileName), encoding: .utf8)
        XCTAssertTrue(raw.contains("\"generation\":\"\(generation)\""))
        XCTAssertFalse(raw.contains("\"generation\":\(generation)"))
        XCTAssertEqual(try posixMode(directory), 0o700)
        XCTAssertEqual(try posixMode(directory.appendingPathComponent(LocalStateStore.manifestFileName)), 0o600)
        XCTAssertEqual(try posixMode(directory.appendingPathComponent(LocalStateStore.journalFileName)), 0o600)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertFalse(names.contains { $0.contains(".tmp") })
    }

    func testExplicitEmptyManifestIsNotMissing() async throws {
        let directory = try makeDirectory()
        let store = LocalStateStore(directory: directory)
        try await store.writeManifest(InstallManifest(entries: []))
        let loaded = try await store.readManifest()
        guard case let .ready(manifest) = loaded else {
            return XCTFail("explicit empty manifest is a recorded install state, got \(loaded)")
        }
        XCTAssertEqual(manifest.entries, [])
    }

    func testRejectsNonDecimalGenerationOnWrite() async throws {
        let directory = try makeDirectory()
        let store = LocalStateStore(directory: directory)
        let manifest = InstallManifest(entries: [
            InstallRecord(
                logicalRoot: "claudeUserCommands",
                relativePath: "ah-review.md",
                revisionId: "33333333-3333-4333-8333-333333333333",
                contentDigest: "abc",
                generation: "01",
                ownerIds: []
            ),
        ])
        do {
            try await store.writeManifest(manifest)
            XCTFail("leading zero generation must be rejected")
        } catch let LocalStateError.invalidGeneration(value) {
            XCTAssertEqual(value, "01")
        }
        let loaded = try await store.readManifest()
        guard case .recoveryRequired(.missing) = loaded else {
            return XCTFail("rejected write must not create an install list, got \(loaded)")
        }
    }

    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("agent-hub-core-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        directory = url
        return url
    }

    private func posixMode(_ url: URL) throws -> mode_t {
        var info = stat()
        let rc = url.withUnsafeFileSystemRepresentation { pointer -> Int32 in
            guard let pointer else { return -1 }
            return lstat(pointer, &info)
        }
        XCTAssertEqual(rc, 0)
        return info.st_mode & mode_t(0o777)
    }
}
