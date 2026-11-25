import AgentHubContract
import AgentHubCore
@testable import AgentHubUI
import Foundation
import XCTest

@MainActor
final class InstallationIOTests: XCTestCase {
    private let accountA = "11111111-1111-4111-8111-111111111111"
    private let accountB = "22222222-2222-4222-8222-222222222222"
    private let device = ModelTestIDs.device
    private let service = "https://installation-test.invalid"

    func testForegroundSyncWithSameCursorDoesNotRewriteDeviceFile() async throws {
        let setup = try await signedIn()
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        try setup.store.setSyncCursor("7", serviceURL: service, accountID: accountA)
        let file = setup.directory.appendingPathComponent("installations.json")
        let before = try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber
        setup.fake.syncHandler = { _ in try self.page(cursor: "7") }
        await setup.model.pollSyncOnce()
        XCTAssertEqual(setup.fake.syncQueries, ["7"])
        XCTAssertEqual(before, try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber)
        XCTAssertEqual(try setup.store.deviceID(serviceURL: service, accountID: accountA), device)
    }

    func testLateSyncAfterAccountSwitchDoesNotWriteCursorOrLoadNewAccount() async throws {
        let setup = try await signedIn()
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        try setup.store.setSyncCursor("3", serviceURL: service, accountID: accountA)
        try setup.store.record(serviceURL: service, accountID: accountB, deviceID: device)
        try setup.store.setSyncCursor("4", serviceURL: service, accountID: accountB)
        let entered = expectation(description: "old sync entered")
        var continuation: CheckedContinuation<SyncPage, Error>?
        setup.fake.syncHandler = { _ in try await withCheckedThrowingContinuation { continuation = $0; entered.fulfill() } }
        let pending = Task { await setup.model.pollSyncOnce() }
        await fulfillment(of: [entered], timeout: 1)
        setup.fake.meResult = .success(try profile(account: accountB))
        await setup.model.session.signIn(displayName: "other", password: "test-password")
        XCTAssertEqual(setup.model.session.accountID, accountB)
        continuation?.resume(returning: try page(cursor: "99", reset: true))
        await pending.value
        XCTAssertEqual(try setup.store.syncCursor(serviceURL: service, accountID: accountA), "3")
        XCTAssertEqual(try setup.store.syncCursor(serviceURL: service, accountID: accountB), "4")
        XCTAssertTrue(setup.fake.assetQueries.isEmpty)
    }

    func testCanceledSessionAccessRejectsPreviouslyCapturedQueuedWrite() async throws {
        let setup = try await signedIn()
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        let access = setup.model.session.installationAccess
        setup.model.session.cancelReads()
        let repository = try XCTUnwrap(setup.model.session.installationRepository)
        do {
            _ = try await repository.setSyncCursorIfChanged("99", serviceURL: service, accountID: accountA, access: access)
            XCTFail("previous session lease must be rejected")
        } catch is CancellationError {}
        XCTAssertEqual(try setup.store.syncCursor(serviceURL: service, accountID: accountA), "0")
    }

    private func signedIn() async throws -> (model: AppModel, fake: FakeHub, store: LocalInstallationStore, directory: URL) {
        let fake = FakeHub()
        _ = try await makeModelTestApp(fake: fake)
        fake.meResult = .success(try profile(account: accountA))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("installation-gui-\(UUID().uuidString)")
        let store = LocalInstallationStore(directory: directory)
        try store.record(serviceURL: service, accountID: accountA, deviceID: device)
        let credentials = try SessionCredentialConfiguration(serviceURL: URL(string: service)!,
            store: InMemoryCredentialStore(), preferences: MemorySessionAccountPreferences())
        let model = AppModel(credentials: credentials, installationStore: store) { _ in fake }
        await model.session.signIn(displayName: "test", password: "test-password")
        XCTAssertTrue(model.session.authenticated); XCTAssertEqual(model.session.thisDeviceID, device)
        return (model, fake, store, directory)
    }

    private func page(cursor: String, reset: Bool = false) throws -> SyncPage {
        try modelDecode(SyncPage.self, ["cursor":cursor,"resetRequired":reset,"more":false,"changes":[]])
    }
    private func profile(account: String) throws -> Me {
        try modelDecode(Me.self, [
            "account":["id":account,"displayName":"test","createdAt":ModelTestFixtures.timestamp],
            "devices":[["id":device,"userId":account,"name":"test Mac","credentialId":NSNull(),
                        "lastSeenAt":NSNull(),"createdAt":ModelTestFixtures.timestamp]],
        ])
    }
}
