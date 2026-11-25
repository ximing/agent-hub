import Foundation
import Security

public struct KeychainLookupItem: Sendable {
    public let data: Data?
    public let persistentReference: Data?
    public let service: String?
    public let account: String?
    public init(data: Data?, persistentReference: Data?, service: String?, account: String?) {
        self.data = data; self.persistentReference = persistentReference; self.service = service; self.account = account
    }
}

public protocol KeychainItemAPI: Sendable {
    func lookup(_ query: [String: Any]) -> (OSStatus, [KeychainLookupItem])
    func add(_ attributes: [String: Any]) -> OSStatus
    func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus
    func delete(_ query: [String: Any]) -> OSStatus
}

public struct SystemKeychainItemAPI: KeychainItemAPI {
    public init() {}
    public func lookup(_ query: [String: Any]) -> (OSStatus, [KeychainLookupItem]) {
        // The macOS file-based shim rejects match-all combined with return-data
        // (errSecParam). Enumerate identities first, then read one exact ref.
        var identityQuery = query
        identityQuery.removeValue(forKey: kSecReturnData as String)
        var result: CFTypeRef?
        let status = SecItemCopyMatching(identityQuery as CFDictionary, &result)
        guard status == errSecSuccess else { return (status, []) }
        let rows = (result as? [[String: Any]]) ?? (result as? [String: Any]).map { [$0] } ?? []
        // Preserve ambiguity without opening any secret value.
        guard rows.count == 1, let row = rows.first,
              let reference = row[kSecValuePersistentRef as String] as? Data else {
            return (status, rows.map { KeychainLookupItem(data: nil, persistentReference: nil,
                service: $0[kSecAttrService as String] as? String, account: $0[kSecAttrAccount as String] as? String) })
        }
        let valueQuery: [String: Any] = [kSecValuePersistentRef as String: reference,
            kSecUseDataProtectionKeychain as String: query[kSecUseDataProtectionKeychain as String] ?? false,
            kSecReturnData as String: true, kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne]
        var value: CFTypeRef?
        let valueStatus = SecItemCopyMatching(valueQuery as CFDictionary, &value)
        let valueRow = value as? [String: Any]
        return (valueStatus, [KeychainLookupItem(data: valueRow?[kSecValueData as String] as? Data, persistentReference: reference,
            service: valueRow?[kSecAttrService as String] as? String, account: valueRow?[kSecAttrAccount as String] as? String)])
    }
    public func add(_ attributes: [String: Any]) -> OSStatus { SecItemAdd(attributes as CFDictionary, nil) }
    public func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus {
        SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    }
    public func delete(_ query: [String: Any]) -> OSStatus { SecItemDelete(query as CFDictionary) }
}

/// Serial compare/mutate for this GUI process, not a cross-process CAS.
/// Desktop distribution deliberately uses the user's default file-based Keychain.
public final class KeychainCredentialStore: CredentialStore, @unchecked Sendable {
    private let namespace: String
    public let backend: KeychainBackend
    private let security: any KeychainItemAPI
    private let queue = DispatchQueue(label: "agenthub.gui.credentials", qos: .userInitiated)
    private var activeEpoch: UInt64 = 0

    public init(namespace: String, backend: KeychainBackend = .fileBased, security: any KeychainItemAPI = SystemKeychainItemAPI()) {
        precondition(!namespace.isEmpty)
        self.namespace = namespace; self.backend = backend; self.security = security
    }
    public func activateEpoch(_ epoch: UInt64) async {
        await withCheckedContinuation { continuation in
            queue.async { self.activeEpoch = max(self.activeEpoch, epoch); continuation.resume() }
        }
    }
    public func read(_ key: CredentialKey) async throws -> StoredCredential? {
        try await perform { try self.readItem(key)?.credential }
    }
    public func save(_ credential: StoredCredential, for key: CredentialKey, epoch: UInt64,
                     expectedVersion: ExpectedCredentialVersion) async throws -> CredentialMutationResult {
        try await perform {
            guard epoch == self.activeEpoch else { return .superseded }
            let existing = try self.readItem(key)
            guard expectedVersion.matches(existing?.credential) else { return .superseded }
            let data = try JSONEncoder().encode(credential)
            let status: OSStatus
            let operation: CredentialOperation
            if let existing {
                operation = .update
                status = self.security.update(self.referenceQuery(existing.reference), attributes: [kSecValueData as String: data])
            } else {
                operation = .add
                var attributes = self.query(key)
                attributes[kSecValueData as String] = data
                if self.backend == .dataProtection {
                    attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                }
                status = self.security.add(attributes)
            }
            if status == errSecDuplicateItem || status == errSecItemNotFound { return .superseded }
            try self.check(status, operation: operation)
            return .applied
        }
    }
    public func remove(_ key: CredentialKey, epoch: UInt64,
                       expectedVersion: ExpectedCredentialVersion) async throws -> CredentialMutationResult {
        try await perform {
            guard epoch == self.activeEpoch else { return .superseded }
            let existing = try self.readItem(key)
            guard expectedVersion.matches(existing?.credential) else { return .superseded }
            guard let existing else { return .applied }
            let status = self.security.delete(self.referenceQuery(existing.reference))
            if status == errSecItemNotFound { return .superseded }
            try self.check(status, operation: .delete)
            return .applied
        }
    }
    private func query(_ key: CredentialKey) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: namespace + ".gui.pat." + key.service,
            kSecAttrAccount as String: key.accountID,
            kSecUseDataProtectionKeychain as String: backend == .dataProtection]
        if backend == .dataProtection { query[kSecAttrSynchronizable as String] = false }
        return query
    }
    private func referenceQuery(_ reference: Data) -> [String: Any] {
        [kSecValuePersistentRef as String: reference, kSecUseDataProtectionKeychain as String: backend == .dataProtection]
    }
    private func readItem(_ key: CredentialKey) throws -> (credential: StoredCredential, reference: Data)? {
        var query = query(key)
        query[kSecReturnData as String] = true
        query[kSecReturnAttributes as String] = true
        query[kSecReturnPersistentRef as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        let (status, rows) = security.lookup(query)
        if status == errSecItemNotFound { return nil }
        try check(status, operation: .read)
        guard rows.count <= 1 else { throw failure(.ambiguousIdentity, operation: .read) }
        guard let row = rows.first,
              row.service == query[kSecAttrService as String] as? String,
              row.account == key.accountID,
              let reference = row.persistentReference, !reference.isEmpty,
              let data = row.data,
              let item = try? JSONDecoder().decode(StoredCredential.self, from: data), !item.token.isEmpty else {
            throw failure(.corruptItem, operation: .read)
        }
        return (item, reference)
    }
    private func failure(_ category: CredentialFailureCategory, operation: CredentialOperation, status: OSStatus? = nil) -> CredentialStoreError {
        .system(CredentialFailureDetail(backend: backend, operation: operation, category: category, osStatus: status))
    }
    private func check(_ status: OSStatus, operation: CredentialOperation) throws {
        let category: CredentialFailureCategory
        switch status {
        case errSecSuccess: return
        case errSecInteractionNotAllowed: category = .interactionNotAllowed
        case errSecNotAvailable: category = .notAvailable
        case errSecAuthFailed: category = .authenticationFailed
        case errSecUserCanceled: category = .userCanceled
        case errSecMissingEntitlement: category = .missingEntitlement
        default: category = .systemError
        }
        throw failure(category, operation: operation, status: status)
    }
    private func perform<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try operation() }) }
        }
    }
}
