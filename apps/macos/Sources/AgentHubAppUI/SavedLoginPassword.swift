import AgentHubCore
import Foundation
import Observation
import Security

/// A single operation may finish after revocation, but a queued operation must
/// check this flag before Security I/O and a delayed read must not publish data.
final class LoginPasswordAuthorization: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true
    var isActive: Bool { lock.withLock { active } }
    func invalidate() { lock.withLock { active = false } }
    @MainActor static func trackingChanges(_ observe: () -> Void) -> LoginPasswordAuthorization {
        let authorization = LoginPasswordAuthorization()
        withObservationTracking { observe() } onChange: { authorization.invalidate() }
        return authorization
    }
}

protocol LoginPasswordSecurity: Sendable {
    func copyMatching(_ query: [String: Any]) -> (OSStatus, Data?)
    func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus
    func add(_ attributes: [String: Any]) -> OSStatus
}

struct SystemLoginPasswordSecurity: LoginPasswordSecurity {
    func copyMatching(_ query: [String: Any]) -> (OSStatus, Data?) {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result as? Data)
    }
    func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus {
        SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    }
    func add(_ attributes: [String: Any]) -> OSStatus { SecItemAdd(attributes as CFDictionary, nil) }
}

/// This existing password feature remains separate from PAT persistence. Never
/// perform potentially interactive Security calls on the main actor.
final class QueuedLoginPasswordStore: @unchecked Sendable {
    private let security: any LoginPasswordSecurity
    private let queue = DispatchQueue(label: "agenthub.gui.remembered-password", qos: .userInitiated)
    private static let service = "com.ximing.agenthub.login-password"

    init(security: any LoginPasswordSecurity = SystemLoginPasswordSecurity()) { self.security = security }

    func read(serviceURL: URL, displayName: String, authorization: LoginPasswordAuthorization) async -> String? {
        guard let account = Self.account(serviceURL, displayName) else { return nil }
        return await withCheckedContinuation { continuation in
            queue.async {
                guard authorization.isActive else { continuation.resume(returning: nil); return }
                var query = Self.base(account)
                query[kSecReturnData as String] = true
                query[kSecMatchLimit as String] = kSecMatchLimitOne
                let (status, data) = self.security.copyMatching(query)
                guard authorization.isActive, status == errSecSuccess, let data,
                      let text = String(data: data, encoding: .utf8), !text.isEmpty else {
                    continuation.resume(returning: nil); return
                }
                continuation.resume(returning: text)
            }
        }
    }

    func save(password: String, serviceURL: URL, displayName: String, authorization: LoginPasswordAuthorization) async {
        guard !password.isEmpty, let account = Self.account(serviceURL, displayName), let data = password.data(using: .utf8) else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                defer { continuation.resume() }
                guard authorization.isActive else { return }
                let query = Self.base(account)
                let status = self.security.update(query, attributes: [kSecValueData as String: data])
                guard status == errSecItemNotFound, authorization.isActive else { return }
                var add = query
                add[kSecValueData as String] = data
                add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                _ = self.security.add(add)
            }
        }
    }

    private static func account(_ url: URL, _ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let service = try? CredentialKey.normalizedService(url) else { return nil }
        return service + "\n" + trimmed
    }
    private static func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }
}

/// Explicit caller authorization; this feature does not start automatic reads.
enum LoginPasswordKeychain {
    private static let store = QueuedLoginPasswordStore()
    static func read(serviceURL: URL, displayName: String, authorization: LoginPasswordAuthorization) async -> String? {
        await store.read(serviceURL: serviceURL, displayName: displayName, authorization: authorization)
    }
    static func save(password: String, serviceURL: URL, displayName: String, authorization: LoginPasswordAuthorization) async {
        await store.save(password: password, serviceURL: serviceURL, displayName: displayName, authorization: authorization)
    }
}
