import AgentHubCore
import Foundation

/// Chooses the password for one-click login. Keychain wins. The local account file
/// is used only when its service URL and display name match this login.
public enum SavedLoginResolver {
    public static func password(
        displayName: String,
        serviceURL: URL,
        keychainPassword: String?,
        fileServiceURL: URL?,
        fileDisplayName: String,
        filePassword: String
    ) -> String? {
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        if let keychainPassword, !keychainPassword.isEmpty { return keychainPassword }
        guard let fileServiceURL,
              let current = try? CredentialKey.normalizedService(serviceURL),
              let fileService = try? CredentialKey.normalizedService(fileServiceURL),
              current == fileService,
              name == fileDisplayName.trimmingCharacters(in: .whitespacesAndNewlines),
              !filePassword.isEmpty
        else { return nil }
        return filePassword
    }
}
