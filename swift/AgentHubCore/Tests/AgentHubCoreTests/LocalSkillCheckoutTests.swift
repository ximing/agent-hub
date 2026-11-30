import Darwin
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
        var info = stat()
        XCTAssertEqual(lstat(first.deletingLastPathComponent().path, &info), 0)
        XCTAssertEqual(info.st_mode & S_IFMT, S_IFLNK)
        let target = try FileManager.default.destinationOfSymbolicLink(atPath: first.deletingLastPathComponent().path)
        XCTAssertFalse(target.contains(account))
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

    func testRejectsLinksInParentsAndStagingDirectories() throws {
        for component in [".agent-hub", ".agent-hub/skills", ".agent-hub/skills/\(account)",
                          ".agent-hub/skills/\(account)/.incoming", ".agent-hub/skills/\(account)/.previous"] {
            let home = try temporary()
            let outside = try temporary()
            let link = home.appendingPathComponent(component)
            try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
            let store = LocalSkillCheckoutStore(home: home)
            XCTAssertThrowsError(try store.apply(accountID: account, assetID: asset, slug: "review", revisionID: revision1, files: files("escape")))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), [])
        }
    }

    func testRecordRejectsTraversalLinksDirectoriesAndConflictingOwnership() throws {
        let home = try temporary()
        let store = LocalSkillCheckoutStore(home: home)
        let markdown = try store.apply(accountID: account, assetID: asset, slug: "review", revisionID: revision1, files: files("keep"))
        let accountURL = markdown.deletingLastPathComponent().deletingLastPathComponent()
        let indexURL = accountURL.appendingPathComponent("index.json")
        let originalIndex = try Data(contentsOf: indexURL)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: originalIndex) as? [String: Any])
        var assets = try XCTUnwrap(json["assets"] as? [String: [String: Any]])
        assets[asset]?["markdownRelativePath"] = "../review/SKILL.md"
        json["assets"] = assets
        try JSONSerialization.data(withJSONObject: json).write(to: indexURL)
        XCTAssertNil(store.record(accountID: account, assetID: asset))
        try originalIndex.write(to: indexURL)
        try FileManager.default.removeItem(at: markdown)
        let outside = try temporary().appendingPathComponent("outside.md")
        try Data("outside".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: markdown, withDestinationURL: outside)
        XCTAssertNil(store.record(accountID: account, assetID: asset))
        try FileManager.default.removeItem(at: markdown)
        try FileManager.default.createDirectory(at: markdown, withIntermediateDirectories: false)
        XCTAssertNil(store.record(accountID: account, assetID: asset))
        try FileManager.default.removeItem(at: markdown)
        try Data("keep".utf8).write(to: markdown)
        let marker = ["assetID": account, "revisionID": revision1]
        try JSONSerialization.data(withJSONObject: marker).write(to: accountURL.appendingPathComponent("review.checkout.json"))
        XCTAssertNil(store.record(accountID: account, assetID: asset))
        XCTAssertThrowsError(try store.apply(accountID: account, assetID: asset, slug: "review", revisionID: revision2, files: files("wrong owner")))
        XCTAssertEqual(try String(contentsOf: markdown, encoding: .utf8), "keep")
    }

    func testMetadataWriteFailureRestoresPreviousFilesAndMarker() throws {
        let home = try temporary()
        let store = LocalSkillCheckoutStore(home: home)
        let markdown = try store.apply(accountID: account, assetID: asset, slug: "review", revisionID: revision1, files: files("keep"))
        let accountURL = markdown.deletingLastPathComponent().deletingLastPathComponent()
        let markerURL = accountURL.appendingPathComponent("review.checkout.json")
        let marker = try Data(contentsOf: markerURL)
        let indexURL = accountURL.appendingPathComponent("index.json")
        try FileManager.default.removeItem(at: indexURL)
        try FileManager.default.createDirectory(at: indexURL, withIntermediateDirectories: false)
        XCTAssertThrowsError(try store.apply(accountID: account, assetID: asset, slug: "review", revisionID: revision2, files: files("new")))
        XCTAssertEqual(try String(contentsOf: markdown, encoding: .utf8), "keep")
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(contentsOf: markerURL)) as? [String: String],
                       try JSONSerialization.jsonObject(with: marker) as? [String: String])
    }

    func testNullMarkdownReportsMissingInlineText() throws {
        let store = LocalSkillCheckoutStore(home: try temporary())
        XCTAssertThrowsError(try store.apply(accountID: account, assetID: asset, slug: "review", revisionID: revision1,
            files: [.init(relativePath: "SKILL.md", text: nil, executable: false)])) {
            XCTAssertEqual($0 as? LocalSkillCheckoutError, .missingInlineText("SKILL.md"))
        }
    }
}
