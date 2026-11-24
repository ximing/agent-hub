import AgentHubCore
import Foundation

/// Non-sensitive, service-scoped choices only. Implementations never receive PATs or passwords.
@MainActor
public protocol SessionAccountPreferences: AnyObject {
    func lastAccountID(service: String) -> String?
    func isAutomaticRestoreDisabled(_ key: CredentialKey) -> Bool
    func didSignIn(_ key: CredentialKey)
    func disableAutomaticRestore(_ key: CredentialKey)
}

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
    public func isAutomaticRestoreDisabled(_ key: CredentialKey) -> Bool {
        (records[key.service]?["disabledAccountIDs"] as? [String] ?? []).contains(key.accountID)
    }
    public func didSignIn(_ key: CredentialKey) {
        var all = records
        var record = all[key.service] ?? [:]
        record["lastAccountID"] = key.accountID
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

public enum CredentialPersistenceState: Equatable, Sendable {
    case memoryOnly, persisted, notPersisted, cleanupIncomplete
}
