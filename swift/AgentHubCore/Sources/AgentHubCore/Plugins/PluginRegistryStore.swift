import Darwin
import FileBackend
import Foundation

public struct PluginRegistration: Codable, Equatable, Sendable, Identifiable {
    public var id: String { manifest.id }
    public let manifest: PluginManifest
    public let sourceSpec: PluginSourceSpec
    public let resolvedRevision: String?
    public let packageDigest: String
    public let installedAt: Date
    public var enabled: Bool
    public var config: [String: PluginValue]
    public let developmentDirectory: URL?
    public init(manifest: PluginManifest, sourceSpec: PluginSourceSpec, resolvedRevision: String?, packageDigest: String,
                installedAt: Date = Date(), enabled: Bool = true, config: [String: PluginValue] = [:], developmentDirectory: URL? = nil) {
        self.manifest = manifest; self.sourceSpec = sourceSpec; self.resolvedRevision = resolvedRevision; self.packageDigest = packageDigest
        self.installedAt = installedAt; self.enabled = enabled; self.config = config; self.developmentDirectory = developmentDirectory
    }
}

/// Credentials use a separate Keychain namespace. The injected CredentialStore
/// permits deterministic tests without touching a user's real Keychain.
public actor PluginRegistryStore {
    public nonisolated let directory: URL
    private let credentials: any CredentialStore
    public init(directory: URL, credentials: any CredentialStore = KeychainCredentialStore(namespace: CLIKeychainNamespace.plugins)) {
        self.directory = directory; self.credentials = credentials
    }
    public func list() throws -> [PluginRegistration] { try PluginRegistryFiles(directory: directory).load() }
    public func plugin(id: String) throws -> PluginRegistration? { try list().first { $0.id == id } }
    public nonisolated func pluginDirectory(_ registration: PluginRegistration) -> URL {
        registration.developmentDirectory ?? directory.appendingPathComponent(registration.id)
    }
    public func setEnabled(id: String, enabled: Bool) throws {
        let files = PluginRegistryFiles(directory: directory), lock = try files.lock(); defer { lock.release() }
        try files.requireNoPendingMutation()
        var records = try files.load()
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw pluginFailure("PLUGIN_NOT_FOUND", "Plugin is not installed.") }
        records[index].enabled = enabled; try files.save(records)
    }
    public func saveConfiguration(id: String, config: [String: PluginValue], secrets: [String: String] = [:]) async throws {
        let files = PluginRegistryFiles(directory: directory), lock = try files.lock(); defer { lock.release() }
        try files.requireNoPendingMutation()
        var records = try files.load()
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw pluginFailure("PLUGIN_NOT_FOUND", "Plugin is not installed.") }
        let fields = records[index].manifest.configSchema
        guard try JSONEncoder().encode(config).count <= 262_144, try JSONEncoder().encode(secrets).count <= 262_144 else { throw pluginFailure("INVALID_CONFIG", "Plugin configuration exceeds its size limit.") }
        let secretKeys = Set(fields.filter { $0.type == "secret" }.map(\.key))
        guard Set(secrets.keys).isSubset(of: secretKeys), Set(config.keys).isDisjoint(with: secretKeys),
              Set(config.keys).isSubset(of: Set(fields.map(\.key)).union(["nodePath"])) else { throw pluginFailure("INVALID_CONFIG", "Configuration contains undeclared fields or misplaced secrets.") }
        for field in fields where field.type != "secret" {
            guard let value = config[field.key] else {
                if field.required == true { throw pluginFailure("INVALID_CONFIG", "A required configuration value is missing.") }
                continue
            }
            switch field.type {
            case "boolean": guard case .bool = value else { throw pluginFailure("INVALID_CONFIG", "Expected a boolean configuration value.") }
            default:
                guard let text = value.stringValue, !text.contains("\0"), field.type != "enum" || field.options?.contains(text) == true else { throw pluginFailure("INVALID_CONFIG", "Invalid configuration value.") }
                if ["binaryPath", "filePath"].contains(field.type), !text.hasPrefix("/") { throw pluginFailure("INVALID_CONFIG", "Select an absolute local path.") }
            }
        }
        if !secrets.isEmpty {
            let key = try credentialKey(id), previous = try await credentials.read(key)
            var stored = try decodeSecrets(previous)
            for (name, value) in secrets { if value.isEmpty { stored.removeValue(forKey: name) } else { stored[name] = value } }
            let token = String(decoding: try JSONEncoder().encode(stored), as: UTF8.self)
            let result = try await credentials.save(StoredCredential(token: token), for: key, epoch: 0,
                expectedVersion: previous.map { .equals($0.credentialVersion) } ?? .absent)
            guard result == .applied else { throw pluginFailure("CONFIG_CONFLICT", "Plugin secrets changed concurrently; retry configuration.") }
        }
        records[index].config = config; try files.save(records)
    }
    public func secrets(id: String) async throws -> [String: String] {
        guard let registration = try plugin(id: id) else { throw pluginFailure("PLUGIN_NOT_FOUND", "Plugin is not installed.") }
        let declared = Set(registration.manifest.configSchema.filter { $0.type == "secret" }.map(\.key))
        return try decodeSecrets(await credentials.read(credentialKey(id))).filter { declared.contains($0.key) }
    }
    func removeSecrets(id: String) async throws {
        let key = try credentialKey(id), old = try await credentials.read(key)
        guard let old else { return }
        guard try await credentials.remove(key, epoch: 0, expectedVersion: .equals(old.credentialVersion)) == .applied else { throw pluginFailure("CONFIG_CONFLICT", "Plugin secrets changed concurrently.") }
    }
    public func provider(id: String, resolver: StableBinaryResolver = .init()) async throws -> ExecSkillSourceProvider {
        guard let record = try plugin(id: id), record.enabled else { throw pluginFailure("PLUGIN_DISABLED", "Plugin is missing or disabled.") }
        if record.developmentDirectory == nil {
            guard try pluginPackageDigest(pluginPackageFiles(root: pluginDirectory(record))) == record.packageDigest else { throw pluginFailure("MODIFIED_PLUGIN", "Plugin files changed after trust review; reinstall to review the new code.") }
        }
        return ExecSkillSourceProvider(runner: ExecPluginRunner(root: pluginDirectory(record), manifest: record.manifest, resolver: resolver),
            config: record.config, secrets: try await secrets(id: id))
    }
    private func credentialKey(_ id: String) throws -> CredentialKey {
        guard PluginManifestValidator.validID(id) else { throw pluginFailure("INVALID_PLUGIN_ID", "Invalid plugin identifier.") }
        return try CredentialKey(serviceURL: URL(string: "https://plugins.agenthub.invalid")!, accountID: id)
    }
    private func decodeSecrets(_ credential: StoredCredential?) throws -> [String: String] {
        guard let credential else { return [:] }
        guard let values = try? JSONDecoder().decode([String: String].self, from: Data(credential.token.utf8)) else { throw pluginFailure("CORRUPT_SECRETS", "Stored plugin credentials cannot be decoded.") }
        return values
    }
}

struct PluginRegistryFiles {
    let directory: URL
    struct Body: Codable { var schemaVersion = 1; var plugins: [PluginRegistration] }
    func lock() throws -> ManagedFileLock {
        let root = try secureRoot(create: true)
        return try ManagedFileLock(root: root)
    }
    func requireNoPendingMutation() throws {
        let root = try secureRoot(create: false)
        for name in ["plugin-pending.json", "plugin-removal.json"] {
            if try root.read(name, limit: 1_048_576) != nil { throw pluginFailure("PLUGIN_RECOVERY_REQUIRED", "Complete the pending plugin lifecycle operation before editing configuration.") }
        }
    }
    func secureRoot(create: Bool) throws -> ManagedDirectory {
        let root = try ManagedDirectory(url: directory, create: create)
        guard root.info.st_uid == geteuid(), root.info.st_mode & 0o077 == 0 else { throw pluginFailure("UNSAFE_REGISTRY", "Plugin registry directory must be private (0700).") }
        return root
    }
    func load() throws -> [PluginRegistration] {
        let root: ManagedDirectory
        do { root = try secureRoot(create: false) } catch ManagedInstallationError.missingTarget { return [] }
        // FileBackend may retain its publication inode in the private recovery
        // journal after an atomic replacement, just as for native manifests.
        guard let data = try root.read("registry.json", limit: 4_194_304, allowHardlinks: true) else { return [] }
        var info = stat()
        guard fstatat(root.fd, "registry.json", &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & 0o077 == 0,
              let body = try? JSONDecoder().decode(Body.self, from: data), body.schemaVersion == 1,
              Set(body.plugins.map(\.id)).count == body.plugins.count else { throw pluginFailure("CORRUPT_REGISTRY", "Plugin registry is invalid.") }
        for record in body.plugins {
            _ = try PluginManifestValidator.validate(record.manifest)
            _ = try record.sourceSpec.validated()
            guard record.packageDigest.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil,
                  try JSONEncoder().encode(record.config).count <= 262_144,
                  Set(record.config.keys).isDisjoint(with: record.manifest.configSchema.filter { $0.type == "secret" }.map(\.key)) else { throw pluginFailure("CORRUPT_REGISTRY", "Plugin registry contains invalid configuration.") }
            if let development = record.developmentDirectory {
                guard case .localDirectory(let url, true) = record.sourceSpec, development == url else { throw pluginFailure("CORRUPT_REGISTRY", "Invalid development directory.") }
            }
        }
        return body.plugins
    }
    func save(_ plugins: [PluginRegistration]) throws {
        let anchor = try secureRoot(create: true), backend = try AnchoredRoot.open(url: anchor.url)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Body(plugins: plugins))
        if try backend.exists(relativePath: "registry.json") {
            let previous = try backend.read(relativePath: "registry.json")
            let attempt = try backend.stageReplace(relativePath: "registry.json", newBytes: data,
                expected: ExpectedFile(sha256: ContentDigest.bytes(previous), identity: backend.fileIdentity(relativePath: "registry.json")))
            guard case .committed = try backend.commitReplace(attempt.id) else { throw pluginFailure("REGISTRY_CONFLICT", "Plugin registry changed concurrently.") }
        } else { _ = try backend.createFile(relativePath: "registry.json", bytes: data) }
    }
}
