import Foundation

/// Keychain service names. The CLI does not read or write the app's Hub or GitHub items.
public enum CLIKeychainNamespace {
    public static let hub = "com.ximing.agenthub.cli"
    public static let github = "com.ximing.agenthub.cli.github"
    /// Plugin secrets already use this service from `PluginRegistryStore`. It is not the Hub login namespace.
    public static let plugins = "com.agenthub.plugins"
    public static let appRelease = "com.ximing.agenthub"
    public static let appDebug = "com.ximing.agenthub.dev"
    public static let sharesHubLoginWithApp = false

    public static func appGitHubService(bundleIdentifier: String) -> String {
        "\(bundleIdentifier).github-token"
    }
}

public enum HubCredentialOrigin: String, Sendable, Equatable {
    /// `--token` or `AGENT_HUB_TOKEN`. This wins over the credential store.
    case explicit
    /// CLI Keychain namespace only. Reading this does not open the app namespace.
    case persisted
    case absent
}

public struct HubSessionIdentity: Sendable, Equatable {
    public var serviceURL: URL
    public var accountID: String?
    public var deviceID: String?
    public var origin: HubCredentialOrigin
    /// Passed only into `HubAPIClient`. Do not print, encode, or put this in progress text.
    public var bearerToken: String?

    public init(serviceURL: URL, accountID: String?, deviceID: String?, origin: HubCredentialOrigin, bearerToken: String?) {
        self.serviceURL = serviceURL
        self.accountID = accountID
        self.deviceID = deviceID
        self.origin = origin
        self.bearerToken = bearerToken
    }
}

public protocol HubSessionIdentityProviding: Sendable {
    func resolve(serviceURL: URL, explicitToken: String?, accountID: String?, deviceID: String?) async throws -> HubSessionIdentity
}

/// Flag and environment tokens win. Otherwise the injected store is read for this service and account.
/// The store's Keychain namespace is chosen by the caller; this type never selects the app namespace.
public struct StoreBackedIdentity: HubSessionIdentityProviding {
    public var credentials: any CredentialStore

    public init(credentials: any CredentialStore) {
        self.credentials = credentials
    }

    public func resolve(serviceURL: URL, explicitToken: String?, accountID: String?, deviceID: String?) async throws -> HubSessionIdentity {
        if let explicitToken, !explicitToken.isEmpty {
            return HubSessionIdentity(serviceURL: serviceURL, accountID: accountID, deviceID: deviceID, origin: .explicit, bearerToken: explicitToken)
        }
        guard let accountID, !accountID.isEmpty else {
            return HubSessionIdentity(serviceURL: serviceURL, accountID: accountID, deviceID: deviceID, origin: .absent, bearerToken: nil)
        }
        let key = try CredentialKey(serviceURL: serviceURL, accountID: accountID)
        if let stored = try await credentials.read(key) {
            return HubSessionIdentity(serviceURL: serviceURL, accountID: accountID, deviceID: deviceID, origin: .persisted, bearerToken: stored.token)
        }
        return HubSessionIdentity(serviceURL: serviceURL, accountID: accountID, deviceID: deviceID, origin: .absent, bearerToken: nil)
    }
}

/// Reads are absent. Saves fail instead of reporting success. Live CLI login uses `KeychainCredentialStore` instead.
public struct UnconfiguredCredentialStore: CredentialStore {
    public init() {}

    public func read(_ key: CredentialKey) async throws -> StoredCredential? { nil }

    public func activateEpoch(_ epoch: UInt64) async {}

    public func save(_ credential: StoredCredential, for key: CredentialKey, epoch: UInt64, expectedVersion: ExpectedCredentialVersion) async throws -> CredentialMutationResult {
        throw CredentialStoreError.unavailable(0)
    }

    public func remove(_ key: CredentialKey, epoch: UInt64, expectedVersion: ExpectedCredentialVersion) async throws -> CredentialMutationResult {
        throw CredentialStoreError.unavailable(0)
    }
}
