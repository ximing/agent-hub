import AgentHubContract
import AgentHubCore
import AgentHubUI
import XCTest

@MainActor
final class BindingSubscribeTests: XCTestCase {
    private let account = "11111111-1111-4111-8111-111111111111"
    private let localInstance = "abababab-abab-4aba-8aba-abababababab"
    private let subscriptionID = "cdcdcdcd-cdcd-4cdc-8cdc-cdcdcdcdcdcd"

    func testProjectSubscriptionUsesCheckoutAndGenerationZero() async throws {
        let harness = try await signedIn()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let checkouts = LocalCheckoutStore(directory: directory)
        try checkouts.remember(LocalCheckout(
            deviceProjectID: "bcbcbcbc-bcbc-4bcb-8bcb-bcbcbcbcbcbc",
            projectID: ModelTestIDs.project,
            localInstanceID: localInstance,
            directoryPath: directory.path
        ))
        let binding = BindingModel(session: harness.session, checkouts: checkouts)
        binding.scope = "project"
        binding.projectID = ModelTestIDs.project
        binding.product = "claude"
        binding.revisionMode = .followLatest
        harness.fake.bindingResult = .success(try projectBinding(generation: "1"))
        harness.fake.subscriptionHandler = { request in
            let next = request.baseGeneration == "0" ? "1" : "2"
            return try self.subscription(generation: next, instances: request.localInstanceIds)
        }
        let asset = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill")
        await binding.submitAndSubscribe(asset: asset)
        XCTAssertEqual(harness.fake.subscriptionRequests.map(\.baseGeneration), ["0"])
        XCTAssertEqual(harness.fake.subscriptionRequests.first?.localInstanceIds, [localInstance])
        XCTAssertEqual(binding.subscriptionStatus, "已订阅到此 Mac；这不是安装。")
        XCTAssertFalse(binding.installed)
        await binding.subscribeThisDevice()
        XCTAssertEqual(harness.fake.subscriptionRequests.map(\.baseGeneration), ["0", "1"])
        XCTAssertNil(binding.failure)
    }

    func testNewBindingResetsSubscriptionGeneration() async throws {
        let harness = try await signedIn()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let checkouts = LocalCheckoutStore(directory: directory)
        try checkouts.remember(LocalCheckout(
            deviceProjectID: "bcbcbcbc-bcbc-4bcb-8bcb-bcbcbcbcbcbc",
            projectID: ModelTestIDs.project,
            localInstanceID: localInstance,
            directoryPath: directory.path
        ))
        let binding = BindingModel(session: harness.session, checkouts: checkouts)
        binding.scope = "project"
        binding.projectID = ModelTestIDs.project
        binding.product = "claude"
        binding.revisionMode = .followLatest
        harness.fake.bindingResult = .success(try projectBinding(generation: "1"))
        harness.fake.subscriptionHandler = { request in
            try self.subscription(generation: "1", instances: request.localInstanceIds)
        }
        let asset = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill")
        await binding.submitAndSubscribe(asset: asset)
        await binding.subscribeThisDevice()
        await binding.submitAndSubscribe(asset: asset)
        XCTAssertEqual(harness.fake.subscriptionRequests.map(\.baseGeneration), ["0", "1", "0"])
    }

    func testProjectSubscriptionWithoutCheckoutDoesNotCallTheServer() async throws {
        let harness = try await signedIn()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let binding = BindingModel(session: harness.session, checkouts: LocalCheckoutStore(directory: directory))
        binding.scope = "project"
        binding.projectID = ModelTestIDs.project
        binding.product = "claude"
        binding.revisionMode = .followLatest
        harness.fake.bindingResult = .success(try projectBinding(generation: "1"))
        let asset = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill")
        await binding.submitAndSubscribe(asset: asset)
        XCTAssertTrue(harness.fake.subscriptionRequests.isEmpty)
        XCTAssertEqual(binding.failure?.message, "先为这个项目选择本机目录。")
        XCTAssertEqual(binding.subscriptionStatus, "")
        XCTAssertFalse(binding.installed)
    }

    func testUserSubscriptionUsesThisDeviceAndGenerationZero() async throws {
        let harness = try await signedIn()
        let binding = BindingModel(session: harness.session, checkouts: LocalCheckoutStore(directory: FileManager.default.temporaryDirectory))
        binding.scope = "user"
        binding.product = "claude"
        binding.revisionMode = .followLatest
        harness.fake.bindingResult = .success(try ModelTestFixtures.binding(generation: "1"))
        harness.fake.subscriptionHandler = { request in
            try self.subscription(generation: "1", instances: request.localInstanceIds)
        }
        let asset = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill")
        await binding.submitAndSubscribe(asset: asset)
        XCTAssertEqual(harness.fake.subscriptionRequests.map(\.baseGeneration), ["0"])
        XCTAssertEqual(harness.fake.subscriptionRequests.first?.localInstanceIds, [ModelTestIDs.device])
        XCTAssertFalse(binding.installed)
    }

    private func signedIn() async throws -> (session: SessionModel, fake: FakeHub) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let service = URL(string: "http://127.0.0.1:3040")!
        let installations = LocalInstallationStore(directory: root)
        try installations.record(serviceURL: service.absoluteString, accountID: account, deviceID: ModelTestIDs.device)
        let credentials = try SessionCredentialConfiguration(
            serviceURL: service,
            store: InMemoryCredentialStore(),
            preferences: MemorySessionAccountPreferences()
        )
        let fake = FakeHub()
        fake.loginResult = .success(LoginResponse(token: "session-bearer"))
        fake.issueResult = .success(try JSONDecoder().decode(IssueAccessTokenResponse.self, from: Data("""
        {"accessToken":{"id":"12121212-1212-4121-8121-121212121212","userId":"\(account)","deviceId":"\(ModelTestIDs.device)","preview":"ah_pat_abcd","createdAt":"2026-11-22T12:00:00.000Z","revokedAt":null},"token":"ah_pat_plaintext_0123456789"}
        """.utf8)))
        fake.meResult = .success(try JSONDecoder().decode(Me.self, from: Data("""
        {"account":{"id":"\(account)","displayName":"agent-hub","createdAt":"2026-11-22T12:00:00.000Z"},"devices":[{"id":"\(ModelTestIDs.device)","userId":"\(account)","name":"Mac","credentialId":null,"lastSeenAt":null,"createdAt":"2026-11-22T12:00:00.000Z"}]}
        """.utf8)))
        let session = SessionModel(credentials: credentials, installationStore: installations) { _ in fake }
        await session.signIn(displayName: "agent-hub", password: "secret")
        XCTAssertEqual(session.thisDeviceID, ModelTestIDs.device)
        XCTAssertTrue(session.authenticated)
        return (session, fake)
    }

    private func projectBinding(generation: String) throws -> Binding {
        try modelDecode(Binding.self, [
            "id": ModelTestIDs.binding,
            "assetId": ModelTestIDs.skillAsset,
            "scope": "project",
            "projectId": ModelTestIDs.project,
            "targets": [["product": "claude", "surface": "project", "nativeEntry": "skill"]],
            "revisionSelector": ["kind": "followLatest", "revisionId": NSNull()],
            "enabled": true,
            "generation": generation,
            "requiredSemantics": NSNull(),
            "createdAt": ModelTestFixtures.timestamp,
            "updatedAt": ModelTestFixtures.timestamp,
        ])
    }

    private func subscription(generation: String, instances: [String]) throws -> DeviceSubscription {
        try modelDecode(DeviceSubscription.self, [
            "id": subscriptionID,
            "deviceId": ModelTestIDs.device,
            "bindingId": ModelTestIDs.binding,
            "localInstanceIds": instances,
            "enabled": true,
            "generation": generation,
            "tombstonedAt": NSNull(),
            "updatedAt": ModelTestFixtures.timestamp,
        ])
    }
}
