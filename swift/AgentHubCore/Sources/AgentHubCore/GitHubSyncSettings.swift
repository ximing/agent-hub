import Foundation

/// Non-secret GitHub sync preferences for the CLI. This file is not the app's UserDefaults domain and holds no token.
public struct GitHubSyncSettings: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var enabled: Bool
    public var intervalMinutes: Int

    public init(schemaVersion: Int = GitHubSyncSettings.currentSchemaVersion, enabled: Bool = false, intervalMinutes: Int = 30) {
        self.schemaVersion = schemaVersion
        self.enabled = enabled
        self.intervalMinutes = GitHubSyncSchedule.normalizedInterval(intervalMinutes)
    }
}

public enum GitHubSyncSettingsStore {
    public static func load(from file: URL) throws -> GitHubSyncSettings {
        guard let data = try CLIStateFile.read(file) else { return GitHubSyncSettings() }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CLIConfigurationError.corrupt
        }
        let allowed: Set<String> = ["schemaVersion", "enabled", "intervalMinutes"]
        for key in object.keys where !allowed.contains(key) { throw CLIConfigurationError.unknownField(key) }
        guard let schema = jsonInt(object["schemaVersion"]), schema == GitHubSyncSettings.currentSchemaVersion else {
            throw CLIConfigurationError.unknownSchema(jsonInt(object["schemaVersion"]) ?? -1)
        }
        guard let enabled = jsonBool(object["enabled"]), let interval = jsonInt(object["intervalMinutes"]) else {
            throw CLIConfigurationError.corrupt
        }
        return GitHubSyncSettings(schemaVersion: schema, enabled: enabled, intervalMinutes: interval)
    }

    public static func save(_ settings: GitHubSyncSettings, to file: URL) throws {
        let stored = GitHubSyncSettings(
            schemaVersion: GitHubSyncSettings.currentSchemaVersion,
            enabled: settings.enabled,
            intervalMinutes: settings.intervalMinutes
        )
        let object: [String: Any] = [
            "schemaVersion": stored.schemaVersion,
            "enabled": stored.enabled,
            "intervalMinutes": stored.intervalMinutes,
        ]
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        try CLIStateFile.writeAtomically(data, to: file)
    }
}

private func jsonInt(_ value: Any?) -> Int? {
    guard let number = value as? NSNumber else { return nil }
    if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
    return number.intValue
}

private func jsonBool(_ value: Any?) -> Bool? {
    guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
    return number.boolValue
}
