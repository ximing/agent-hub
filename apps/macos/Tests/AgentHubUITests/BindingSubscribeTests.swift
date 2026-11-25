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
        harness.fake.bindingResult = .success(try userSkillBinding())
        harness.fake.subscriptionHandler = { request in
            try self.subscription(generation: "1", instances: request.localInstanceIds)
        }
        let asset = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill")
        await binding.submitAndSubscribe(asset: asset)
        XCTAssertEqual(harness.fake.subscriptionRequests.map(\.baseGeneration), ["0"])
        XCTAssertEqual(harness.fake.subscriptionRequests.first?.localInstanceIds, [ModelTestIDs.device])
        XCTAssertFalse(binding.installed)
    }

    func testCreateSuccessSubscriptionFailureRetriesOnlySubscription() async throws {
        let harness = try await signedIn()
        let binding = BindingModel(session: harness.session)
        binding.scope = "user"; binding.product = "claude"; binding.revisionMode = .followLatest
        harness.fake.bindingResult = .success(try userSkillBinding())
        harness.fake.subscriptionResult = .failure(HubClientError.http(HubServerError(status: 503, code: "UNAVAILABLE", message: "retry later", details: nil)))
        let asset = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill")
        await binding.submitAndSubscribe(asset: asset)
        XCTAssertTrue(binding.accepted)
        XCTAssertEqual(harness.fake.bindingRequests.count, 1)
        harness.fake.subscriptionHandler = { request in try self.subscription(generation: "1", instances: request.localInstanceIds) }
        await binding.submitAndSubscribe(asset: asset)
        XCTAssertEqual(harness.fake.bindingRequests.count, 1)
        XCTAssertEqual(harness.fake.subscriptionRequests.count, 2)
        XCTAssertNotNil(binding.subscriptionID)
    }

    func testSubscriptionTimeoutReadsConfirmedResultWithoutAnotherPutOrCreate() async throws {
        let harness = try await signedIn()
        let binding = BindingModel(session: harness.session)
        binding.scope = "user"; binding.product = "claude"; binding.revisionMode = .followLatest
        let confirmed = try userSkillBinding()
        harness.fake.bindingResult = .success(confirmed)
        harness.fake.subscriptionResult = .failure(URLError(.timedOut))
        let asset = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill")
        await binding.submitAndSubscribe(asset: asset)
        let subscription = try self.subscription(generation: "1", instances: [ModelTestIDs.device])
        let bindingJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(confirmed))
        let subscriptionJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(subscription))
        let page = try modelDecode(BindingManagementPage.self, [
            "items":[["binding":bindingJSON,"subscription":subscriptionJSON,"asset":NSNull(),
                      "tombstonedAt":NSNull(),"resolvedRevisionId":NSNull()]],
            "nextCursor":NSNull(),"total":1,"deviceId":ModelTestIDs.device,"snapshotCursor":"1",
        ])
        harness.fake.bindingListHandler = { _ in page }
        await binding.submitAndSubscribe(asset: asset)
        XCTAssertEqual(harness.fake.bindingRequests.count, 1)
        XCTAssertEqual(harness.fake.subscriptionRequests.count, 1)
        XCTAssertEqual(harness.fake.bindingListQueries.count, 1)
        XCTAssertNotNil(binding.subscriptionID)
        XCTAssertNil(binding.failure)
    }

    func testUncertainCreateRetryPreservesBodyAndKey() async throws {
        let harness = try await signedIn()
        let binding = BindingModel(session: harness.session)
        binding.scope = "user"; binding.revisionMode = .followLatest
        harness.fake.bindingResult = .failure(URLError(.timedOut))
        await binding.submit(assetID: ModelTestIDs.skillAsset)
        harness.fake.bindingResult = .success(try userSkillBinding())
        await binding.submit(assetID: ModelTestIDs.skillAsset)
        XCTAssertEqual(harness.fake.bindingRequests.count, 2)
        XCTAssertEqual(harness.fake.bindingRequests.first, harness.fake.bindingRequests.last)
        XCTAssertEqual(harness.fake.bindingCreateKeys.first!, harness.fake.bindingCreateKeys.last!)
        XCTAssertNotNil(harness.fake.bindingCreateKeys.first!)
    }

    func testHeadRefreshAfterCreateSuccessRetriesOnlyTheExistingSubscription() async throws {
        let harness = try await signedIn()
        let binding = BindingModel(session: harness.session)
        binding.scope = "user"; binding.product = "claude"; binding.revisionMode = .pinned
        harness.fake.bindingResult = .success(try userSkillBinding(pinnedRevisionID: ModelTestIDs.revision1))
        harness.fake.subscriptionResult = .failure(HubClientError.http(HubServerError(
            status: 503, code: "UNAVAILABLE", message: "retry later", details: nil)))
        let initial = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill", head: ModelTestIDs.revision1)
        await binding.submitAndSubscribe(asset: initial)
        let refreshed = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill", head: ModelTestIDs.revision2)
        XCTAssertTrue(binding.canRetrySubscription(for: refreshed))
        harness.fake.subscriptionHandler = { request in try self.subscription(generation: "1", instances: request.localInstanceIds) }
        await binding.submitAndSubscribe(asset: refreshed)
        XCTAssertEqual(harness.fake.bindingRequests.count, 1)
        XCTAssertEqual(harness.fake.bindingRequests.first?.revisionSelector.revisionId, ModelTestIDs.revision1)
        XCTAssertEqual(harness.fake.subscriptionRequests.count, 2)
        XCTAssertNotNil(binding.subscriptionID)
    }

    func testHeadRefreshAfterUncertainCreateKeepsFrozenBodyAndKey() async throws {
        let harness = try await signedIn()
        let binding = BindingModel(session: harness.session)
        binding.scope = "user"; binding.product = "claude"; binding.revisionMode = .pinned
        harness.fake.bindingResult = .failure(URLError(.timedOut))
        let initial = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill", head: ModelTestIDs.revision1)
        await binding.submitAndSubscribe(asset: initial)
        harness.fake.bindingResult = .success(try userSkillBinding(pinnedRevisionID: ModelTestIDs.revision1))
        harness.fake.subscriptionHandler = { request in try self.subscription(generation: "1", instances: request.localInstanceIds) }
        let refreshed = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill", head: ModelTestIDs.revision2)
        await binding.submitAndSubscribe(asset: refreshed)
        XCTAssertEqual(harness.fake.bindingRequests.count, 2)
        XCTAssertEqual(harness.fake.bindingRequests.first, harness.fake.bindingRequests.last)
        XCTAssertEqual(harness.fake.bindingRequests.last?.revisionSelector.revisionId, ModelTestIDs.revision1)
        XCTAssertEqual(harness.fake.bindingCreateKeys.first!, harness.fake.bindingCreateKeys.last!)
        XCTAssertNotNil(harness.fake.bindingCreateKeys.first!)
        XCTAssertEqual(harness.fake.subscriptionRequests.count, 1)
    }

    func testExplicitPinnedChoiceStartsNewIntentAfterUncertainCreate() async throws {
        let harness = try await signedIn()
        let binding = BindingModel(session: harness.session)
        binding.scope = "user"; binding.product = "claude"; binding.revisionMode = .pinned
        binding.pinnedRevisionID = ModelTestIDs.revision1
        harness.fake.bindingResult = .failure(URLError(.timedOut))
        await binding.submit(assetID: ModelTestIDs.skillAsset, headRevisionID: ModelTestIDs.revision3)
        binding.pinnedRevisionID = ModelTestIDs.revision2
        await binding.submit(assetID: ModelTestIDs.skillAsset, headRevisionID: ModelTestIDs.revision3)
        XCTAssertEqual(harness.fake.bindingRequests.map(\.revisionSelector.revisionId), [ModelTestIDs.revision1, ModelTestIDs.revision2])
        XCTAssertNotEqual(harness.fake.bindingCreateKeys.first!, harness.fake.bindingCreateKeys.last!)
    }

    private func userSkillBinding(pinnedRevisionID: String? = nil) throws -> Binding {
        let original = try ModelTestFixtures.binding(generation: "1")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        object["assetId"] = ModelTestIDs.skillAsset
        object["targets"] = [["product":"claude","surface":"user","nativeEntry":"skill"]]
        let selector: [String: Any] = ["kind": pinnedRevisionID == nil ? "followLatest" : "pinned", "revisionId":pinnedRevisionID ?? NSNull()]
        object["revisionSelector"] = selector
        return try modelDecode(Binding.self, object)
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
