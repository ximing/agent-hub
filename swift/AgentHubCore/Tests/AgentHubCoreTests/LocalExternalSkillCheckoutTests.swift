import Darwin
import Foundation
import XCTest
@testable import AgentHubCore

final class LocalExternalSkillCheckoutTests: XCTestCase, @unchecked Sendable {
    private func temporary() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("external-checkout-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func files(_ body: String, binary: Data? = nil) -> [LocalExternalSkillCheckoutFile] {
        var items = [LocalExternalSkillCheckoutFile(relativePath: "SKILL.md", data: Data(body.utf8), executable: false)]
        if let binary {
            items.append(LocalExternalSkillCheckoutFile(relativePath: "assets/icon.bin", data: binary, executable: false))
        }
        items.append(LocalExternalSkillCheckoutFile(relativePath: "scripts/run.sh", data: Data("echo ok\n".utf8), executable: true))
        return items
    }

    func testWritesBinaryFilesAndReplacesOwnedCheckout() throws {
        let home = try temporary()
        let store = LocalExternalSkillCheckoutStore(home: home)
        let first = try store.apply(pluginID: "example-skills", externalID: "skill-1", slug: "sample-skill", files: files("first", binary: Data([0, 1, 2])))
        XCTAssertEqual(first.path, home.appendingPathComponent(".agent-hub/external/example-skills/sample-skill/SKILL.md").path)
        var info = stat()
        XCTAssertEqual(lstat(first.deletingLastPathComponent().path, &info), 0)
        XCTAssertEqual(info.st_mode & S_IFMT, S_IFLNK)
        XCTAssertFalse(try FileManager.default.destinationOfSymbolicLink(atPath: first.deletingLastPathComponent().path).contains("example-skills"))
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "first")
        let icon = first.deletingLastPathComponent().appendingPathComponent("assets/icon.bin")
        XCTAssertEqual(try Data(contentsOf: icon), Data([0, 1, 2]))
        let script = first.deletingLastPathComponent().appendingPathComponent("scripts/run.sh")
        let mode = try FileManager.default.attributesOfItem(atPath: script.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o755)
        let second = try store.apply(pluginID: "example-skills", externalID: "skill-1", slug: "sample-skill", files: files("second"))
        XCTAssertEqual(try String(contentsOf: second, encoding: .utf8), "second")
        XCTAssertFalse(FileManager.default.fileExists(atPath: icon.path))
        XCTAssertNotEqual(store.record(pluginID: "example-skills", externalID: "skill-1")?.digest, "")
    }

    func testOccupiedDirectoryAndTraversalDoNotReplaceTheCheckout() throws {
        let home = try temporary()
        let store = LocalExternalSkillCheckoutStore(home: home)
        let markdown = try store.apply(pluginID: "example-skills", externalID: "skill-1", slug: "sample-skill", files: files("keep"))
        let foreign = home.appendingPathComponent(".agent-hub/external/example-skills/other-skill")
        try FileManager.default.createDirectory(at: foreign, withIntermediateDirectories: true)
        XCTAssertThrowsError(try store.apply(pluginID: "example-skills", externalID: "skill-2", slug: "other-skill", files: files("nope")))
        XCTAssertEqual(try String(contentsOf: markdown, encoding: .utf8), "keep")
        XCTAssertThrowsError(try store.apply(pluginID: "example-skills", externalID: "skill-1", slug: "sample-skill",
                                              files: [.init(relativePath: "../SKILL.md", data: Data("x".utf8), executable: false)]))
        XCTAssertEqual(try String(contentsOf: markdown, encoding: .utf8), "keep")
    }

    func testPruneRemovesSkillsThatAreNoLongerImported() throws {
        let home = try temporary()
        let store = LocalExternalSkillCheckoutStore(home: home)
        _ = try store.apply(pluginID: "example-skills", externalID: "skill-1", slug: "sample-skill", files: files("one"))
        let other = try store.apply(pluginID: "example-skills", externalID: "skill-2", slug: "other-skill", files: files("two"))
        store.prune(pluginID: "example-skills", keeping: ["skill-1"])
        XCTAssertNotNil(store.record(pluginID: "example-skills", externalID: "skill-1"))
        XCTAssertNil(store.record(pluginID: "example-skills", externalID: "skill-2"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.deletingLastPathComponent().path))
    }
}
