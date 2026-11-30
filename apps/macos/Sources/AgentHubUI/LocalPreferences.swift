import Foundation

public enum HubLocalPreferences {
    public static let showSummaries = "hub.showSummaries"
    public static let defaultKind = "hub.defaultKind"
    public static let displayName = "hub.displayName"
    public static let showsInspector = "hub.showsInspector"
    public static let showsSidebar = "hub.showsSidebar"
    public static let serviceURL = "hub.serviceURL"
    public static let githubSyncEnabled = "hub.githubSync.enabled"
    public static let githubSyncIntervalMinutes = "hub.githubSync.intervalMinutes"
    public static let cloudInstallationCheckSeconds = "hub.checks.cloudInstallations.seconds"
    public static let externalSourceCheckSeconds = "hub.checks.externalSources.seconds"

    /// A base URL must not contain credentials or request-specific components.
    public static func validatedServiceURL(_ raw: String) -> URL? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: value),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              parts.port.map({ (1...65535).contains($0) }) ?? true,
              let url = parts.url else { return nil }
        return url
    }
}
