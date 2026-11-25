import AgentHubContract
import FileBackend
import Foundation
import XCTest
@testable import AgentHubCore

final class ManagedInventoryFactsTests: XCTestCase, @unchecked Sendable {
    private func temporaryHome() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("managed-inventory-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return managedCanonicalURL(url)
    }
    private func record(home: URL, project: URL?, identity: FileIdentity) throws -> ManagedInstallationRecord {
        let target = try ManagedInstallationAuthorization(home: home, product: .codex, projectDirectory: project)
        return ManagedInstallationRecord(id: UUID().uuidString,
            identity: ManagedInstallationIdentity(serviceURL: "https://test.example", accountID: UUID().uuidString, deviceID: UUID().uuidString),
            assetID: UUID().uuidString, assetName: "Review", slug: "review-sample", bindingID: nil,
            revisionID: UUID().uuidString, automaticUpdates: true, product: .codex, scope: target.scope,
            homeDirectory: home, projectDirectory: project, configurationRoot: target.configurationRoot,
            rootURL: target.rootURL, entityURL: target.rootURL.appendingPathComponent("review-sample"), logicalRoot: target.logicalRoot,
            outputDigest: String(repeating: "a", count: 64), fileHashes: ["SKILL.md": String(repeating: "b", count: 64)],
            filesystemIdentity: identity, fileIdentities: ["SKILL.md": identity], updatedAt: Date(),
            planID: UUID().uuidString, operationID: UUID().uuidString, attemptID: UUID().uuidString,
            ownerSetDigest: String(repeating: "c", count: 64), targetGroupID: "inventory-test", receiptPending: false)
    }

    func testRestartFindsManagedProjectAndMarksOnlyExactEntityWithoutCreatingReaders() async throws {
        let home = try temporaryHome(), project = home.appendingPathComponent("project")
        let root = project.appendingPathComponent(".agents/skills")
        let directory = root.appendingPathComponent("review-sample")
        let body = "---\nname: review-sample\ndescription: 已安装的本机技能\n---\nReview safely.\n"
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(body.utf8).write(to: directory.appendingPathComponent("SKILL.md"))
        // A same-name, same-content global copy remains independently owned.
        let copy = home.appendingPathComponent(".claude/skills/review-sample")
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        try Data(body.utf8).write(to: copy.appendingPathComponent("SKILL.md"))
        for name in [".agenthub-stage-" + UUID().uuidString, ".agenthub-stage-custom"] {
            let transient = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: transient, withIntermediateDirectories: true)
            try Data(body.utf8).write(to: transient.appendingPathComponent("SKILL.md"))
        }
        let identity = try AnchoredRoot.open(url: root).fileIdentity(relativePath: "review-sample")
        let installed = try record(home: home, project: project, identity: identity)
        let state = home.appendingPathComponent("state")
        try ManagedRecordFiles(directory: state.appendingPathComponent("managed-installations"))
            .save(ManagedRecordBody(records: [installed]))
        let startup = InventoryStartupCatalog.make(home: home, applicationSupport: state)
        XCTAssertEqual(startup.projects.map { $0.directory.standardizedFileURL.path }, [project.standardizedFileURL.path])
        XCTAssertEqual(startup.managedInstallations.map(\.id), [installed.id])
        XCTAssertFalse(startup.readRoots.contains(project))
        let snapshot = await LocalAssetInventoryReader().scan(profiles: startup.profiles, roots: startup.roots,
            authorization: try ReadOnlyInventoryAuthorization(roots: startup.readRoots), generation: 1)
        let annotated = ManagedInventoryFacts.annotating(snapshot, records: startup.managedInstallations)
        XCTAssertEqual(annotated.instances.count, 3)
        XCTAssertEqual(annotated.instances.filter { $0.source.contains("Agent Hub 管理") }.map { $0.entityURL.path }, [directory.path])
        XCTAssertEqual(annotated.assets, snapshot.assets)
        XCTAssertEqual(annotated.exposures, snapshot.exposures)
        XCTAssertEqual(annotated.confirmedInstanceCount, snapshot.confirmedInstanceCount)
        let projectInstance = try XCTUnwrap(annotated.instances.first { $0.entityURL.path == directory.path })
        XCTAssertGreaterThan(annotated.exposures(for: projectInstance.id).count, 1)
        let excluded = ManagedInventoryFacts.locations(records: [installed], projects: [])
        XCTAssertTrue(excluded.roots.isEmpty)
        XCTAssertTrue(excluded.readRoots.isEmpty)
    }

    func testRecordWithoutFilesNeverCreatesInstalledFactAndCorruptRecordDoesNotBlockStandardRoots() async throws {
        let home = try temporaryHome(), state = home.appendingPathComponent("state")
        let identity = FileIdentity(device: 1, inode: 2, fsidA: 0, fsidB: 0, mode: 0o040700, linkCount: 1, kind: .directory)
        let installed = try record(home: home, project: nil, identity: identity)
        let files = ManagedRecordFiles(directory: state.appendingPathComponent("managed-installations"))
        try files.save(ManagedRecordBody(records: [installed]))
        let startup = InventoryStartupCatalog.make(home: home, applicationSupport: state)
        let snapshot = await LocalAssetInventoryReader().scan(profiles: startup.profiles, roots: startup.roots,
            authorization: try ReadOnlyInventoryAuthorization(roots: startup.readRoots), generation: 1)
        XCTAssertTrue(ManagedInventoryFacts.annotating(snapshot, records: [installed]).instances.isEmpty)
        XCTAssertEqual(snapshot.confirmedInstanceCount, 0)
        try Data("broken".utf8).write(to: state.appendingPathComponent("managed-installations/managed-installations.json"))
        let corrupt = InventoryStartupCatalog.make(home: home, applicationSupport: state)
        XCTAssertTrue(corrupt.managedInstallations.isEmpty)
        XCTAssertFalse(corrupt.roots.isEmpty)
        XCTAssertTrue(corrupt.issues.contains { $0.kind == .metadataInvalid })
    }
}
