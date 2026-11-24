import Foundation

/// GUI identity: HTTP(S) scheme/host are lowercase; default ports and trailing
/// slashes are removed. Encoded base path, interior slashes and path case remain
/// significant. Credentials, query and fragment are never accepted.
public struct CredentialKey: Hashable, Sendable {
    public let service: String
    public let accountID: String

    public init(serviceURL: URL, accountID: String) throws {
        self.service = try Self.normalizedService(serviceURL)
        guard !accountID.isEmpty else { throw CredentialStoreError.invalidIdentity }
        self.accountID = accountID
    }

    public static func normalizedService(_ url: URL) throws -> String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              parts.port.map({ (1...65535).contains($0) }) ?? true else {
            throw CredentialStoreError.invalidIdentity
        }
        parts.scheme = scheme
        parts.host = host.lowercased()
        if (scheme == "https" && parts.port == 443) || (scheme == "http" && parts.port == 80) { parts.port = nil }
        while parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath.removeLast() }
        guard let result = parts.string else { throw CredentialStoreError.invalidIdentity }
        return result
    }
}

public struct StoredCredential: Codable, Equatable, Sendable {
    public let token: String
    public let credentialVersion: UUID

    public init(token: String, credentialVersion: UUID = UUID()) {
        self.token = token
        self.credentialVersion = credentialVersion
    }
}

public enum ExpectedCredentialVersion: Equatable, Sendable {
    case absent
    case equals(UUID)

    func matches(_ credential: StoredCredential?) -> Bool {
        switch self {
        case .absent: credential == nil
        case let .equals(version): credential?.credentialVersion == version
        }
    }
}

public enum CredentialMutationResult: Equatable, Sendable { case applied, superseded }

public enum CredentialStoreError: Error, Equatable, Sendable {
    case invalidIdentity, locked, denied, corruptItem, unavailable(Int32)
}

/// Single GUI writer contract. Implementations must check epoch AND version in
/// the same non-suspending serial operation as the mutation. No cross-process CAS.
public protocol CredentialStore: Sendable {
    func read(_ key: CredentialKey) async throws -> StoredCredential?
    func activateEpoch(_ epoch: UInt64) async
    func save(_ credential: StoredCredential, for key: CredentialKey, epoch: UInt64,
              expectedVersion: ExpectedCredentialVersion) async throws -> CredentialMutationResult
    func remove(_ key: CredentialKey, epoch: UInt64,
                expectedVersion: ExpectedCredentialVersion) async throws -> CredentialMutationResult
}

public actor InMemoryCredentialStore: CredentialStore {
    private var items: [CredentialKey: StoredCredential]
    private var activeEpoch: UInt64 = 0

    public init(items: [CredentialKey: StoredCredential] = [:]) { self.items = items }
    public func read(_ key: CredentialKey) -> StoredCredential? { items[key] }
    public func activateEpoch(_ epoch: UInt64) { activeEpoch = max(activeEpoch, epoch) }
    public func save(_ credential: StoredCredential, for key: CredentialKey, epoch: UInt64,
                     expectedVersion: ExpectedCredentialVersion) -> CredentialMutationResult {
        guard epoch == activeEpoch, expectedVersion.matches(items[key]) else { return .superseded }
        items[key] = credential
        return .applied
    }
    public func remove(_ key: CredentialKey, epoch: UInt64,
                       expectedVersion: ExpectedCredentialVersion) -> CredentialMutationResult {
        guard epoch == activeEpoch, expectedVersion.matches(items[key]) else { return .superseded }
        items[key] = nil
        return .applied
    }
}
