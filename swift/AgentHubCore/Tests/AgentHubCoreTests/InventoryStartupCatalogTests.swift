import Foundation
import XCTest
@testable import AgentHubCore

final class InventoryStartupCatalogTests: XCTestCase, @unchecked Sendable {
    private func home() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hub-startup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    private func write(_ text: String, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }
    private func state(_ root: URL) -> URL { root.appendingPathComponent("Library/Application Support/AgentHub") }
    private func manifest(_ entries: [InstallRecord], at url: URL) throws {
        let data = try JSONEncoder().encode(InstallManifest(entries: entries))
        try write(String(decoding: data, as: UTF8.self), to: url)
    }
    private func record(root: String = "agentsUserSkills", relative: String = "review") -> InstallRecord {
        InstallRecord(logicalRoot: root, relativePath: relative, revisionId: "old-revision", contentDigest: "old", generation: "1", ownerIds: ["not-a-binding-id"])
    }

    func testInjectedHomeStartsWithKnownRootsWithoutDirectorySelectionOrRealStateFallback() throws {
        let root = try home(), result = InventoryStartupCatalog.make(home: root)
        XCTAssertEqual(result.profiles.count, LocalAgentProduct.allCases.count)
        XCTAssertFalse(result.roots.isEmpty)
        XCTAssertTrue(result.projects.isEmpty)
        XCTAssertTrue(result.managementSources.isEmpty)
        XCTAssertTrue(result.issues.isEmpty)
        XCTAssertTrue(result.readRoots.allSatisfy { $0.path.hasPrefix(root.path + "/") })
        XCTAssertFalse(result.readRoots.contains { $0.path == root.path })
        XCTAssertFalse(result.readRoots.contains { $0.path.contains("debug-sandbox") || $0.path.contains("fixture") })
        XCTAssertFalse(FileManager.default.fileExists(atPath: state(root).path))
    }

    func testExistingCheckoutMappingAutomaticallyAddsProjectAssetRootsWithoutScanningItsWholeTree() async throws {
        let root = try home(), project = root.appendingPathComponent("existing-project"), file = state(root).appendingPathComponent("checkouts.json")
        try write("{\"checkouts\":[{\"deviceProjectID\":\"d\",\"projectID\":\"p\",\"localInstanceID\":\"i\",\"directoryPath\":\"\(project.path)\"}]}", to: file)
        try write("---\nname: local-review\ndescription: 本机已有技能\n---\nInstructions", to: project.appendingPathComponent(".agents/skills/local-review/SKILL.md"))
        let result = InventoryStartupCatalog.make(home: root)
        XCTAssertEqual(result.projects.count, 1)
        XCTAssertEqual(result.projects.first?.directory.path, project.path)
        XCTAssertTrue(result.roots.contains { $0.scope.projectID == result.projects.first?.id })
        XCTAssertFalse(result.readRoots.contains(project))
        let authorization = try ReadOnlyInventoryAuthorization(roots: result.readRoots)
        let snapshot = await LocalAssetInventoryReader().scan(profiles: result.profiles, roots: result.roots, authorization: authorization)
        XCTAssertEqual(snapshot.confirmedInstanceCount, 1)
        XCTAssertEqual(snapshot.assets.first?.name, "local-review")
        XCTAssertFalse(snapshot.exposures.isEmpty)
    }

    func testCorruptUnknownAndUnsafeMappingsAreDiagnosticWithoutScanningFallback() throws {
        let root = try home(), file = state(root).appendingPathComponent("checkouts.json")
        try write("{\"schemaVersion\":99,\"checkouts\":[]}", to: file)
        let unknown = InventoryStartupCatalog.make(home: root)
        XCTAssertTrue(unknown.projects.isEmpty)
        XCTAssertTrue(unknown.issues.contains { $0.kind == .metadataInvalid })
        try write("{broken", to: file)
        let corrupt = InventoryStartupCatalog.make(home: root)
        XCTAssertTrue(corrupt.projects.isEmpty)
        XCTAssertTrue(corrupt.issues.contains { $0.kind == .metadataInvalid })
        let bad = ["relative/project", "/", root.path].map { path in
            LocalCheckout(deviceProjectID: "d", projectID: "p", localInstanceID: "i", directoryPath: path)
        }
        let invalid = InventoryStartupCatalog.make(home: root, checkouts: bad)
        XCTAssertTrue(invalid.projects.isEmpty)
        XCTAssertEqual(invalid.issues.count, 3)
        XCTAssertEqual(invalid.roots.count, InventoryCatalog.standard(home: root).roots.count)
    }

    func testMergesSavedProfilesProjectsAndMappingsByLocalDirectoryIdentity() throws {
        let root = try home(), directory = root.appendingPathComponent("project")
        let custom = LocalAgentProfile(product: .claude, label: "Other profile", configurationRoot: root.appendingPathComponent("other-home"))
        let project = InventoryProject(directory: directory)
        let checkout = LocalCheckout(deviceProjectID: "d", projectID: "server-project", localInstanceID: "i", directoryPath: directory.path)
        let result = InventoryStartupCatalog.make(home: root, profiles: [custom], projects: [project], checkouts: [checkout,checkout])
        XCTAssertEqual(result.profiles.count, LocalAgentProduct.allCases.count + 1)
        XCTAssertEqual(result.projects.count, 1)
        XCTAssertTrue(result.roots.contains { $0.profileID == custom.id })
        XCTAssertEqual(Set(result.readRoots.map(\.path)).count, result.readRoots.count)
    }

    func testExactOwnedManifestIsAvailableBeforeBackgroundScanWithoutInventingInstalledCount() async throws {
        let root = try home(), ownManifest = state(root).appendingPathComponent("install-manifest.json")
        try manifest([record(),record(relative: "missing")], at: ownManifest)
        try write("---\nname: review\ndescription: Existing local file\n---\nBody", to: root.appendingPathComponent(".agents/skills/review/SKILL.md"))
        let startup = InventoryStartupCatalog.make(home: root)
        XCTAssertEqual(startup.managementSources.count, 1)
        XCTAssertEqual(startup.managementSources.first?.manifestURL, ownManifest)
        XCTAssertTrue(startup.readRoots.contains(ownManifest))
        let authorization = try ReadOnlyInventoryAuthorization(roots: startup.readRoots)
        let quick = await LocalAssetInventoryReader().scan(profiles: startup.profiles, roots: [], authorization: authorization,
            managementSources: startup.managementSources)
        XCTAssertEqual(quick.managementRecords.count, 2)
        XCTAssertEqual(quick.confirmedInstanceCount, 0)
        XCTAssertEqual(quick.managementRecords.filter { $0.state == .missing }.count, 1)
        let verified = await LocalAssetInventoryReader().scan(profiles: startup.profiles, roots: startup.roots, authorization: authorization,
            managementSources: startup.managementSources)
        XCTAssertEqual(verified.confirmedInstanceCount, 1)
        XCTAssertEqual(verified.instances.first?.source, "存在历史管理记录／归属未验证")
    }

    func testUnknownOrUnsafeHistoricalLocationIsRetainedAtManifestWithoutOpeningItsPath() async throws {
        let root = try home(), ownManifest = state(root).appendingPathComponent("install-manifest.json")
        try manifest([record(root: "unknownRoot", relative: "legacy-name"), record(relative: "/private/secret")], at: ownManifest)
        let startup = InventoryStartupCatalog.make(home: root)
        let authorization = try ReadOnlyInventoryAuthorization(roots: startup.readRoots)
        let quick = await LocalAssetInventoryReader().scan(profiles: startup.profiles, roots: [], authorization: authorization,
            managementSources: startup.managementSources)
        XCTAssertEqual(quick.managementRecords.count, 2)
        XCTAssertTrue(quick.managementRecords.allSatisfy { $0.state == .unconfirmed && $0.entryURL == ownManifest && $0.instanceID == nil })
        XCTAssertTrue(quick.managementRecords.contains { $0.message.contains("legacy-name") })
        XCTAssertEqual(quick.confirmedInstanceCount, 0)
    }

    func testDebugSandboxManifestIsNeverAutoloadedAndCorruptOwnManifestDoesNotHideRoots() throws {
        let root = try home(), debug = state(root).appendingPathComponent("debug-sandbox/project/state/install-manifest.json"), own = state(root).appendingPathComponent("install-manifest.json")
        try manifest([record()], at: debug)
        let noOwn = InventoryStartupCatalog.make(home: root)
        XCTAssertTrue(noOwn.managementSources.isEmpty)
        XCTAssertFalse(noOwn.readRoots.contains(debug))
        try write("{corrupt", to: own)
        let corrupt = InventoryStartupCatalog.make(home: root)
        XCTAssertTrue(corrupt.managementSources.isEmpty)
        XCTAssertFalse(corrupt.roots.isEmpty)
        XCTAssertTrue(corrupt.issues.contains { $0.kind == .metadataInvalid })
    }

    func testOwnedStateSymlinkCannotSilentlyReadExternalManifestOrCheckout() throws {
        let root = try home(), outside = root.appendingPathComponent("outside-manifest.json"), own = state(root).appendingPathComponent("install-manifest.json")
        try manifest([record()], at: outside)
        try FileManager.default.createDirectory(at: state(root), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: own, withDestinationURL: outside)
        let startup = InventoryStartupCatalog.make(home: root)
        XCTAssertTrue(startup.managementSources.isEmpty)
        XCTAssertTrue(startup.issues.contains { $0.kind == .unauthorized })
        XCTAssertFalse(startup.readRoots.contains(outside))
    }

    func testLiveStartupFindsKnownSourcesWithoutDirectorySelectionAggregateOnly() async throws {
        guard ProcessInfo.processInfo.environment["AGENT_HUB_LIVE_INVENTORY"] == "1" else {
            throw XCTSkip("Explicit live read-only inventory startup validation is opt-in")
        }
        let startup = InventoryStartupCatalog.make()
        let authorization = try ReadOnlyInventoryAuthorization(roots: startup.readRoots)
        let quick = await LocalAssetInventoryReader().scan(profiles: startup.profiles, roots: [], authorization: authorization,
            managementSources: startup.managementSources)
        let snapshot = await LocalAssetInventoryReader().scan(profiles: startup.profiles, roots: startup.roots, authorization: authorization,
            managementSources: startup.managementSources)
        let aggregate: [String: Any] = [
            "profiles": startup.profiles.count, "roots": startup.roots.count,
            "mappedProjects": startup.projects.count, "ownedManifestSources": startup.managementSources.count,
            "bootstrapIssues": startup.issues.count, "quickHistoryRecords": quick.managementRecords.count,
            "quickInstalledInstances": quick.confirmedInstanceCount, "confirmedInstances": snapshot.confirmedInstanceCount,
            "coverage": Dictionary(grouping: snapshot.roots, by: { $0.coverage.rawValue }).mapValues(\.count),
        ]
        let data = try JSONSerialization.data(withJSONObject: aggregate, options: [.sortedKeys])
        print("LIVE_INVENTORY_STARTUP_AGGREGATE " + String(decoding: data, as: UTF8.self))
        XCTAssertEqual(startup.profiles.count, LocalAgentProduct.allCases.count)
        XCTAssertGreaterThan(snapshot.confirmedInstanceCount, 0)
        XCTAssertEqual(quick.confirmedInstanceCount, 0)
    }
}
