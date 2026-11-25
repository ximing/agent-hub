import AgentHubCore
import AgentHubUI
import Foundation

/// Explicit GUI composition only. SwiftPM model defaults never open Keychain.
@MainActor
enum GUISessionConfiguration {
    static var namespace: String {
        #if DEBUG
        "com.ximing.agenthub.dev"
        #else
        "com.ximing.agenthub"
        #endif
    }

    static func supportsPersistence(bundleIdentifier: String?) -> Bool { bundleIdentifier == namespace }

    static func live(serviceURL: URL) -> SessionCredentialConfiguration? {
        // An unbundled SwiftPM executable/test runner must not use the signed
        // app's namespace. This checks identity only, not signing validity.
        guard supportsPersistence(bundleIdentifier: Bundle.main.bundleIdentifier) else { return nil }
        return try? SessionCredentialConfiguration(
            serviceURL: serviceURL,
            store: KeychainCredentialStore(namespace: namespace, backend: .fileBased),
            preferences: DefaultsSessionAccountPreferences(defaults: .standard, namespace: namespace)
        )
    }
}
