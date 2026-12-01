import AgentHubContract
import AgentHubCore
import Foundation

public typealias SessionAccountPreferences = AccountSelectionStore
public typealias CredentialPersistenceState = AgentHubCore.CredentialPersistenceState

@MainActor
public final class MemorySessionAccountPreferences: SessionAccountPreferences {
    private var selected: [String: String] = [:]
    private var disabled: Set<CredentialKey> = []
    public init() {}
    public func lastAccountID(service: String) -> String? { selected[service] }
    public func isAutomaticRestoreDisabled(_ key: CredentialKey) -> Bool { disabled.contains(key) }
    public func didSignIn(_ key: CredentialKey) { selected[key.service] = key.accountID; disabled.remove(key) }
    public func disableAutomaticRestore(_ key: CredentialKey) { selected[key.service] = nil; disabled.insert(key) }
}

@MainActor
public final class DefaultsSessionAccountPreferences: SessionAccountPreferences {
    private let defaults: UserDefaults
    private let storageKey: String
    public init(defaults: UserDefaults, namespace: String) {
        self.defaults = defaults
        storageKey = namespace + ".gui.session.accounts"
    }
    private var records: [String: [String: Any]] { defaults.dictionary(forKey: storageKey) as? [String: [String: Any]] ?? [:] }
    public func lastAccountID(service: String) -> String? { records[service]?["lastAccountID"] as? String }
    public func needsCredentialBackendLogin(service: String) -> Bool {
        lastAccountID(service: service) != nil && records[service]?["credentialBackendVersion"] as? String != "fileBased-v1"
    }
    public func isAutomaticRestoreDisabled(_ key: CredentialKey) -> Bool {
        (records[key.service]?["disabledAccountIDs"] as? [String] ?? []).contains(key.accountID)
    }
    public func didSignIn(_ key: CredentialKey) {
        var all = records
        var record = all[key.service] ?? [:]
        record["lastAccountID"] = key.accountID
        record["credentialBackendVersion"] = "fileBased-v1"
        record["disabledAccountIDs"] = (record["disabledAccountIDs"] as? [String] ?? []).filter { $0 != key.accountID }
        all[key.service] = record
        defaults.set(all, forKey: storageKey)
    }
    public func disableAutomaticRestore(_ key: CredentialKey) {
        var all = records
        var record = all[key.service] ?? [:]
        record.removeValue(forKey: "lastAccountID")
        var disabled = Set(record["disabledAccountIDs"] as? [String] ?? [])
        disabled.insert(key.accountID)
        record["disabledAccountIDs"] = disabled.sorted()
        all[key.service] = record
        // Persist the intent before any asynchronous Keychain cleanup.
        defaults.set(all, forKey: storageKey)
    }
}

@MainActor
public struct SessionCredentialConfiguration {
    public let service: String
    public let serviceURL: URL
    public let store: any CredentialStore
    public let preferences: any SessionAccountPreferences
    public init(serviceURL: URL, store: any CredentialStore, preferences: any SessionAccountPreferences) throws {
        service = try CredentialKey.normalizedService(serviceURL)
        self.serviceURL = serviceURL
        self.store = store
        self.preferences = preferences
    }
}

@MainActor
final class SessionAPIBridge {
    private let makeClient: @MainActor (String?) -> any HubAPI
    private(set) var latest: (any HubAPI)?

    init(_ makeClient: @escaping @MainActor (String?) -> any HubAPI) {
        self.makeClient = makeClient
    }

    func make(_ token: String?) -> any AuthenticationAPI {
        let api = makeClient(token)
        latest = api
        return HubAPIAuthenticationAdapter(api: api)
    }
}

@MainActor
final class HubAPIAuthenticationAdapter: AuthenticationAPI {
    private let api: any HubAPI

    init(api: any HubAPI) { self.api = api }

    func login(_ request: LoginRequest) async throws -> LoginResponse { try await api.login(request) }
    func register(_ request: LoginRequest) async throws -> LoginResponse { try await api.register(request) }
    func oidcStatus() async throws -> OidcStatus { try await api.oidcStatus() }
    func exchangeOidc(code: String) async throws -> LoginResponse { try await api.exchangeOidc(code: code) }
    func me() async throws -> Me { try await api.me() }
    func createDevice(_ request: CreateDeviceRequest, idempotencyKey: String) async throws -> Device {
        try await api.createDevice(request, idempotencyKey: idempotencyKey)
    }
    func issueAccessToken(_ request: IssueAccessTokenBody, idempotencyKey: String) async throws -> IssueAccessTokenResponse {
        try await api.issueAccessToken(request, idempotencyKey: idempotencyKey)
    }
    func revokeAccessToken(id: String) async throws -> RevokeAccessTokenResponse {
        try await api.revokeAccessToken(id: id)
    }
    func revokeDeviceCredential(deviceId: String) async throws -> RevokeAccessTokenResponse {
        try await api.revokeDeviceCredential(deviceId: deviceId)
    }
}
