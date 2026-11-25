import Foundation

/// JSON values preserve the plugin protocol without passing untyped objects across actors.
public enum PluginValue: Codable, Equatable, Sendable {
    case string(String), bool(Bool), number(Double), object([String: PluginValue]), array([PluginValue]), null
    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode([String: PluginValue].self) { self = .object(v) }
        else { self = .array(try c.decode([PluginValue].self)) }
    }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }
    public var stringValue: String? { if case .string(let v) = self { v } else { nil } }
}

public struct PluginManifest: Codable, Equatable, Sendable {
    public struct Runtime: Codable, Equatable, Sendable {
        public let kind: String
        public let minVersion: String?
        public init(kind: String, minVersion: String? = nil) { self.kind = kind; self.minVersion = minVersion }
    }
    public struct MetadataSyncPolicy: Codable, Equatable, Sendable {
        public var allowTitle: Bool
        public var allowTags: Bool
        public var allowDescription: Bool
        public var allowDigest: Bool
        public init(allowTitle: Bool = true, allowTags: Bool = true, allowDescription: Bool = false, allowDigest: Bool = true) {
            self.allowTitle = allowTitle; self.allowTags = allowTags; self.allowDescription = allowDescription; self.allowDigest = allowDigest
        }
    }
    public struct ConfigField: Codable, Equatable, Sendable {
        public let key: String
        public let label: String
        public let type: String
        public let binaryName: String?
        public let required: Bool?
        public let options: [String]?
        public let defaultValue: PluginValue?
        public let help: String?
        enum CodingKeys: String, CodingKey { case key, label, type, binaryName, required, options, defaultValue = "default", help }
        public init(key: String, label: String, type: String, binaryName: String? = nil, required: Bool? = nil,
                    options: [String]? = nil, defaultValue: PluginValue? = nil, help: String? = nil) {
            self.key = key; self.label = label; self.type = type; self.binaryName = binaryName; self.required = required
            self.options = options; self.defaultValue = defaultValue; self.help = help
        }
    }
    public struct Filter: Codable, Equatable, Sendable {
        public let key: String
        public let label: String
        public let type: String
        public let options: [String]?
        public let defaultValue: PluginValue?
        enum CodingKeys: String, CodingKey { case key, label, type, options, defaultValue = "default" }
        public init(key: String, label: String, type: String, options: [String]? = nil, defaultValue: PluginValue? = nil) {
            self.key = key; self.label = label; self.type = type; self.options = options; self.defaultValue = defaultValue
        }
    }
    public let schemaVersion: Int
    public let id: String
    public let displayName: String
    public let version: String
    public let description: String?
    public let icon: String?
    public let executable: String
    public let runtime: Runtime?
    public let capabilities: [String]
    public let contentPolicy: String
    public var metadataSyncPolicy: MetadataSyncPolicy
    public let configSchema: [ConfigField]
    public let filters: [Filter]
    public init(schemaVersion: Int = 1, id: String, displayName: String, version: String, description: String? = nil,
                icon: String? = nil, executable: String, runtime: Runtime? = nil, capabilities: [String] = ["search", "fetch"],
                contentPolicy: String = "metadataOnly", metadataSyncPolicy: MetadataSyncPolicy = .init(),
                configSchema: [ConfigField] = [], filters: [Filter] = []) {
        self.schemaVersion = schemaVersion; self.id = id; self.displayName = displayName; self.version = version
        self.description = description; self.icon = icon; self.executable = executable; self.runtime = runtime
        self.capabilities = capabilities; self.contentPolicy = contentPolicy; self.metadataSyncPolicy = metadataSyncPolicy
        self.configSchema = configSchema; self.filters = filters
    }
}

public struct PluginError: Error, Codable, Equatable, Sendable, LocalizedError {
    public let code: String
    public let message: String
    public let retryable: Bool
    public init(code: String, message: String, retryable: Bool = false) { self.code = code; self.message = message; self.retryable = retryable }
    public var errorDescription: String? { message }
}

func pluginFailure(_ code: String, _ message: String) -> PluginError { PluginError(code: code, message: message) }

public enum PluginManifestValidator {
    public static let maxBytes = 262_144
    public static func decode(_ data: Data, root: URL? = nil) throws -> PluginManifest {
        guard data.count <= maxBytes, String(data: data, encoding: .utf8) != nil else { throw pluginFailure("INVALID_MANIFEST", "Plugin manifest exceeds its UTF-8 size limit.") }
        do { return try validate(JSONDecoder().decode(PluginManifest.self, from: data), root: root) }
        catch let error as PluginError { throw error }
        catch { throw pluginFailure("INVALID_MANIFEST", "Plugin manifest is not valid JSON for schema version 1.") }
    }
    public static func validate(_ input: PluginManifest, root: URL? = nil) throws -> PluginManifest {
        var manifest = input
        guard manifest.schemaVersion == 1, validID(manifest.id), !manifest.displayName.isEmpty, !manifest.version.isEmpty,
              validRelative(manifest.executable), Set(manifest.capabilities).isSuperset(of: ["search", "fetch"]),
              Set(manifest.capabilities).isSubset(of: ["healthcheck", "search", "fetch", "checkUpdates"]),
              ["metadataOnly", "hostedAllowed"].contains(manifest.contentPolicy),
              manifest.runtime == nil || ["node", "native"].contains(manifest.runtime!.kind),
              manifest.runtime?.minVersion == nil || manifest.runtime!.minVersion!.range(of: "^[0-9]+\\.[0-9]+\\.[0-9]+$", options: .regularExpression) != nil,
              Set(manifest.configSchema.map(\.key)).count == manifest.configSchema.count,
              Set(manifest.filters.map(\.key)).count == manifest.filters.count else { throw pluginFailure("INVALID_MANIFEST", "Plugin manifest contains an invalid field.") }
        for field in manifest.configSchema {
            guard validKey(field.key), ["string", "boolean", "enum", "filePath", "binaryPath", "secret"].contains(field.type),
                  field.binaryName == nil || StableBinaryResolver.validBinaryName(field.binaryName!),
                  field.type != "enum" || field.options?.isEmpty == false,
                  field.type != "secret" || field.defaultValue == nil else { throw pluginFailure("INVALID_MANIFEST", "Invalid plugin configuration field.") }
        }
        for field in manifest.filters {
            guard validKey(field.key), ["text", "boolean", "enum"].contains(field.type), field.type != "enum" || field.options?.isEmpty == false else { throw pluginFailure("INVALID_MANIFEST", "Invalid plugin filter.") }
        }
        if manifest.contentPolicy == "metadataOnly" { manifest.metadataSyncPolicy.allowDescription = false }
        if let root {
            let directory = try ManagedDirectory(url: root, create: false)
            let path = manifest.executable.hasPrefix("./") ? String(manifest.executable.dropFirst(2)) : manifest.executable
            let executable = directory.url.appendingPathComponent(path)
            // Walking every component rejects parent links, not just a linked entry point.
            _ = try ManagedDirectory(url: executable.deletingLastPathComponent(), create: false)
            var info = stat()
            guard lstat(executable.path, &info) == 0, posixKind(info.st_mode) == "file", info.st_nlink == 1,
                  manifest.runtime?.kind == "node" || info.st_mode & 0o111 != 0 else { throw pluginFailure("INVALID_EXECUTABLE", "Plugin executable must be a regular file inside its root.") }
        }
        return manifest
    }
    public static func validID(_ value: String) -> Bool {
        value.utf8.count <= 100 && value.range(of: "^[a-z0-9]+(?:-[a-z0-9]+)*$", options: .regularExpression) != nil
    }
    static func validKey(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 100 && value.range(of: "^[A-Za-z][A-Za-z0-9_]*$", options: .regularExpression) != nil
    }
    static func validRelative(_ value: String) -> Bool {
        let path = value.hasPrefix("./") ? String(value.dropFirst(2)) : value
        return !path.isEmpty && !path.hasPrefix("/") && !path.contains("\\") && !path.contains("\0")
            && path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }
}
