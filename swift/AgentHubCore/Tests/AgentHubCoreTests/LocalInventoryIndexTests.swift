import Foundation
import XCTest
@testable import AgentHubCore

final class LocalInventoryIndexTests: XCTestCase {
    private func asset(_ id: String, name: String = "review", kind: LocalAssetKind = .skill, instances: [String]) -> LocalAsset {
        LocalAsset(id: id, name: name, kind: kind, summary: "Metadata only", instanceIDs: instances)
    }
    private func instance(_ id: String, asset: String, state: InstalledAssetState = .present, source: String = "本机发现／未纳管") -> InstalledAssetInstance {
        InstalledAssetInstance(id: id, assetID: asset, entityURL: URL(fileURLWithPath: "/local/\(id)"), rootIDs: ["root"],
            source: source, state: state, physicalIdentity: "physical-\(id)", metadataIssues: [])
    }
    private func exposure(_ id: String, instance: String?, profile: String) -> AssetExposure {
        AssetExposure(id: id, profileID: profile, instanceID: instance, rootID: "root", scope: .global,
            entryURL: URL(fileURLWithPath: "/entrance/\(id)"), visibility: instance == nil ? .unresolved : .unknown, ruleEvidence: "Not runtime verified")
    }

    func testSharedEntityRetainsEveryProfileEntranceWithoutDuplicatingInstallation() {
        let snapshot = LocalInventorySnapshot(assets: [asset("asset", instances: ["shared"])],
            instances: [instance("shared", asset: "asset")], exposures: [exposure("claude-link", instance: "shared", profile: "claude"),
                exposure("codex-direct", instance: "shared", profile: "codex")])
        let index = LocalInventoryIndex(snapshot: snapshot)
        XCTAssertEqual(index.assetsByID.count, 1)
        XCTAssertEqual(index.instancesByID.count, 1)
        XCTAssertEqual(index.instancesByAsset["asset"]?.map(\.id), ["shared"])
        XCTAssertEqual(index.exposuresByInstance["shared"]?.count, 2)
        XCTAssertEqual(index.exposuresByAsset["asset"]?.count, 2)
        XCTAssertEqual(index.exposuresByProfile["claude"]?.first?.id, "claude-link")
        XCTAssertEqual(index.exposuresByProfile["codex"]?.first?.id, "codex-direct")
        XCTAssertEqual(index.confirmedInstanceIDs, ["shared"])
        XCTAssertTrue(index.duplicateAssetIDs.isEmpty)
    }

    func testIndependentSameNameCopiesAreFlaggedButNotMergedAndKindsStaySeparate() {
        let snapshot = LocalInventorySnapshot(assets: [asset("one", instances: ["a"]), asset("two", instances: ["b"]),
            asset("command", kind: .command, instances: ["c"])], instances: [instance("a", asset: "one"),
                instance("b", asset: "two"), instance("c", asset: "command")])
        let index = LocalInventoryIndex(snapshot: snapshot)
        XCTAssertEqual(index.assetsByID.count, 3)
        XCTAssertEqual(index.instancesByID.count, 3)
        XCTAssertEqual(index.duplicateAssetIDs, ["one", "two"])
        XCTAssertEqual(index.instancesByAsset["one"]?.first?.id, "a")
        XCTAssertEqual(index.instancesByAsset["two"]?.first?.id, "b")
        XCTAssertEqual(index.confirmedInstanceIDs.count, 3)
    }

    func testStaleAndUnresolvedEntrancesRemainAddressableWithoutInflatingConfirmedCount() {
        let snapshot = LocalInventorySnapshot(assets: [asset("asset", instances: ["old"])],
            instances: [instance("old", asset: "asset", state: .stale)], exposures: [exposure("stale", instance: "old", profile: "profile"),
                exposure("broken", instance: nil, profile: "profile"), exposure("dangling", instance: "not-present", profile: "profile")])
        let index = LocalInventoryIndex(snapshot: snapshot)
        XCTAssertTrue(index.confirmedInstanceIDs.isEmpty)
        XCTAssertEqual(index.instancesByAsset["asset"]?.count, 1)
        XCTAssertEqual(index.exposuresByProfile["profile"]?.count, 3)
        XCTAssertEqual(index.exposuresByAsset["asset"]?.map(\.id), ["stale"])
        XCTAssertEqual(index.exposuresByInstance["not-present"]?.first?.id, "dangling")
        XCTAssertNil(index.instancesByID["not-present"])
    }

    func testMultiplePositionsOfOneAssetAndSourcesKeepSnapshotOrder() {
        let snapshot = LocalInventorySnapshot(assets: [asset("asset", instances: ["a", "b", "c"])],
            instances: [instance("a", asset: "asset", source: "other"), instance("b", asset: "asset", source: "historical"),
                instance("c", asset: "asset", state: .metadataInvalid, source: "other")],
            exposures: [exposure("one", instance: "b", profile: "p"), exposure("two", instance: "a", profile: "p")])
        let index = LocalInventoryIndex(snapshot: snapshot)
        XCTAssertEqual(index.instancesByAsset["asset"]?.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(index.exposuresByAsset["asset"]?.map(\.id), ["one", "two"])
        XCTAssertEqual(index.sources, ["other", "historical"])
        XCTAssertEqual(index.confirmedInstanceIDs.count, 3)
        XCTAssertTrue(index.duplicateAssetIDs.isEmpty)
    }

    func testIndexDoesNotNormalizeUnicodeIntoAssetIdentityOrRequireServerIDs() {
        let snapshot = LocalInventorySnapshot(assets: [asset("nfc", name: "caf\u{e9}", instances: ["a"]),
            asset("nfd", name: "cafe\u{301}", instances: ["b"])], instances: [instance("a", asset: "nfc"), instance("b", asset: "nfd")])
        let index = LocalInventoryIndex(snapshot: snapshot)
        XCTAssertEqual(index.assetsByID.count, 2)
        XCTAssertTrue(index.duplicateAssetIDs.isEmpty)
        XCTAssertEqual(index.confirmedInstanceIDs.count, 2)
    }
}
