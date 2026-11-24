@testable import AgentHubAppUI
import AgentHubCore
import AgentHubUI
import Foundation
import XCTest

@MainActor
private final class ScopeRecorder {
    var starts: [URL] = []
    var stops: [URL] = []
    var active: [URL: Int] = [:]
    var needsScope: (URL) -> Bool = { _ in true }

    func scope() -> AccessScope {
        AccessScope(start: { url in
            self.starts.append(url)
            guard self.needsScope(url) else { return false }
            self.active[url, default: 0] += 1
            return true
        }, stop: { url in
            self.stops.append(url)
            self.active[url, default: 0] -= 1
        })
    }
}

@MainActor
private final class ScopeReadGate {
    let entered = XCTestExpectation(description: "read suspended")
    var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        await withCheckedContinuation {
            continuation = $0
            entered.fulfill()
        }
    }

    func finish() {
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
final class AccessScopeTests: XCTestCase {
    func testScopeCoversAnActualSynchronousReadAndReleasesOnReturn() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let recorder = ScopeRecorder()
        let data = try recorder.scope().withAccess(to: [root]) {
            XCTAssertEqual(recorder.active[root], 1)
            XCTAssertTrue(recorder.stops.isEmpty)
            return try Data(contentsOf: root.appendingPathComponent("notes.txt"))
        }
        XCTAssertEqual(data, Data("fixture\n".utf8))
        XCTAssertEqual(recorder.starts, [root])
        XCTAssertEqual(recorder.stops, [root])
        XCTAssertEqual(recorder.active[root], 0)
    }

    func testFalseStartAllowsOrdinaryURLReadButNeverStopsIt() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let recorder = ScopeRecorder()
        recorder.needsScope = { _ in false }
        let data = try recorder.scope().withAccess(to: [root]) {
            try Data(contentsOf: root.appendingPathComponent("notes.txt"))
        }
        XCTAssertEqual(data, Data("fixture\n".utf8))
        XCTAssertEqual(recorder.starts, [root])
        XCTAssertTrue(recorder.stops.isEmpty)
    }

    func testFalseStartDoesNotHideAnActualReadFailure() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let recorder = ScopeRecorder()
        recorder.needsScope = { _ in false }
        XCTAssertThrowsError(try recorder.scope().withAccess(to: [root]) {
            try Data(contentsOf: root.appendingPathComponent("missing"))
        })
        XCTAssertEqual(recorder.starts, [root])
        XCTAssertTrue(recorder.stops.isEmpty)
    }

    func testMultipleDirectoriesWithPartialStartsAndReadFailureReleaseEveryStartedScope() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let ordinary = root.appendingPathComponent("ordinary", isDirectory: true)
        let missing = root.appendingPathComponent("missing", isDirectory: true)
        try FileManager.default.createDirectory(at: ordinary, withIntermediateDirectories: false)
        let recorder = ScopeRecorder()
        recorder.needsScope = { $0 != ordinary }
        var readRoots: [URL] = []
        XCTAssertThrowsError(try recorder.scope().withAccess(to: [root, ordinary, missing]) {
            readRoots.append(root)
            _ = try Data(contentsOf: root.appendingPathComponent("notes.txt"))
            readRoots.append(ordinary)
            _ = try FileManager.default.contentsOfDirectory(at: ordinary, includingPropertiesForKeys: nil)
            readRoots.append(missing)
            _ = try FileManager.default.contentsOfDirectory(at: missing, includingPropertiesForKeys: nil)
        })
        XCTAssertEqual(readRoots, [root, ordinary, missing])
        XCTAssertEqual(recorder.starts, [root, ordinary, missing])
        XCTAssertEqual(recorder.stops, [missing, root])
        XCTAssertTrue(recorder.active.values.allSatisfy { $0 == 0 })
    }

    func testAsyncSuccessRetainsAccessAcrossSuspensionAndRead() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let recorder = ScopeRecorder()
        let gate = ScopeReadGate()
        let reading = Task {
            try await recorder.scope().withAccess(to: [root]) {
                await gate.wait()
                XCTAssertEqual(recorder.active[root], 1)
                return try Data(contentsOf: root.appendingPathComponent("notes.txt"))
            }
        }
        await fulfillment(of: [gate.entered], timeout: 1)
        XCTAssertTrue(recorder.stops.isEmpty)
        gate.finish()
        let data = try await reading.value
        XCTAssertEqual(data, Data("fixture\n".utf8))
        XCTAssertEqual(recorder.stops, [root])
    }

    func testAsyncReadErrorReleasesStartedScopes() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let recorder = ScopeRecorder()
        let gate = ScopeReadGate()
        let reading = Task {
            try await recorder.scope().withAccess(to: [root]) {
                await gate.wait()
                return try Data(contentsOf: root.appendingPathComponent("missing"))
            }
        }
        await fulfillment(of: [gate.entered], timeout: 1)
        gate.finish()
        do {
            _ = try await reading.value
            XCTFail("missing fixture must fail")
        } catch {}
        XCTAssertEqual(recorder.stops, [root])
        XCTAssertEqual(recorder.active[root], 0)
    }

    func testAsyncCancellationWaitsForOperationCleanupBeforeReleasingAllScopes() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let second = root.appendingPathComponent("second", isDirectory: true)
        let recorder = ScopeRecorder()
        let gate = ScopeReadGate()
        let reading = Task {
            try await recorder.scope().withAccess(to: [root, second]) {
                await gate.wait() // Deliberately noncooperative work still owns its access.
                XCTAssertEqual(recorder.active[root], 1)
                XCTAssertEqual(recorder.active[second], 1)
                try Task.checkCancellation()
            }
        }
        await fulfillment(of: [gate.entered], timeout: 1)
        reading.cancel()
        XCTAssertTrue(recorder.stops.isEmpty)
        gate.finish()
        do {
            try await reading.value
            XCTFail("cancelled read must fail")
        } catch is CancellationError {} catch { XCTFail("unexpected error: \(error)") }
        XCTAssertEqual(recorder.stops, [second, root])
        XCTAssertTrue(recorder.active.values.allSatisfy { $0 == 0 })
    }

    func testOverlappingReadsOfSameURLHaveIndependentScopeReferences() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let recorder = ScopeRecorder()
        let scope = recorder.scope()
        let first = ScopeReadGate()
        let second = ScopeReadGate()
        let a = Task { await scope.withAccess(to: [root]) { await first.wait() } }
        let b = Task { await scope.withAccess(to: [root]) { await second.wait() } }
        await fulfillment(of: [first.entered, second.entered], timeout: 1)
        XCTAssertEqual(recorder.active[root], 2)
        first.finish()
        await a.value
        XCTAssertEqual(recorder.active[root], 1)
        second.finish()
        await b.value
        XCTAssertEqual(recorder.starts, [root, root])
        XCTAssertEqual(recorder.stops, [root, root])
        XCTAssertEqual(recorder.active[root], 0)
    }

    func testSkillImportUsesActualModelEntryWithinScopeAndFailurePreservesDraft() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let editor = AssetEditorModel(session: SessionModel { _ in FakeHub() })
        editor.beginNewDraft(kind: .skill)
        let original = editor.skillFiles
        let recorder = ScopeRecorder()
        recorder.scope().withAccess(to: [root]) {
            editor.importLocalSkillDirectory(url: root) // Missing SKILL.md: real intake rejects it.
            XCTAssertEqual(recorder.active[root], 1)
        }
        XCTAssertNotNil(editor.skillIntakeMessage)
        XCTAssertEqual(editor.skillFiles, original)
        XCTAssertEqual(recorder.stops, [root])

        try SkillPackageEditor.manualTemplate(slug: "review", description: "fixture")
            .write(to: root.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        recorder.scope().withAccess(to: [root]) {
            editor.importLocalSkillDirectory(url: root)
        }
        XCTAssertNil(editor.skillIntakeMessage)
        XCTAssertEqual(editor.skillFiles.first { $0.relativePath == "notes.txt" }?.text, "fixture\n")
        XCTAssertEqual(recorder.stops, [root, root])
    }

    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rr11-scope-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        try Data("fixture\n".utf8).write(to: root.appendingPathComponent("notes.txt"))
        return root
    }
}
