import Foundation
import Security

/// Injectable Security boundary. Production calls this only on the store's queue.
public protocol KeychainItemAPI: Sendable {
    func copyMatching(_ query: [String: Any]) -> (OSStatus, Data?)
    func add(_ attributes: [String: Any]) -> OSStatus
    func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus
    func delete(_ query: [String: Any]) -> OSStatus
}

public struct SystemKeychainItemAPI: KeychainItemAPI {
    public init() {}
    public func copyMatching(_ query: [String: Any]) -> (OSStatus, Data?) {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result as? Data)
    }
    public func add(_ attributes: [String: Any]) -> OSStatus { SecItemAdd(attributes as CFDictionary, nil) }
    public func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus {
        SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    }
    public func delete(_ query: [String: Any]) -> OSStatus { SecItemDelete(query as CFDictionary) }
}

/// The queue owns epoch and all Security I/O, including compare + mutate.
/// This is a single-GUI-writer guarantee, not a Keychain cross-process CAS.
public final class KeychainCredentialStore: CredentialStore, @unchecked Sendable {
    private let namespace: String
    private let security: any KeychainItemAPI
    private let queue = DispatchQueue(label: "agenthub.gui.credentials", qos: .userInitiated)
    private var activeEpoch: UInt64 = 0

    public init(namespace: String, security: any KeychainItemAPI = SystemKeychainItemAPI()) {
        precondition(!namespace.isEmpty)
        self.namespace = namespace
        self.security = security
    }

    public func activateEpoch(_ epoch: UInt64) async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.activeEpoch = max(self.activeEpoch, epoch)
                continuation.resume()
            }
        }
    }

    public func read(_ key: CredentialKey) async throws -> StoredCredential? {
        try await perform { try self.readItem(key) }
    }

    public func save(_ credential: StoredCredential, for key: CredentialKey, epoch: UInt64,
                     expectedVersion: ExpectedCredentialVersion) async throws -> CredentialMutationResult {
        try await perform {
            guard epoch == self.activeEpoch else { return .superseded }
            let existing = try self.readItem(key)
            guard expectedVersion.matches(existing) else { return .superseded }
            let data = try JSONEncoder().encode(credential)
            let status: OSStatus
            if existing != nil {
                status = self.security.update(self.query(key), attributes: [kSecValueData as String: data])
            } else {
                var attributes = self.query(key)
                attributes[kSecValueData as String] = data
                attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                status = self.security.add(attributes)
            }
            // An external writer is unsupported, but must never trigger a blind overwrite.
            if status == errSecDuplicateItem || status == errSecItemNotFound { return .superseded }
            try Self.check(status)
            return .applied
        }
    }

    public func remove(_ key: CredentialKey, epoch: UInt64,
                       expectedVersion: ExpectedCredentialVersion) async throws -> CredentialMutationResult {
        try await perform {
            guard epoch == self.activeEpoch else { return .superseded }
            let existing = try self.readItem(key)
            guard expectedVersion.matches(existing) else { return .superseded }
            guard existing != nil else { return .applied }
            let status = self.security.delete(self.query(key))
            if status == errSecItemNotFound { return .superseded }
            try Self.check(status)
            return .applied
        }
    }

    private func query(_ key: CredentialKey) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: namespace + ".gui.pat." + key.service,
         kSecAttrAccount as String: key.accountID,
         kSecAttrSynchronizable as String: false,
         kSecUseDataProtectionKeychain as String: true]
    }

    private func readItem(_ key: CredentialKey) throws -> StoredCredential? {
        var query = query(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let (status, data) = security.copyMatching(query)
        if status == errSecItemNotFound { return nil }
        try Self.check(status)
        guard let data, let item = try? JSONDecoder().decode(StoredCredential.self, from: data), !item.token.isEmpty else {
            throw CredentialStoreError.corruptItem
        }
        return item
    }

    private static func check(_ status: OSStatus) throws {
        switch status {
        case errSecSuccess: return
        case errSecInteractionNotAllowed, errSecNotAvailable: throw CredentialStoreError.locked
        case errSecAuthFailed, errSecUserCanceled, errSecMissingEntitlement: throw CredentialStoreError.denied
        default: throw CredentialStoreError.unavailable(status)
        }
    }

    private func perform<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try operation() }) }
        }
    }
}
