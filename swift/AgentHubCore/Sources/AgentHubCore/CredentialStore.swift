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
    case system(CredentialFailureDetail)
}

public enum KeychainBackend: String, Sendable, Codable { case fileBased, dataProtection }
public enum CredentialOperation: String, Sendable, Codable { case read, add, update, delete }
public enum CredentialFailureCategory: String, Sendable, Codable {
    case interactionNotAllowed, notAvailable, authenticationFailed, userCanceled, missingEntitlement
    case ambiguousIdentity, corruptItem, systemError
}

/// Only these non-sensitive fields may be displayed or copied for diagnostics.
public struct CredentialFailureDetail: Error, Equatable, Sendable, Codable {
    public let backend: KeychainBackend
    public let operation: CredentialOperation
    public let category: CredentialFailureCategory
    public let osStatus: Int32?

    public init(backend: KeychainBackend, operation: CredentialOperation, category: CredentialFailureCategory, osStatus: Int32? = nil) {
        self.backend = backend; self.operation = operation; self.category = category; self.osStatus = osStatus
    }
    public var diagnosticText: String {
        "backend=\(backend.rawValue); operation=\(operation.rawValue); category=\(category.rawValue); OSStatus=\(osStatus.map(String.init) ?? "none")"
    }
    public var recoveryMessage: String {
        switch category {
        case .interactionNotAllowed: "钥匙串当前不允许交互。解锁登录钥匙串后，点击重试保存。"
        case .notAvailable: "系统钥匙串暂不可用。检查钥匙串状态后重试保存。"
        case .authenticationFailed: "钥匙串授权被拒绝。允许此应用访问后重试保存。"
        case .userCanceled: "已取消系统钥匙串授权。点击重试保存可再次授权。"
        case .missingEntitlement: "当前安装包与凭据存储权限不匹配。请安装修复版本，并保留系统错误码；反复登录无法修复此问题。"
        case .ambiguousIdentity: "发现多个同身份钥匙串项，已停止修改。请在钥匙串访问中核实重复项。"
        case .corruptItem: "已有凭据格式无法读取，已保留原项。请显式重新登录或在钥匙串访问中核实该项。"
        case .systemError: "钥匙串操作失败。请保留系统错误码并稍后重试。"
        }
    }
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
