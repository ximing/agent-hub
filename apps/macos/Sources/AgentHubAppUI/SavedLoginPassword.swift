import AgentHubCore
import Foundation
import Security

/// Password remembered on this Mac for one-click login. Separate from the access-token item.
enum LoginPasswordKeychain {
    private static let service = "com.ximing.agenthub.login-password"

    static func read(serviceURL: URL, displayName: String) -> String? {
        guard let account = account(serviceURL, displayName) else { return nil }
        var query = base(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        let text = String(data: data, encoding: .utf8)
        return text?.isEmpty == false ? text : nil
    }

    static func save(password: String, serviceURL: URL, displayName: String) {
        guard !password.isEmpty, let account = account(serviceURL, displayName), let data = password.data(using: .utf8) else { return }
        let query = base(account)
        let values = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        guard status == errSecItemNotFound else { return }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    private static func account(_ url: URL, _ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let service = try? CredentialKey.normalizedService(url) else { return nil }
        return service + "\n" + trimmed
    }

    private static func base(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

/// The account file written for this Mac. Values are not logged.
enum LocalHubEnv {
    static func read() -> (url: URL, displayName: String, password: String)? {
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/agent-hub/hub.env")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        var values: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let raw = line.trimmingCharacters(in: .whitespaces)
            guard !raw.isEmpty, !raw.hasPrefix("#"), let mark = raw.firstIndex(of: "=") else { continue }
            let key = String(raw[..<mark])
            var value = String(raw[raw.index(after: mark)...]).trimmingCharacters(in: .whitespaces)
            if value.count >= 2, value.first == "\"", value.last == "\"" {
                value = String(value.dropFirst().dropLast())
            }
            values[key] = value
        }
        guard let urlText = values["AGENT_HUB_BASE_URL"], let url = URL(string: urlText),
              let password = values["AGENT_HUB_PASSWORD"], !password.isEmpty else { return nil }
        let displayName = values["AGENT_HUB_DISPLAY_NAME"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (url, displayName?.isEmpty == false ? displayName! : "agent-hub", password)
    }
}
