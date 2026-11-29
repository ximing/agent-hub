import Foundation
import XCTest
@testable import AgentHubCore

final class LocalSkillCheckoutTests: XCTestCase, @unchecked Sendable {
    private let account = "12121212-1212-4212-8212-121212121212"
    private let asset = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
    private let revision1 = "11111111-1111-4111-8111-111111111111"
    private let revision2 = "22222222-2222-4222-8222-222222222222"

    private func temporary() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("skill-checkout-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func files(_ body: String, script: String? = "echo ok\n") -> [LocalSkillCheckoutFile] {
        var items = [LocalSkillCheckoutFile(relativePath: "SKILL.md", text: body, executable: false)]
        if let script {
            items.append(LocalSkillCheckoutFile(relativePath: "scripts/run.sh", text: script, executable: true))
        }
        return items
    }

    func testWritesSkillMarkdownAndReplacesOwnedCheckout() throws {
        let home = try temporary()
        let store = LocalSkillCheckoutStore(home: home)
        let first = try store.apply(accountID: account, assetID: asset, slug: "review", revisionID: revision1, files: files("first"))
        XCTAssertEqual(first.path, home.appendingPathComponent(".agent-hub/skills/\(account)/review/SKILL.md").path)
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "first")
        let script = first.deletingLastPathComponent().appendingPathComponent("scripts/run.sh")
        let mode = try FileManager.default.attributesOfItem(atPath: script.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o755)
        let second = try store.apply(accountID: account, assetID: asset, slug: "review", revisionID: revision2, files: files("second", script: nil))
        XCTAssertEqual(try String(contentsOf: second, encoding: .utf8), "second")
        XCTAssertFalse(FileManager.default.fileExists(atPath: script.path))
        XCTAssertEqual(store.record(accountID: account, assetID: asset)?.revisionID, revision2)
    }

    func testMissingInlineTextDoesNotReplaceThePreviousCheckout() throws {
        let home = try temporary()
        let store = LocalSkillCheckoutStore(home: home)
        let written = try store.apply(accountID: account, assetID: asset, slug: "review", revisionID: revision1, files: files("keep"))
        var next = files("next")
        next.append(LocalSkillCheckoutFile(relativePath: "assets/icon.bin", text: nil, executable: false))
        XCTAssertThrowsError(try store.apply(accountID: account, assetID: asset, slug: "review", revisionID: revision2, files: next)) { error in
            XCTAssertEqual(error as? LocalSkillCheckoutError, .missingInlineText("assets/icon.bin"))
        }
        XCTAssertEqual(try String(contentsOf: written, encoding: .utf8), "keep")
        XCTAssertEqual(store.record(accountID: account, assetID: asset)?.revisionID, revision1)
    }

    func testOccupiedDirectoryAndParentSegmentsAreLeftAlone() throws {
        let home = try temporary()
        let store = LocalSkillCheckoutStore(home: home)
        let occupied = home.appendingPathComponent(".agent-hub/skills/\(account)/review")
        try FileManager.default.createDirectory(at: occupied, withIntermediateDirectories: true)
        try Data("user".utf8).write(to: occupied.appendingPathComponent("SKILL.md"))
        XCTAssertThrowsError(try store.apply(accountID: account, assetID: asset, slug: "review", revisionID: revision1, files: files("hub"))) { error in
            XCTAssertEqual(error as? LocalSkillCheckoutError, .occupiedDirectory)
        }
        XCTAssertEqual(try String(contentsOf: occupied.appendingPathComponent("SKILL.md"), encoding: .utf8), "user")
        XCTAssertThrowsError(try store.apply(accountID: account, assetID: asset, slug: "other", revisionID: revision1, files: [
            LocalSkillCheckoutFile(relativePath: "../review/SKILL.md", text: "escape", executable: false),
        ]))
        XCTAssertEqual(try String(contentsOf: occupied.appendingPathComponent("SKILL.md"), encoding: .utf8), "user")
    }

    func testSlugChangeRemovesThePreviousOwnedDirectory() throws {
        let home = try temporary()
        let store = LocalSkillCheckoutStore(home: home)
        _ = try store.apply(accountID: account, assetID: asset, slug: "review", revisionID: revision1, files: files("old"))
        let moved = try store.apply(accountID: account, assetID: asset, slug: "review-next", revisionID: revision2, files: files("new"))
        XCTAssertEqual(try String(contentsOf: moved, encoding: .utf8), "new")
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".agent-hub/skills/\(account)/review").path))
        XCTAssertEqual(store.record(accountID: account, assetID: asset)?.slug, "review-next")
    }
}
