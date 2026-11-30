import AgentHubContract
import Foundation
import XCTest
@testable import AgentHubCore

final class HubCheckoutInstallerTests: XCTestCase, @unchecked Sendable {
    private let account = "11111111-1111-4111-8111-111111111111"
    private let assetID = "22222222-2222-4222-8222-222222222222"
    private let revisionID = "33333333-3333-4333-8333-333333333333"
    private var identity: ManagedInstallationIdentity { .init(serviceURL: "https://hub.example", accountID: account, deviceID: "66666666-6666-4666-8666-666666666666") }
    private func package(_ body: String, revisionID: String? = nil) throws -> (Asset, Revision, String) {
        let timestamp = "2026-11-30T00:00:00.000Z"
        let text = "---\nname: review\ndescription: Review\n---\n\(body)\n"
        let revision = revisionID ?? self.revisionID
        func decode<T: Decodable>(_ type: T.Type, _ object: [String: Any]) throws -> T {
            try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: object))
        }
        let asset = try decode(Asset.self, ["id": assetID, "kind": "skill", "slug": "review", "title": "Review", "description": NSNull(),
            "tags": [], "favorite": false, "headRevisionId": revision, "source": NSNull(), "storageMode": "hosted", "externalReference": NSNull(),
            "createdAt": timestamp, "updatedAt": timestamp])
        let rev = try decode(Revision.self, ["id": revision, "assetId": assetID, "kind": "skill", "baseRevisionId": NSNull(),
            "contentDigest": ContentDigest.text(text), "sourceObjectKey": NSNull(), "manifest": [], "createdAt": timestamp,
            "content": ["kind": "skill", "description": "Review", "requiredSemantics": ["invocation": "modelSelectable", "toolAuthorization": false, "subAgent": false, "dynamicPreprocess": false],
                "optionalExtensions": [], "files": [["relativePath": "SKILL.md", "byteLength": text.utf8.count,
                    "digest": ContentDigest.text(text), "mediaType": "text/markdown", "executable": false, "text": text]]]])
        return (asset, rev, text)
    }
    private func temporary() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("hub-checkout-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        return home
    }
    private func prepare(_ home: URL, product: LocalAgentProduct, config: String? = nil, target: URL) throws -> ManagedInstallationAuthorization {
        let auth = try ManagedInstallationAuthorization(home: home, product: product,
            configurationRoot: config.map { home.appendingPathComponent($0) }, useNativeGlobalDirectory: true)
        try FileManager.default.createDirectory(at: auth.rootURL, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: auth.rootURL.appendingPathComponent("review"), withDestinationURL: target)
        return auth
    }

    func testAdoptNativeEntriesSharedUpdateAndSafeUninstall() async throws {
        let home = try temporary(), state = home.appendingPathComponent("state")
        let (asset, revision, text) = try package("first")
        let alias = home.appendingPathComponent(".agent-hub/skills/\(account)/review")
        _ = try LocalSkillCheckoutStore(home: home).apply(accountID: account, assetID: assetID, slug: "review", revisionID: revisionID,
            files: [.init(relativePath: "SKILL.md", text: text, executable: false)], serviceURL: identity.serviceURL)
        let claude = try prepare(home, product: .claude, target: alias)
        let codex = try prepare(home, product: .codex, target: alias)
        let overseas = try prepare(home, product: .workbuddy, config: ".workbuddy-ai", target: alias)
        let installer = HubCheckoutInstaller(stateDirectory: state)
        // Own an old checkout using its normal metadata, as the app does.
        _ = try LocalSkillCheckoutStore(home: home).apply(accountID: account, assetID: assetID, slug: "review", revisionID: revisionID,
            files: [.init(relativePath: "SKILL.md", text: text, executable: false)], serviceURL: identity.serviceURL)
        let first = try await installer.adopt(identity: identity, asset: asset, revision: revision, authorization: claude)
        let second = try await installer.adopt(identity: identity, asset: asset, revision: revision, authorization: codex)
        let third = try await installer.adopt(identity: identity, asset: asset, revision: revision, authorization: overseas)
        XCTAssertEqual(second.rootURL.path, home.appendingPathComponent(".codex/skills").path)
        XCTAssertEqual(third.rootURL.path, home.appendingPathComponent(".workbuddy-ai/skills").path)
        XCTAssertEqual(first.centralEntityURL, second.centralEntityURL)
        XCTAssertEqual(first.centralEntityURL, third.centralEntityURL)
        let locations = ManagedInventoryFacts.locations(records: [first, second, third], projects: [])
        for record in [first, second, third] {
            XCTAssertTrue(locations.roots.contains { $0.directory.standardizedFileURL.path == record.rootURL.standardizedFileURL.path })
            XCTAssertTrue(locations.readRoots.contains(try XCTUnwrap(record.centralEntityURL)))
        }
        let again = try await installer.adopt(identity: identity, asset: asset, revision: revision, authorization: codex)
        XCTAssertEqual(again.id, second.id)
        let (newAsset, newRevision, newText) = try package("second", revisionID: "44444444-4444-4444-8444-444444444444")
        _ = try await installer.update(record: first, asset: newAsset, revision: newRevision)
        let store = ManagedInstallationStore(directory: state)
        let updated = try await store.records()
        XCTAssertEqual(updated.count, 3)
        for record in updated {
            XCTAssertEqual(record.revisionID, newRevision.id.raw)
            XCTAssertEqual(try String(contentsOf: record.entityURL.appendingPathComponent("SKILL.md"), encoding: .utf8), newText)
            let status = await ManagedAssetInstaller(stateDirectory: state).status(record: record)
            XCTAssertEqual(status, .intact)
        }
        try await ManagedAssetInstaller(stateDirectory: state).uninstall(id: second.id, identity: identity, authorization: codex)
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.entityURL.path))
        XCTAssertEqual(try String(contentsOf: first.entityURL.appendingPathComponent("SKILL.md"), encoding: .utf8), newText)
        let current = try XCTUnwrap(updated.first { $0.id == first.id })
        try Data("user changed".utf8).write(to: first.entityURL.appendingPathComponent("SKILL.md"))
        do { _ = try await installer.update(record: current, asset: asset, revision: revision); XCTFail("must preserve user changes") }
        catch { XCTAssertEqual(error as? ManagedInstallationError, .modifiedTarget) }
    }

    func testUnknownLinkTargetCannotBeAdopted() async throws {
        let home = try temporary(), (asset, revision, text) = try package("first")
        let unknown = home.appendingPathComponent("private")
        try FileManager.default.createDirectory(at: unknown, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: unknown.appendingPathComponent("SKILL.md"))
        let auth = try prepare(home, product: .claude, target: unknown)
        do { _ = try await HubCheckoutInstaller(stateDirectory: home.appendingPathComponent("state")).adopt(identity: identity, asset: asset,
            revision: revision, authorization: auth); XCTFail("unknown target must be rejected") }
        catch { XCTAssertEqual(error as? ManagedInstallationError, .invalidAuthorization) }
    }
}
