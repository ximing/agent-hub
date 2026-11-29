import AgentHubContract
import AgentHubCore
@testable import AgentHubUI
import Foundation
import XCTest

@MainActor
final class InstallationStateTests: XCTestCase {
    func testCloudFailureNeverBecomesInstalledOrWritesNativeDirectory() async throws {
        let test = try await setup()
        defer { try? FileManager.default.removeItem(at: test.root) }
        let asset = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill")
        test.fake.assetResults[asset.id.raw] = .success(asset)
        test.fake.revisionResults["\(asset.id.raw)/\(asset.headRevisionId!.raw)"] = .failure(HubClientError.transport("revision read offline"))
        await test.model.install(asset: asset, product: .claude)
        XCTAssertEqual(test.model.phase, .waitingForNetwork)
        XCTAssertEqual(test.model.failure?.code, "TRANSPORT")
        XCTAssertNotNil(test.model.failure)
        XCTAssertTrue(test.model.records.isEmpty)
        XCTAssertEqual(test.model.installedCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: test.home.appendingPathComponent(".claude/skills/review/SKILL.md").path))
        XCTAssertTrue(test.fake.bindingRequests.isEmpty)
    }

    func testEmptyInventoryAutomaticPollDoesNotCallReadinessOrCreateRelations() async throws {
        let test = try await setup()
        defer { try? FileManager.default.removeItem(at: test.root) }
        await test.model.checkForUpdates()
        XCTAssertEqual(test.fake.installationReadinessCalls, 0)
        XCTAssertTrue(test.fake.bindingRequests.isEmpty)
        XCTAssertEqual(test.model.phase, .idle)
    }

    func testEmptyAgentSelectionFailsBeforeAnyRemoteMutation() async throws {
        let test = try await setup()
        defer { try? FileManager.default.removeItem(at: test.root) }
        let asset = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill")
        await test.model.install(asset: asset, products: [])
        XCTAssertEqual(test.model.failure?.code, "INVALID_REQUEST")
        XCTAssertEqual(test.model.failure?.message, "请至少选择一个 Agent。")
        XCTAssertEqual(test.fake.installationReadinessCalls, 0)
        XCTAssertTrue(test.fake.assetQueries.isEmpty)
        XCTAssertNil(test.model.installConfirmationProduct)
    }

    func testFailedAgentStopsTheRestOfTheSelection() async throws {
        let test = try await setup()
        defer { try? FileManager.default.removeItem(at: test.root) }
        let asset = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill")
        test.fake.assetResults[asset.id.raw] = .success(asset)
        test.fake.revisionResults["\(asset.id.raw)/\(asset.headRevisionId!.raw)"] = .failure(HubClientError.transport("revision read offline"))
        await test.model.install(asset: asset, products: [.cursor, .claude])
        XCTAssertEqual(test.model.phase, .waitingForNetwork)
        XCTAssertEqual(test.model.failure?.code, "TRANSPORT")
        XCTAssertEqual(test.fake.installationReadinessCalls, 1, "Cursor must not start after Claude fails")
        XCTAssertNil(test.model.installConfirmationProduct)
        XCTAssertTrue(test.model.records.isEmpty)
    }

    func testUnsupportedTypeFailsBeforeAnyRemoteMutation() async throws {
        let test = try await setup()
        defer { try? FileManager.default.removeItem(at: test.root) }
        let prompt = try ModelTestFixtures.asset()
        await test.model.install(asset: prompt, product: .claude)
        XCTAssertEqual(test.model.failure?.code, "UNSUPPORTED")
        XCTAssertTrue(test.fake.bindingRequests.isEmpty)
        XCTAssertTrue(test.fake.assetQueries.isEmpty)
    }

    func testInvalidationRejectsLateAssetResponseAndRevokesWriteAdmission() async throws {
        let test = try await setup()
        defer { try? FileManager.default.removeItem(at: test.root) }
        let asset = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill")
        let entered = expectation(description: "asset read entered")
        var continuation: CheckedContinuation<Asset, Error>?
        test.fake.assetHandler = { _ in try await withCheckedThrowingContinuation { continuation = $0; entered.fulfill() } }
        let oldAccess = test.model.installationWriteAccess
        let request = Task { await test.model.install(asset: asset, product: .claude) }
        await fulfillment(of: [entered], timeout: 1)
        test.model.invalidateAccountScope()
        continuation?.resume(returning: asset)
        await request.value
        XCTAssertFalse(oldAccess.isActive)
        XCTAssertEqual(test.model.phase, .idle)
        XCTAssertTrue(test.model.records.isEmpty)
        XCTAssertTrue(test.fake.bindingRequests.isEmpty)
    }

    func testConcurrentInstallIsCoalescedWhilePreparing() async throws {
        let test = try await setup()
        defer { try? FileManager.default.removeItem(at: test.root) }
        let asset = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill")
        let entered = expectation(description: "first asset")
        var continuation: CheckedContinuation<Asset, Error>?
        var reads = 0
        test.fake.assetHandler = { _ in
            reads += 1
            return try await withCheckedThrowingContinuation { continuation = $0; entered.fulfill() }
        }
        let request = Task { await test.model.install(asset: asset, product: .claude) }
        await fulfillment(of: [entered], timeout: 1)
        await test.model.install(asset: asset, product: .codex)
        XCTAssertEqual(reads, 1)
        continuation?.resume(returning: asset)
        await request.value
    }

    private func setup() async throws -> (model: InstallationModel, fake: FakeHub, root: URL, home: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("installation-state-\(UUID().uuidString)")
        let home = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let fake = FakeHub()
        _ = try await makeModelTestApp(fake: fake)
        fake.installationReadinessResult = .success(try modelDecode(InstallationReadiness.self, [
            "protocolVersion":1,"adapterVersion":"2026-11-22","exactRevisionCompile":true,"nativeSkillEntry":"native-skill-directory",
            "nativeSkillTargets":[["product":"claude","scope":"user","logicalRoot":"claudeUserSkills","deploymentEnabled":true,"profileVersion":"fixture"],
                                  ["product":"codex","scope":"user","logicalRoot":"agentsUserSkills","deploymentEnabled":true,"profileVersion":"fixture"]],
        ]))
        let base = URL(string: "https://install-test.invalid")!
        let credentials = try SessionCredentialConfiguration(serviceURL: base, store: InMemoryCredentialStore(), preferences: MemorySessionAccountPreferences())
        let session = SessionModel(credentials: credentials) { _ in fake }
        await session.signIn(displayName: "test", password: "test-password")
        // The installation coordinator resolves an existing local identity without registering another device.
        try LocalInstallationStore(directory: root.appendingPathComponent("state")).record(serviceURL: base.absoluteString,
            accountID: "11111111-1111-4111-8111-111111111111", deviceID: ModelTestIDs.device)
        return (InstallationModel(session: session, stateDirectory: root.appendingPathComponent("state"), homeDirectory: home), fake, root, home)
    }
}
