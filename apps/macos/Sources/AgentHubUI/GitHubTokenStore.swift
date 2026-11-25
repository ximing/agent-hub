import Foundation
import Security

public protocol GitHubTokenStoring: Sendable {
    func readToken() async -> String?
    func saveToken(_ token: String) async throws
    func deleteToken() async throws
}

public enum GitHubTokenStoreError: Error, Equatable, Sendable, LocalizedError {
    case invalidToken
    case keychainFailure(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .invalidToken:
            "请输入有效的 GitHub 访问令牌（不能包含空白或换行）。"
        case let .keychainFailure(status):
            "macOS 钥匙串操作失败（错误码 \(status)）。"
        }
    }
}

public enum GitHubTokenMask {
    /// Returns a safe non-sensitive masked preview such as `ghp_••••1234` or `github_pat_••••abcd`.
    public static func preview(for raw: String) -> String {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return "" }
        let suffix = String(token.suffix(4))
        if token.hasPrefix("github_pat_"), token.count > 15 {
            return "github_pat_••••\(suffix)"
        }
        if token.hasPrefix("ghp_") || token.hasPrefix("gho_") || token.hasPrefix("ghu_") || token.hasPrefix("ghs_"), token.count > 8 {
            return "\(token.prefix(4))••••\(suffix)"
        }
        if token.count <= 6 {
            return "••••"
        }
        return "\(token.prefix(2))••••\(suffix)"
    }

    public static func validate(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(where: { $0.isWhitespace || $0.isNewline }),
              trimmed.utf8.count <= 4096
        else {
            throw GitHubTokenStoreError.invalidToken
        }
        return trimmed
    }
}

public actor InMemoryGitHubTokenStore: GitHubTokenStoring {
    private var stored: String?

    public init(initialToken: String? = nil) {
        self.stored = initialToken
    }

    public func readToken() async -> String? {
        stored
    }

    public func saveToken(_ token: String) async throws {
        stored = try GitHubTokenMask.validate(token)
    }

    public func deleteToken() async throws {
        stored = nil
    }
}

/// Persists an optional read-only GitHub PAT in the user's macOS Keychain,
/// strictly isolated from Agent Hub account credentials and never sent to the Hub server.
public final class KeychainGitHubTokenStore: GitHubTokenStoring, @unchecked Sendable {
    private let service: String
    private let account: String
    private let queue = DispatchQueue(label: "agenthub.github-token.keychain", qos: .userInitiated)

    public init(service: String, account: String = "github.com") {
        self.service = service
        self.account = account
    }

    public static func live(bundleIdentifier: String? = Bundle.main.bundleIdentifier) -> KeychainGitHubTokenStore {
        let base = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = (base?.isEmpty == false) ? base! : "com.ximing.agenthub.dev"
        return KeychainGitHubTokenStore(service: "\(prefix).github-token")
    }

    public func readToken() async -> String? {
        await withCheckedContinuation { continuation in
            queue.async {
                var query = self.baseQuery()
                query[kSecReturnData as String] = true
                query[kSecMatchLimit as String] = kSecMatchLimitOne
                var result: CFTypeRef?
                let status = SecItemCopyMatching(query as CFDictionary, &result)
                guard status == errSecSuccess,
                      let data = result as? Data,
                      let text = String(data: data, encoding: .utf8),
                      !text.isEmpty else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: text)
            }
        }
    }

    public func saveToken(_ token: String) async throws {
        let validated = try GitHubTokenMask.validate(token)
        guard let data = validated.data(using: .utf8) else {
            throw GitHubTokenStoreError.invalidToken
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                let query = self.baseQuery()
                let updateStatus = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
                if updateStatus == errSecSuccess {
                    continuation.resume()
                    return
                }
                if updateStatus != errSecItemNotFound {
                    continuation.resume(throwing: GitHubTokenStoreError.keychainFailure(updateStatus))
                    return
                }
                var add = query
                add[kSecValueData as String] = data
                add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                let addStatus = SecItemAdd(add as CFDictionary, nil)
                if addStatus == errSecSuccess {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: GitHubTokenStoreError.keychainFailure(addStatus))
                }
            }
        }
    }

    public func deleteToken() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                let status = SecItemDelete(self.baseQuery() as CFDictionary)
                if status == errSecSuccess || status == errSecItemNotFound {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: GitHubTokenStoreError.keychainFailure(status))
                }
            }
        }
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
