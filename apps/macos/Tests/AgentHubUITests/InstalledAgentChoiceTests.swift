import AgentHubUI
import FileBackend
import XCTest
@testable import AgentHubCore

final class InstalledAgentChoiceTests: XCTestCase {
    private let home = URL(fileURLWithPath: "/Users/test", isDirectory: true)
    private let projectA = URL(fileURLWithPath: "/Users/test/project-a", isDirectory: true)
    private let projectB = URL(fileURLWithPath: "/Users/test/project-b", isDirectory: true)
    private let assetA = "11111111-1111-4111-8111-111111111111"
    private let assetB = "22222222-2222-4222-8222-222222222222"
    private let identity = FileIdentity(device: 1, inode: 1, fsidA: 0, fsidB: 0, mode: 0o040755, linkCount: 1, kind: .directory)

    func testUserScopeSharedDirectorySelectsEveryDestinationProduct() throws {
        let record = try makeRecord(id: "codex", product: .codex, assetID: assetA)
        let installed = installedProducts([record], states: ["codex": .present], identity: .hubAsset(assetID: assetA), project: nil)
        let shared = try sharedProducts(project: nil, member: .codex)
        XCTAssertEqual(installed, shared)
        XCTAssertTrue(installed.contains(.grok))
        XCTAssertTrue(installed.contains(.cline))
        XCTAssertFalse(installed.contains(.claude))
        XCTAssertFalse(installed.contains(.antigravity))
        XCTAssertEqual(InstalledAgentChoice.proposedProducts(installed: installed), installed)
    }

    func testProjectScopeSharedDirectoryIncludesAntigravityAndIgnoresOtherProjects() throws {
        let record = try makeRecord(id: "codex", product: .codex, project: projectA, assetID: assetA)
        let installed = installedProducts([record], states: ["codex": .present], identity: .hubAsset(assetID: assetA), project: projectA)
        let shared = try sharedProducts(project: projectA, member: .codex)
        XCTAssertEqual(installed, shared)
        XCTAssertTrue(installed.contains(.antigravity))
        XCTAssertTrue(installed.contains(.grok))
        XCTAssertFalse(installed.contains(.claude))
        XCTAssertTrue(installedProducts([record], states: ["codex": .present], identity: .hubAsset(assetID: assetA), project: nil).isEmpty)
        XCTAssertTrue(installedProducts([record], states: ["codex": .present], identity: .hubAsset(assetID: assetA), project: projectB).isEmpty)
        let messy = URL(fileURLWithPath: "/Users/test/project-a/./", isDirectory: true)
        XCTAssertEqual(installedProducts([record], states: ["codex": .present], identity: .hubAsset(assetID: assetA), project: messy), shared)
    }

    func testSameSlugOrOtherSourceDoesNotMatchTheHubAsset() throws {
        let otherAsset = try makeRecord(id: "other-asset", product: .claude, assetID: assetB)
        let external = try makeRecord(id: "external", product: .codex, assetID: assetA, origin: .externalPlugin(
            pluginID: "market", externalID: "skill-1", externalName: "Skill", hubAssetID: assetA, upstreamVersion: nil, contentDigest: "digest"))
        let checkout = try makeRecord(id: "checkout", product: .cursor, assetID: assetA, origin: .hubCheckout)
        let otherCheckout = try makeRecord(id: "other-checkout", product: .cursor, assetID: assetB, origin: .hubCheckout)
        let installed = installedProducts([otherAsset, external, checkout, otherCheckout], states: [
            "other-asset": .present, "external": .present, "checkout": .present, "other-checkout": .present,
        ], identity: .hubAsset(assetID: assetA), project: nil)
        XCTAssertEqual(installed, [.cursor])
    }

    func testExternalIdentityIgnoresSlugHubAssetAndOtherSources() throws {
        let hub = try makeRecord(id: "hub", product: .claude, assetID: assetA)
        let match = try makeRecord(id: "match", product: .codex, assetID: assetB, origin: .externalPlugin(
            pluginID: "market", externalID: "skill-1", externalName: "Skill", hubAssetID: assetA, upstreamVersion: "1", contentDigest: "digest"))
        let otherExternal = try makeRecord(id: "other", product: .cursor, assetID: assetA, origin: .externalPlugin(
            pluginID: "market", externalID: "skill-2", externalName: "Other", hubAssetID: nil, upstreamVersion: nil, contentDigest: "digest"))
        let otherPlugin = try makeRecord(id: "plugin", product: .claude, assetID: assetA, origin: .externalPlugin(
            pluginID: "other-market", externalID: "skill-1", externalName: "Skill", hubAssetID: nil, upstreamVersion: nil, contentDigest: "digest"))
        let installed = installedProducts([hub, match, otherExternal, otherPlugin], states: [
            "hub": .present, "match": .present, "other": .present, "plugin": .present,
        ], identity: .externalSource(pluginID: "market", externalID: "skill-1"), project: nil)
        XCTAssertEqual(installed, try sharedProducts(project: nil, member: .codex))
        XCTAssertFalse(installed.contains(.claude))
        XCTAssertFalse(installed.contains(.cursor))
    }

    func testMissingUnreadableAndUnknownRecordsAreNotInstalled() throws {
        let missing = try makeRecord(id: "missing", product: .claude, assetID: assetA)
        let unreadable = try makeRecord(id: "unreadable", product: .cursor, assetID: assetA)
        let unknown = try makeRecord(id: "unknown", product: .opencode, assetID: assetA)
        let modified = try makeRecord(id: "modified", product: .codex, assetID: assetA)
        let states: [String: InstallationLocalState] = [
            "missing": .missing, "unreadable": .unreadable, "unknown": .unknown, "modified": .modified,
        ]
        let installed = installedProducts([missing, unreadable, unknown, modified], states: states, identity: .hubAsset(assetID: assetA), project: nil)
        XCTAssertEqual(installed, try sharedProducts(project: nil, member: .codex))
        XCTAssertTrue(installedProducts([missing], states: ["missing": .missing], identity: .hubAsset(assetID: assetA), project: nil).isEmpty)
        XCTAssertTrue(installedProducts([modified], states: [:], identity: .hubAsset(assetID: assetA), project: nil).isEmpty)
        XCTAssertEqual(InstalledAgentChoice.proposedProducts(installed: []), [.claude])
    }

    func testPresentRecordAtAnotherDirectoryDoesNotFollowTheProductField() throws {
        let claudeRoot = try ManagedInstallationAuthorization(home: home, product: .claude, projectDirectory: nil).rootURL
        let misplaced = try makeRecord(id: "misplaced", product: .codex, assetID: assetA, rootURL: claudeRoot)
        let installed = installedProducts([misplaced], states: ["misplaced": .present], identity: .hubAsset(assetID: assetA), project: nil)
        XCTAssertEqual(installed, [.claude])
    }

    func testScopeFieldAndRootMustBothMatch() throws {
        let globalRoot = try ManagedInstallationAuthorization(home: home, product: .claude, projectDirectory: nil).rootURL
        let disagree = try makeRecord(id: "disagree", product: .claude, project: projectA, assetID: assetA, rootURL: globalRoot, storedProject: projectA)
        XCTAssertTrue(installedProducts([disagree], states: ["disagree": .present], identity: .hubAsset(assetID: assetA), project: nil).isEmpty)
        XCTAssertTrue(installedProducts([disagree], states: ["disagree": .present], identity: .hubAsset(assetID: assetA), project: projectA).isEmpty)
    }

    func testAMissingSiblingDoesNotClearAPresentSharedDirectory() throws {
        let present = try makeRecord(id: "present", product: .codex, assetID: assetA)
        let missing = try makeRecord(id: "missing", product: .grok, assetID: assetA)
        let installed = installedProducts([present, missing], states: ["present": .present, "missing": .missing], identity: .hubAsset(assetID: assetA), project: nil)
        XCTAssertEqual(installed, try sharedProducts(project: nil, member: .cline))
    }

    func testManualSelectionSurvivesLaterRecordsUntilScopeChanges() {
        var session = InstalledAgentChoiceSession()
        XCTAssertEqual(session.products(proposed: [.claude], context: "global"), [.claude])
        session.userEdited([.cursor], context: "global")
        XCTAssertEqual(session.products(proposed: [.codex, .grok, .cline], context: "global"), [.cursor])
        session.userEdited([], context: "global")
        XCTAssertEqual(session.products(proposed: [.claude], context: "global"), [])
        session.noteContext("global")
        XCTAssertTrue(session.products(proposed: [.codex], context: "global").isEmpty)

        session.userEdited([.cursor], context: "global")
        session.noteContext("project\n/Users/test/project-a")
        XCTAssertEqual(session.products(proposed: [.claude], context: "project\n/Users/test/project-a"), [.claude])
        session.noteContext("global")
        XCTAssertEqual(session.products(proposed: [.codex, .grok], context: "global"), [.codex, .grok])

        session.userEdited([.cursor], context: "project\n/Users/test/project-a")
        session.noteContext("project\n/Users/test/project-a")
        XCTAssertEqual(session.products(proposed: [.claude], context: "project\n/Users/test/project-a"), [.cursor])
    }

    func testIntegrityMapsOntoLocalPresence() {
        XCTAssertEqual(InstallationLocalState(ManagedInstallationStatus.intact), .present)
        XCTAssertEqual(InstallationLocalState(ManagedInstallationStatus.modified), .modified)
        XCTAssertEqual(InstallationLocalState(ManagedInstallationStatus.missing), .missing)
        XCTAssertEqual(InstallationLocalState(ManagedInstallationStatus.unreadable), .unreadable)
        XCTAssertEqual(InstalledAgentChoice.localStates(for: ["row": .intact]), ["row": .present])
    }

    private func installedProducts(
        _ records: [ManagedInstallationRecord],
        states: [String: InstallationLocalState],
        identity: InstalledSkillIdentity,
        project: URL?
    ) -> Set<LocalAgentProduct> {
        InstalledAgentChoice.installedProducts(records: records, localStates: states, identity: identity, home: home, projectDirectory: project)
    }

    private func sharedProducts(project: URL?, member: LocalAgentProduct) throws -> Set<LocalAgentProduct> {
        let destinations = try InstallationAgentSelection.destinations(products: Array(LocalAgentProduct.allCases), home: home, projectDirectory: project)
        let group = try XCTUnwrap(destinations.first { $0.products.contains(member) })
        return Set(group.products)
    }

    private func makeRecord(
        id: String,
        product: LocalAgentProduct,
        project: URL? = nil,
        assetID: String,
        slug: String = "shared-slug",
        rootURL: URL? = nil,
        storedProject: URL? = nil,
        origin: ManagedInstallationOrigin? = nil
    ) throws -> ManagedInstallationRecord {
        let authorization = try ManagedInstallationAuthorization(home: home, product: product, projectDirectory: project)
        var record = ManagedInstallationRecord(
            id: id, identity: .localOnly, assetID: assetID, assetName: "Sample", slug: slug, bindingID: nil,
            revisionID: "revision", automaticUpdates: true, product: product, scope: authorization.scope,
            homeDirectory: home, projectDirectory: storedProject ?? authorization.projectDirectory,
            configurationRoot: authorization.configurationRoot, rootURL: rootURL ?? authorization.rootURL,
            entityURL: (rootURL ?? authorization.rootURL).appendingPathComponent(slug), logicalRoot: authorization.logicalRoot,
            outputDigest: String(repeating: "a", count: 64), fileHashes: ["SKILL.md": String(repeating: "b", count: 64)],
            filesystemIdentity: identity, fileIdentities: ["SKILL.md": identity], updatedAt: Date(),
            planID: "plan", operationID: "operation", attemptID: "attempt",
            ownerSetDigest: String(repeating: "c", count: 64), targetGroupID: "group", receiptPending: false)
        if let origin { record.origin = origin }
        return record
    }
}
