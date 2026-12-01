import AgentHubContract
import Foundation
import XCTest
@testable import AgentHubCore

@MainActor
final class AuthenticationEngineTests: XCTestCase {
    private let service = URL(string: "https://hub.invalid/api")!
    private let account = "11111111-1111-4111-8111-111111111111"
    private let other = "22222222-2222-4222-8222-222222222222"
    private let device = "66666666-6666-4666-8666-666666666666"

    func testSignInIssuesOnePATAndRetryDoesNotIssueAgain() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FlakyCredentialStore()
        let preferences = MemoryAccountSelectionStore()
        let api = FakeAuthenticationAPI(account: account, device: device, token: "device-pat-value-1234")
        let engine = try makeEngine(store: store, preferences: preferences, directory: directory, api: api)
        await store.setFailSaves(true)
        await engine.signIn(displayName: "Ada", password: "test-password")
        XCTAssertEqual(engine.phase, .ready)
        XCTAssertEqual(engine.persistence, .notPersisted)
        XCTAssertEqual(engine.failure?.code, "CREDENTIAL_NOT_SAVED")
        XCTAssertTrue(engine.canRetryCredentialSave)
        let issued = await api.issueCount
        XCTAssertEqual(issued, 1)
        let created = await api.deviceCount
        XCTAssertEqual(created, 1)
        await store.setFailSaves(false)
        await engine.retryCredentialSave()
        XCTAssertEqual(engine.persistence, .persisted)
        XCTAssertNil(engine.failure)
        XCTAssertFalse(engine.canRetryCredentialSave)
        let issuedAgain = await api.issueCount
        XCTAssertEqual(issuedAgain, 1)
        let createdAgain = await api.deviceCount
        XCTAssertEqual(createdAgain, 1)
        let saved = try await store.read(try CredentialKey(serviceURL: service, accountID: account))
        XCTAssertEqual(saved?.token, "device-pat-value-1234")

        let restartedAPI = FakeAuthenticationAPI(account: account, device: device, token: "should-not-issue")
        let restarted = try makeEngine(store: store, preferences: preferences, directory: directory, api: restartedAPI)
        await restarted.restore()
        XCTAssertTrue(restarted.authenticated)
        XCTAssertEqual(restarted.persistence, .persisted)
        let restartIssues = await restartedAPI.issueCount
        XCTAssertEqual(restartIssues, 0)
        let restartDevices = await restartedAPI.deviceCount
        XCTAssertEqual(restartDevices, 0)
        let labels = await api.labels
        XCTAssertEqual(labels, [AuthenticationTokenLabel.app])
    }

    func testFailedSaveRevokesIssuedTokenWhileAnotherLoginReplacesTheDevice() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FlakyCredentialStore()
        let preferences = MemoryAccountSelectionStore()
        let api = FakeAuthenticationAPI(account: account, device: device, token: "device-pat-value-1234")
        let replacement = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
        api.replacementCredentialID = replacement
        let engine = try makeEngine(store: store, preferences: preferences, directory: directory, api: api)
        await store.setFailSaves(true)
        await engine.signIn(displayName: "Ada", password: "test-password")
        XCTAssertEqual(engine.persistence, .notPersisted)
        let failure = await engine.revokeUnsavedIssuedCredential()
        XCTAssertNil(failure)
        XCTAssertEqual(api.revokedAccessTokenIDs, ["12121212-1212-4121-8121-121212121212"])
        XCTAssertEqual(api.deviceCredentialID, replacement)
        XCTAssertNotEqual(api.revokedAccessTokenIDs, [replacement])
        XCTAssertTrue(api.revokedDeviceIDs.isEmpty)
        let second = await engine.revokeUnsavedIssuedCredential()
        XCTAssertNil(second)
        XCTAssertEqual(api.revokedAccessTokenIDs.count, 1)
        XCTAssertTrue(api.revokedDeviceIDs.isEmpty)
    }

    func testDeviceIdentityIsTheLedgerIDNotTheName() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = LocalInstallationRepository(store: LocalInstallationStore(directory: directory))
        let access = LocalInstallationAccess()
        try await repository.record(serviceURL: service.absoluteString, accountID: account, deviceID: device, access: access)
        var created = 0
        let reused = try await DeviceRegistration.resolvedID(
            serviceURL: service, accountID: account,
            devices: [try deviceJSON(id: device, name: "other-mac")],
            name: "this-mac", repository: repository, access: access, idempotencyKey: "once"
        ) { _, _ in
            created += 1
            return try self.deviceJSON(id: "77777777-7777-4777-8777-777777777777", name: "this-mac")
        }
        XCTAssertEqual(reused.id, device)
        XCTAssertFalse(reused.created)
        XCTAssertEqual(created, 0)

        let createdID = try await DeviceRegistration.resolvedID(
            serviceURL: service, accountID: other,
            devices: [try deviceJSON(id: "77777777-7777-4777-8777-777777777777", name: "this-mac")],
            name: "this-mac", repository: repository, access: access, idempotencyKey: "twice"
        ) { request, _ in
            XCTAssertEqual(request.name, "this-mac")
            return try self.deviceJSON(id: "88888888-8888-4888-8888-888888888888", name: request.name)
        }
        XCTAssertEqual(createdID.id, "88888888-8888-4888-8888-888888888888")
        XCTAssertTrue(createdID.created)
        let sameName = try await DeviceRegistration.resolvedID(
            serviceURL: service, accountID: account,
            devices: [try deviceJSON(id: "99999999-9999-4999-8999-999999999999", name: "this-mac")],
            name: "this-mac", repository: repository, access: access, idempotencyKey: "third"
        ) { _, _ in
            try self.deviceJSON(id: "99999999-9999-4999-8999-999999999999", name: "created")
        }
        XCTAssertEqual(sameName.id, "99999999-9999-4999-8999-999999999999")
        XCTAssertTrue(sameName.created)
    }

    func testAccountFileIsolatesServiceAndRejectsSecrets() async throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("accounts.json")
        let store = FileAccountSelectionStore(file: file)
        let first = try CredentialKey(serviceURL: service, accountID: account)
        let second = try CredentialKey(serviceURL: URL(string: "https://other.invalid/api")!, accountID: account)
        try store.didSignIn(first)
        XCTAssertEqual(try store.lastAccountID(service: first.service), account)
        XCTAssertNil(try store.lastAccountID(service: second.service))
        try store.disableAutomaticRestore(first)
        XCTAssertTrue(try store.isAutomaticRestoreDisabled(first))
        XCTAssertNil(try store.lastAccountID(service: first.service))
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
        let secret = "super-secret-token"
        try Data(#"{"schemaVersion":1,"services":{},"token":"\#(secret)"}"#.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: file.path)
        XCTAssertThrowsError(try store.lastAccountID(service: first.service)) { error in
            XCTAssertEqual(error as? CLIConfigurationError, .secretField)
            XCTAssertFalse(String(describing: error).contains(secret))
        }
    }

    func testOidcFlowDoesNotExchangeUntilTheCallbackIsFresh() async throws {
        let api = FakeAuthenticationAPI(account: account, device: device, token: "device-pat-value-1234")
        await api.setOidcEnabled(false)
        let browser = ScriptedOidcBrowser { _ in URL(string: "agenthub://oidc/callback?code=once")! }
        let flow = OidcLoginFlow(browser: browser, baseURL: service, deadline: Date().addingTimeInterval(60))
        var completions = 0
        let disabled = await flow.start(api: api) { _ in completions += 1; return .completed }
        if case .disabled = disabled {} else { XCTFail("expected disabled") }
        XCTAssertTrue(browser.started.isEmpty)
        XCTAssertEqual(completions, 0)

        await api.setOidcEnabled(true)
        let cancelled = ScriptedOidcBrowser { _ in throw OidcBrowserError.cancelled }
        let cancelFlow = OidcLoginFlow(browser: cancelled, baseURL: service, deadline: Date().addingTimeInterval(60))
        let cancelResult = await cancelFlow.start(api: api) { _ in completions += 1; return .completed }
        if case .cancelled = cancelResult {} else { XCTFail("expected cancel") }
        XCTAssertEqual(completions, 0)

        let denied = ScriptedOidcBrowser { _ in URL(string: "agenthub://oidc/callback?error=OIDC_DENIED&code=hidden")! }
        let deniedFlow = OidcLoginFlow(browser: denied, baseURL: service, deadline: Date().addingTimeInterval(60))
        let deniedResult = await deniedFlow.start(api: api) { _ in completions += 1; return .completed }
        if case let .failed(failure) = deniedResult {
            XCTAssertEqual(failure.code, "OIDC_DENIED")
            XCTAssertFalse(failure.message.contains("hidden"))
        } else { XCTFail("expected denial") }
        XCTAssertEqual(completions, 0)

        let clock = MutableDate(Date(timeIntervalSince1970: 0))
        let expiring = ScriptedOidcBrowser { _ in
            clock.value = Date(timeIntervalSince1970: 30)
            return URL(string: "agenthub://oidc/callback?code=late")!
        }
        let expireFlow = OidcLoginFlow(browser: expiring, baseURL: service, now: { clock.value }, deadline: Date(timeIntervalSince1970: 10))
        let expired = await expireFlow.start(api: api) { _ in completions += 1; return .completed }
        if case let .failed(failure) = expired { XCTAssertEqual(failure.code, "OIDC_STATE") } else { XCTFail("expected expiry") }
        XCTAssertEqual(completions, 0)

        let successBrowser = ScriptedOidcBrowser { _ in URL(string: "agenthub://oidc/callback?code=once")! }
        let success = OidcLoginFlow(browser: successBrowser, baseURL: service, deadline: Date().addingTimeInterval(60))
        let first = await success.start(api: api) { code in
            XCTAssertEqual(code, "once")
            completions += 1
            return .completed
        }
        if case .completed = first {} else { XCTFail("expected completion") }
        let second = await success.start(api: api) { _ in completions += 1; return .completed }
        if case let .failed(failure) = second { XCTAssertEqual(failure.code, "OIDC_STATE") } else { XCTFail("expected reused code to fail") }
        XCTAssertEqual(completions, 1)
        XCTAssertEqual(successBrowser.started.count, 2)
        XCTAssertTrue(successBrowser.started.allSatisfy { $0.path.hasSuffix("/api/v1/auth/oidc/start") })
    }

    func testConfigurationSaveRefusesLoosePermissions() throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("config.json")
        try CLIConfigurationStore.save(CLIConfiguration(serviceURL: "HTTP://Example.com/path/"), to: file)
        let loaded = try CLIConfigurationStore.load(from: file)
        XCTAssertEqual(loaded?.serviceURL, "http://example.com/path")
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
        try CLIConfigurationStore.reset(file: file)
        XCTAssertNil(try CLIConfigurationStore.load(from: file))
    }

    private func makeEngine(
        store: any CredentialStore,
        preferences: MemoryAccountSelectionStore,
        directory: URL,
        api: FakeAuthenticationAPI
    ) throws -> AuthenticationEngine {
        try AuthenticationEngine(
            context: AuthenticationCredentialContext(serviceURL: service, store: store, preferences: preferences),
            installationStore: LocalInstallationStore(directory: directory),
            accessTokenLabel: AuthenticationTokenLabel.app,
            idempotencyKey: { UUID().uuidString },
            deviceName: { "test-mac" },
            makeAPI: { _ in api }
        )
    }

    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("agent-hub-auth-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: NSNumber(value: 0o700)])
        return url
    }

    private func deviceJSON(id: String, name: String) throws -> Device {
        try JSONDecoder().decode(Device.self, from: Data("""
        {"id":"\(id)","userId":"\(account)","name":"\(name)","credentialId":null,"lastSeenAt":null,"createdAt":"2026-11-22T12:00:00.000Z"}
        """.utf8))
    }
}

private final class MutableDate: @unchecked Sendable {
    var value: Date
    init(_ value: Date) { self.value = value }
}

private final class ScriptedOidcBrowser: OidcBrowserLaunching, @unchecked Sendable {
    private nonisolated(unsafe) var urls: [URL] = []
    private let behavior: @Sendable (URL) throws -> URL
    init(_ behavior: @escaping @Sendable (URL) throws -> URL) { self.behavior = behavior }
    var started: [URL] { urls }
    func start(url: URL) async throws -> URL {
        urls.append(url)
        return try behavior(url)
    }
}

@MainActor
private final class FakeAuthenticationAPI: AuthenticationAPI {
    private let account: String
    private let device: String
    private let token: String
    private(set) var issueCount = 0
    private(set) var deviceCount = 0
    private(set) var labels: [String] = []
    private(set) var revokedAccessTokenIDs: [String] = []
    private(set) var revokedDeviceIDs: [String] = []
    var deviceCredentialID: String?
    /// Set before compensation. The revoke call adopts this as the device's current PAT before deleting the requested id.
    var replacementCredentialID: String?
    private var oidcEnabled = true

    init(account: String, device: String, token: String) {
        self.account = account
        self.device = device
        self.token = token
    }

    func setOidcEnabled(_ enabled: Bool) { oidcEnabled = enabled }

    func login(_ request: LoginRequest) async throws -> LoginResponse { LoginResponse(token: "session-token-value") }
    func register(_ request: LoginRequest) async throws -> LoginResponse { LoginResponse(token: "session-token-value") }
    func oidcStatus() async throws -> OidcStatus { OidcStatus(enabled: oidcEnabled) }
    func exchangeOidc(code: String) async throws -> LoginResponse { LoginResponse(token: "session-token-value") }
    func me() async throws -> Me {
        try JSONDecoder().decode(Me.self, from: Data("""
        {"account":{"id":"\(account)","displayName":"Ada","createdAt":"2026-11-22T12:00:00.000Z"},"devices":[{"id":"\(device)","userId":"\(account)","name":"test-mac","credentialId":null,"lastSeenAt":null,"createdAt":"2026-11-22T12:00:00.000Z"}]}
        """.utf8))
    }
    func createDevice(_ request: CreateDeviceRequest, idempotencyKey: String) async throws -> Device {
        deviceCount += 1
        return try JSONDecoder().decode(Device.self, from: Data("""
        {"id":"\(device)","userId":"\(account)","name":"\(request.name)","credentialId":null,"lastSeenAt":null,"createdAt":"2026-11-22T12:00:00.000Z"}
        """.utf8))
    }
    func issueAccessToken(_ request: IssueAccessTokenBody, idempotencyKey: String) async throws -> IssueAccessTokenResponse {
        issueCount += 1
        labels.append(request.label)
        return try JSONDecoder().decode(IssueAccessTokenResponse.self, from: Data("""
        {"accessToken":{"id":"12121212-1212-4121-8121-121212121212","userId":"\(account)","deviceId":"\(device)","preview":"device-pat","createdAt":"2026-11-22T12:00:00.000Z","revokedAt":null},"token":"\(token)"}
        """.utf8))
    }
    func revokeAccessToken(id: String) async throws -> RevokeAccessTokenResponse {
        if let replacementCredentialID {
            deviceCredentialID = replacementCredentialID
        }
        revokedAccessTokenIDs.append(id)
        return try JSONDecoder().decode(RevokeAccessTokenResponse.self, from: Data("""
        {"id":"\(id)","revokedAt":"2026-11-22T12:00:00.000Z"}
        """.utf8))
    }

    func revokeDeviceCredential(deviceId: String) async throws -> RevokeAccessTokenResponse {
        revokedDeviceIDs.append(deviceId)
        let id = deviceCredentialID ?? "12121212-1212-4121-8121-121212121212"
        return try JSONDecoder().decode(RevokeAccessTokenResponse.self, from: Data("""
        {"id":"\(id)","revokedAt":"2026-11-22T12:00:00.000Z"}
        """.utf8))
    }
}

private actor FlakyCredentialStore: CredentialStore {
    private let backing = InMemoryCredentialStore()
    private var failSaves = false
    func setFailSaves(_ value: Bool) { failSaves = value }
    func read(_ key: CredentialKey) async throws -> StoredCredential? { await backing.read(key) }
    func activateEpoch(_ epoch: UInt64) async { await backing.activateEpoch(epoch) }
    func save(_ credential: StoredCredential, for key: CredentialKey, epoch: UInt64, expectedVersion: ExpectedCredentialVersion) async throws -> CredentialMutationResult {
        if failSaves { throw CredentialStoreError.denied }
        return await backing.save(credential, for: key, epoch: epoch, expectedVersion: expectedVersion)
    }
    func remove(_ key: CredentialKey, epoch: UInt64, expectedVersion: ExpectedCredentialVersion) async throws -> CredentialMutationResult {
        await backing.remove(key, epoch: epoch, expectedVersion: expectedVersion)
    }
}
