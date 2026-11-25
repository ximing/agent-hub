import AgentHubCore
import Foundation
import XCTest
@testable import AgentHubUI

@MainActor
final class LocalInventoryModelTests: XCTestCase {
    private func fixture() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("inventory-ui-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }
    private func skill(_ root: URL, name: String = "review") throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "---\nname: \(name)\ndescription: 中文说明保持可读\n---\nPrivate body must stay local.\n".write(to: root.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("references"), withIntermediateDirectories: true)
        try "reference".write(to: root.appendingPathComponent("references/detail.md"), atomically: true, encoding: .utf8)
    }
    private func root(_ model: LocalInventoryModel, product: LocalAgentProduct, project: String? = nil) throws -> InventoryRoot {
        let profile = try XCTUnwrap(model.profiles.first { $0.product == product })
        return try XCTUnwrap(model.roots.first { $0.profileID == profile.id && $0.format == .skills && $0.scope.projectID == project })
    }

    func testSlowStartupDoesNotBlockMainActorAndCancelRejectsLateCatalog() async throws {
        let home = try fixture()
        try skill(home.appendingPathComponent(".agents/skills/review"))
        let entered = expectation(description: "background startup entered")
        let gate = SuspendedInventoryStartup(entered: entered)
        let model = LocalInventoryModel(defaults: nil, home: home, startupLoader: { home, state, profiles, projects in
            await gate.load(home: home, state: state, profiles: profiles, projects: projects)
        })
        let hadEntered = await gate.hasEntered()
        XCTAssertFalse(hadEntered)
        let refresh = Task { await model.refresh() }
        await fulfillment(of: [entered], timeout: 2)
        let heartbeat = expectation(description: "main actor remains responsive")
        Task { @MainActor in model.query = "responsive"; heartbeat.fulfill() }
        await fulfillment(of: [heartbeat], timeout: 2)
        let usedMainThread = await gate.startedOnMainThread()
        XCTAssertFalse(usedMainThread)
        model.cancel()
        XCTAssertFalse(model.isScanning)
        XCTAssertTrue(model.preparationCanceled)
        await gate.release()
        await refresh.value
        XCTAssertNil(model.snapshot)
        XCTAssertNil(model.index)
        XCTAssertEqual(model.query, "responsive")
    }

    func testCachedProjectionsInvalidateAfterSearchScopeAndSnapshotChanges() async throws {
        let home = try fixture(), project = home.appendingPathComponent("checkout")
        let alpha = home.appendingPathComponent(".agents/skills/alpha")
        try skill(alpha, name: "alpha")
        try skill(home.appendingPathComponent(".agents/skills/beta"), name: "beta")
        try skill(project.appendingPathComponent(".agents/skills/alpha"), name: "alpha")
        let model = LocalInventoryModel(defaults: nil, home: home)
        model.addProject(project)
        await model.refresh()
        model.query = "alpha"
        XCTAssertEqual(model.filteredAssets.count, 2)
        XCTAssertEqual(model.filteredAssets.count, 2)
        model.projectFilter = "global"
        XCTAssertEqual(model.filteredAssets.count, 1)
        model.query = "beta"
        XCTAssertEqual(model.filteredAssets.count, 1)
        model.query = "alpha"
        try FileManager.default.removeItem(at: alpha)
        await model.refresh()
        XCTAssertTrue(model.filteredAssets.isEmpty)
        model.projectFilter = "all"
        XCTAssertEqual(model.filteredAssets.count, 1)
        XCTAssertEqual(model.index?.confirmedInstanceIDs.count, model.snapshot?.confirmedInstanceCount)
    }

    func testFirstLaunchAutomaticallyListsLocalAssetsWithoutDirectorySelection() async throws {
        let home = try fixture()
        try skill(home.appendingPathComponent(".agents/skills/review"))
        let model = LocalInventoryModel(defaults: nil, home: home)
        XCTAssertFalse(model.authorizedRootIDs.isEmpty)
        XCTAssertFalse(model.presentsAuthorization)
        await model.refreshIfNeeded()
        XCTAssertEqual(model.snapshot?.confirmedInstanceCount, 1)
        XCTAssertEqual(model.filteredAssets.first?.name, "review")
        XCTAssertFalse(model.presentsAuthorization)
    }

    func testBuildSixEmptyFirstUseSelectionMigratesToAutomaticDiscovery() async throws {
        let home = try fixture(), suite = "inventory-migration-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try skill(home.appendingPathComponent(".agents/skills/review"))
        _ = LocalInventoryModel(defaults: defaults, home: home)
        let key = "hub.localInventory.authorization.v1"
        var legacy = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(defaults.data(forKey: key))) as? [String: Any])
        legacy.removeValue(forKey: "automaticStartupVersion")
        legacy["authorizedRootIDs"] = []
        defaults.set(try JSONSerialization.data(withJSONObject: legacy), forKey: key)
        let migrated = LocalInventoryModel(defaults: defaults, home: home)
        await migrated.refreshIfNeeded()
        XCTAssertEqual(migrated.snapshot?.confirmedInstanceCount, 1)
        XCTAssertFalse(migrated.presentsAuthorization)
    }

    func testDeliberatelyDisabledDiscoveryStaysDisabledAfterRestartWithoutPicker() async throws {
        let home = try fixture(), suite = "inventory-disabled-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try skill(home.appendingPathComponent(".agents/skills/review"))
        let first = LocalInventoryModel(defaults: defaults, home: home)
        first.authorize(rootIDs: [])
        let restored = LocalInventoryModel(defaults: defaults, home: home)
        await restored.refreshIfNeeded()
        XCTAssertTrue(restored.authorizedRootIDs.isEmpty)
        XCTAssertEqual(restored.snapshot?.confirmedInstanceCount, 0)
        XCTAssertFalse(restored.presentsAuthorization)
    }

    func testOwnInstallationRecordsAppearAutomaticallyAndRefreshFindsNewRecords() async throws {
        let home = try fixture()
        let state = home.appendingPathComponent("Library/Application Support/AgentHub")
        let model = LocalInventoryModel(defaults: nil, home: home)
        await model.refreshIfNeeded()
        XCTAssertTrue(model.historyManifestURLs.isEmpty)
        let manifest = InstallManifest(entries: [InstallRecord(logicalRoot: "claudeUserSkillLink",
            relativePath: "missing", revisionId: "historical", contentDigest: "old",
            generation: "1", ownerIds: ["unverified-owner"])])
        try await LocalStateStore(directory: state).writeManifest(manifest)
        await model.refresh()
        XCTAssertEqual(model.snapshot?.managementRecords.count, 1)
        XCTAssertEqual(model.unmatchedInstallationRecords.count, 1)
        XCTAssertEqual(model.unmatchedInstallationRecords.first?.state, .missing)
        XCTAssertEqual(model.snapshot?.confirmedInstanceCount, 0)
        XCTAssertFalse(model.presentsAuthorization)
    }

    func testRememberedProjectMappingIsDiscoveredWithoutSelectingProjectAgain() async throws {
        let home = try fixture(), project = home.appendingPathComponent("checkout")
        let state = home.appendingPathComponent("Library/Application Support/AgentHub")
        try skill(project.appendingPathComponent(".agents/skills/review"))
        try LocalCheckoutStore(directory: state).remember(LocalCheckout(deviceProjectID: "mapping",
            projectID: "project", localInstanceID: "checkout", directoryPath: project.path))
        let model = LocalInventoryModel(defaults: nil, home: home)
        await model.refreshIfNeeded()
        XCTAssertEqual(model.projects.count, 1)
        XCTAssertEqual(model.snapshot?.confirmedInstanceCount, 1)
        XCTAssertTrue(model.snapshot?.exposures.contains { $0.scope.projectID == model.projects.first?.id } == true)
        XCTAssertFalse(model.presentsAuthorization)
    }

    func testTwoViewsShareFactsWithoutCloudAndNavigateSameSharedInstance() async throws {
        let home = try fixture()
        try skill(home.appendingPathComponent(".agents/skills/review"))
        let links = home.appendingPathComponent(".claude/skills")
        try FileManager.default.createDirectory(at: links, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: links.appendingPathComponent("review").path,
            withDestinationPath: home.appendingPathComponent(".agents/skills/review").path)
        let model = LocalInventoryModel(defaults: nil, home: home)
        let claude = try root(model, product: .claude), codex = try root(model, product: .codex)
        model.authorize(rootIDs: [claude.id, codex.id])
        await model.refresh()
        let snapshot = try XCTUnwrap(model.snapshot)
        XCTAssertEqual(snapshot.confirmedInstanceCount, 1)
        XCTAssertEqual(snapshot.assets.count, 1, "scripts/references do not become assets")
        XCTAssertEqual(model.filteredAssets.count, 1)
        let asset = try XCTUnwrap(snapshot.assets.first)
        let instance = try XCTUnwrap(snapshot.instances(for: asset.id).first)
        let exposure = try XCTUnwrap(snapshot.exposures(for: instance.id).first { $0.profileID == claude.profileID })
        XCTAssertEqual(Set(snapshot.exposures(for: instance.id).map(\.profileID)).count, 2)
        model.selectAsset(id: asset.id, instanceID: instance.id)
        model.query = "中文说明"
        model.kindFilter = "skill"
        model.showAgent(for: exposure)
        XCTAssertEqual(model.agentExposures.first?.instanceID, instance.id)
        XCTAssertEqual(model.agentExposures.first?.entryURL, links.appendingPathComponent("review"))
        model.showAsset(for: exposure)
        XCTAssertEqual(model.selectedAssetID, asset.id)
        XCTAssertEqual(model.selectedInstanceID, instance.id)
        XCTAssertEqual(model.selectedExposureID, exposure.id)
        XCTAssertEqual(model.query, "中文说明")
        XCTAssertEqual(model.kindFilter, "skill")
        XCTAssertEqual(model.filteredAssets.map(\.id), [asset.id])
        XCTAssertEqual(model.snapshot?.generation, snapshot.generation, "Changing perspective never triggers another scan")
        XCTAssertTrue(model.selectedAsset?.summary.contains("中文说明") == true)
    }

    func testProjectContextInheritsGlobalButPreservesSameNameCopy() async throws {
        let home = try fixture(), project = home.appendingPathComponent("project")
        try skill(home.appendingPathComponent(".agents/skills/review"))
        try skill(project.appendingPathComponent(".agents/skills/review"))
        let model = LocalInventoryModel(defaults: nil, home: home)
        model.addProject(project)
        let projectID = try XCTUnwrap(model.projects.first?.id)
        let global = try root(model, product: .codex), local = try root(model, product: .codex, project: projectID)
        model.authorize(rootIDs: [global.id, local.id]); await model.refresh()
        XCTAssertEqual(model.snapshot?.confirmedInstanceCount, 2)
        XCTAssertEqual(model.snapshot?.assets.count, 2)
        model.selectedProfileID = global.profileID; model.projectFilter = projectID
        XCTAssertEqual(Set(model.agentExposures.compactMap(\.instanceID)).count, 2)
        XCTAssertEqual(Set(model.agentExposures.map(\.visibility)), [.unknown])
        model.projectFilter = "global"
        XCTAssertEqual(model.agentExposures.count, 1)
        model.selectedProfileID = nil; model.projectFilter = "all"; model.statusFilter = "duplicate"
        XCTAssertEqual(model.filteredAssets.count, 2)
    }

    func testPreferenceRestoresOnlyAuthorizationAndRescansAfterRestart() async throws {
        let home = try fixture(), suite = "inventory-qa-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try skill(home.appendingPathComponent(".agents/skills/review"))
        let first = LocalInventoryModel(defaults: defaults, home: home)
        let chosen = try root(first, product: .codex)
        first.authorize(rootIDs: [chosen.id]); await first.refresh()
        XCTAssertEqual(first.snapshot?.confirmedInstanceCount, 1)
        let preferences = defaults.dictionaryRepresentation()
        for value in preferences.values {
            if let data = value as? Data {
                XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("Private body must stay local"))
            }
        }
        let second = LocalInventoryModel(defaults: defaults, home: home)
        XCTAssertNil(second.snapshot)
        XCTAssertEqual(second.authorizedRootIDs, [chosen.id])
        await second.refreshIfNeeded()
        XCTAssertEqual(second.snapshot?.confirmedInstanceCount, 1)
        let generation = second.snapshot?.generation
        await second.refreshIfNeeded()
        XCTAssertEqual(second.snapshot?.generation, generation)
    }

    func testRevokingDuringScanPreventsLateSnapshotPublication() async throws {
        let home = try fixture()
        try skill(home.appendingPathComponent(".agents/skills/review"))
        let model = LocalInventoryModel(defaults: nil, home: home)
        let chosen = try root(model, product: .codex)
        model.authorize(rootIDs: [chosen.id])
        let refresh = Task { await model.refresh() }
        for _ in 0..<100 where !model.isScanning { await Task.yield() }
        model.authorize(rootIDs: [])
        await refresh.value
        XCTAssertNil(model.snapshot)
        XCTAssertFalse(model.isScanning)
        XCTAssertTrue(model.filteredAssets.isEmpty)
    }

    func testCloudFailureAndLogoutKeepSameLocalSnapshotAndSelections() async throws {
        let home = try fixture()
        try skill(home.appendingPathComponent(".agents/skills/review"))
        let local = LocalInventoryModel(defaults: nil, home: home)
        let chosen = try root(local, product: .codex)
        local.authorize(rootIDs: [chosen.id]); await local.refresh()
        let before = try XCTUnwrap(local.snapshot)
        let asset = try XCTUnwrap(before.assets.first)
        local.selectAsset(id: asset.id, instanceID: before.instances.first?.id)
        let fake = FakeHub(), app = try await makeModelTestApp(fake: fake)
        fake.bindingListHandler = { _ in throw HubClientError.transport("offline") }
        await app.bindingManagement.refresh()
        XCTAssertEqual(app.bindingManagement.failure?.code, "TRANSPORT")
        XCTAssertEqual(local.snapshot, before)
        await app.session.logout()
        XCTAssertFalse(app.session.authenticated)
        XCTAssertTrue(app.bindingManagement.items.isEmpty)
        XCTAssertEqual(local.snapshot, before)
        XCTAssertEqual(local.selectedAssetID, asset.id)
        XCTAssertEqual(local.filteredAssets.count, 1)
    }

    func testMissingSelectedPathDoesNotNavigateToSameNamedCopy() async throws {
        let home = try fixture()
        let package = home.appendingPathComponent(".agents/skills/review")
        try skill(package)
        try skill(home.appendingPathComponent(".agents/skills/independent"))
        let model = LocalInventoryModel(defaults: nil, home: home)
        let chosen = try root(model, product: .codex)
        model.authorize(rootIDs: [chosen.id]); await model.refresh()
        XCTAssertEqual(model.snapshot?.confirmedInstanceCount, 2)
        let entrance = try XCTUnwrap(model.snapshot?.exposures.first { $0.entryURL.path == package.path })
        let instance = try XCTUnwrap(model.snapshot?.instances.first { $0.id == entrance.instanceID })
        XCTAssertEqual(instance.entityURL.lastPathComponent, package.lastPathComponent)
        model.selectAsset(id: instance.assetID, instanceID: instance.id)
        try FileManager.default.removeItem(at: package)
        await model.refresh()
        XCTAssertNil(model.selectedAsset)
        XCTAssertEqual(model.selectedInstanceID, instance.id)
        XCTAssertEqual(model.snapshot?.confirmedInstanceCount, 1)
    }
}

private actor SuspendedInventoryStartup {
    let entered: XCTestExpectation
    private var continuation: CheckedContinuation<Void, Never>?
    private var enteredOnMainThread = false
    private var enteredCount = 0
    init(entered: XCTestExpectation) { self.entered = entered }
    func load(home: URL, state: URL?, profiles: [LocalAgentProfile], projects: [InventoryProject]) async -> InventoryStartupCatalog {
        await withCheckedContinuation { continuation in
            enteredOnMainThread = Thread.isMainThread; enteredCount += 1
            self.continuation = continuation; entered.fulfill()
        }
        return InventoryStartupCatalog.make(home: home, applicationSupport: state, profiles: profiles, projects: projects)
    }
    func hasEntered() -> Bool { enteredCount > 0 }
    func startedOnMainThread() -> Bool { enteredOnMainThread }
    func release() { continuation?.resume(); continuation = nil }
}
