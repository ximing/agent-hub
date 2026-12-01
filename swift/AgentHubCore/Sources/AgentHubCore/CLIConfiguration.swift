import Darwin
import Foundation

/// CLI connection preferences. Tokens, passwords, and OIDC codes are rejected at decode time.
public struct CLIConfiguration: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var serviceURL: String?

    public init(schemaVersion: Int = CLIConfiguration.currentSchemaVersion, serviceURL: String? = nil) {
        self.schemaVersion = schemaVersion
        self.serviceURL = serviceURL
    }

    public static var currentSchemaVersion: Int { StatePaths.cliConfigurationSchemaVersion }
}

public enum CLIConfigurationError: Error, Equatable, Sendable {
    case corrupt
    case unknownSchema(Int)
    case secretField
    case unknownField(String)
    case invalidServiceURL
    case unsafeLocation
    case unsafePermissions
    case unreadable
}

public enum CLIConfigurationCodec {
    private static let allowedKeys: Set<String> = ["schemaVersion", "serviceURL"]
    private static let forbiddenKeys: Set<String> = [
        "token", "password", "pat", "accesstoken", "refreshtoken", "githubtoken", "secret",
        "authorization", "code", "bearer", "idempotencykey", "credential",
    ]

    public static func decode(_ data: Data) throws -> CLIConfiguration {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CLIConfigurationError.corrupt
        }
        try rejectSecrets(object)
        for key in object.keys where !allowedKeys.contains(key) {
            throw CLIConfigurationError.unknownField(key)
        }
        guard let schema = integer(object["schemaVersion"]) else { throw CLIConfigurationError.corrupt }
        guard schema == CLIConfiguration.currentSchemaVersion else { throw CLIConfigurationError.unknownSchema(schema) }
        let service: String?
        if object["serviceURL"] == nil || object["serviceURL"] is NSNull {
            service = nil
        } else if let value = object["serviceURL"] as? String {
            service = try normalizeServiceURL(value)
        } else {
            throw CLIConfigurationError.invalidServiceURL
        }
        return CLIConfiguration(schemaVersion: schema, serviceURL: service)
    }

    public static func encode(_ configuration: CLIConfiguration) throws -> Data {
        guard configuration.schemaVersion == CLIConfiguration.currentSchemaVersion else {
            throw CLIConfigurationError.unknownSchema(configuration.schemaVersion)
        }
        var object: [String: Any] = ["schemaVersion": configuration.schemaVersion]
        if let serviceURL = configuration.serviceURL {
            object["serviceURL"] = try normalizeServiceURL(serviceURL)
        }
        guard JSONSerialization.isValidJSONObject(object) else { throw CLIConfigurationError.corrupt }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    public static func normalizeServiceURL(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else { throw CLIConfigurationError.invalidServiceURL }
        do {
            return try CredentialKey.normalizedService(url)
        } catch {
            throw CLIConfigurationError.invalidServiceURL
        }
    }

    static func rejectSecrets(_ value: Any) throws {
        if let object = value as? [String: Any] {
            for (key, child) in object {
                if forbiddenKeys.contains(key.lowercased()) { throw CLIConfigurationError.secretField }
                try rejectSecrets(child)
            }
        } else if let values = value as? [Any] {
            for child in values { try rejectSecrets(child) }
        }
    }

    private static func integer(_ value: Any?) -> Int? {
        // JSON true is an NSNumber. `is Bool` is also true for 0 and 1, so the boolean type has to be checked first.
        guard let number = value as? NSNumber else { return nil }
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        let double = number.doubleValue
        guard double >= Double(Int.min), double <= Double(Int.max), double == double.rounded() else { return nil }
        return Int(double)
    }
}

/// Reads `StatePaths.cliConfigurationFile`. Missing is nil. A symlink or a group/world-readable file is refused.
public enum CLIConfigurationStore {
    public static func load(from file: URL) throws -> CLIConfiguration? {
        guard let data = try CLIStateFile.read(file) else { return nil }
        return try CLIConfigurationCodec.decode(data)
    }

    public static func save(_ configuration: CLIConfiguration, to file: URL) throws {
        try CLIStateFile.writeAtomically(try CLIConfigurationCodec.encode(configuration), to: file)
    }

    /// Missing is success. A symlink is refused and left in place.
    public static func reset(file: URL) throws {
        try CLIStateFile.removeRegularFile(file)
    }
}

/// Business commands resolve the service URL in this order. The parser still records flag and environment only.
public enum ServiceURLPrecedence {
    public static let fallback = "http://127.0.0.1:3040"

    public static func resolve(flag: String?, environment: String?, configuration: String?) throws -> URL {
        let raw = flag ?? environment ?? configuration ?? fallback
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw CLIConfigurationError.invalidServiceURL
        }
        return url
    }
}
