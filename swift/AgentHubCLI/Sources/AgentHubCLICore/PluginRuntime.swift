import AgentHubContract
import AgentHubCore
import Darwin
import Foundation

/// Shared dependencies let embedding clients and tests use isolated registries,
/// credentials, homes and terminal input without contacting a live service.
public struct PluginCLIContext: Sendable {
    public let registry: PluginRegistryStore
    public let installer: PluginInstaller
    public let resolver: StableBinaryResolver
    public let home: URL
    public let installationDirectory: URL
    public let interactive: Bool
    public let writeTrust: @Sendable (String) -> Void
    public let confirmTrust: @Sendable () async throws -> Bool
    public let readSecret: @Sendable () async throws -> String

    public init(registry: PluginRegistryStore, home: URL, installationDirectory: URL,
                resolver: StableBinaryResolver? = nil, installer: PluginInstaller? = nil,
                interactive: Bool = false,
                writeTrust: @escaping @Sendable (String) -> Void = { _ in },
                confirmTrust: @escaping @Sendable () async throws -> Bool = { false },
                readSecret: @escaping @Sendable () async throws -> String = { throw PluginError(code: "INVALID_CONFIG", message: "secret stdin is unavailable") }) {
        self.registry = registry; self.home = home; self.installationDirectory = installationDirectory
        let resolver = resolver ?? StableBinaryResolver(home: home)
        self.resolver = resolver; self.installer = installer ?? PluginInstaller(registry: registry, resolver: resolver)
        self.interactive = interactive; self.writeTrust = writeTrust; self.confirmTrust = confirmTrust; self.readSecret = readSecret
    }

    static func live(_ invocation: Invocation) -> PluginCLIContext {
        let paths = invocation.runtime?.paths ?? StatePaths.resolving(environment: invocation.environment)
        let installationDirectory = invocation.flags["state-directory"] == nil
            ? paths.managedInstallationsDirectory : invocation.stateDirectory
        let credentials = invocation.runtime?.pluginCredentials() ?? KeychainCredentialStore(namespace: CLIKeychainNamespace.plugins)
        return PluginCLIContext(registry: PluginRegistryStore(directory: paths.pluginRegistryDirectory, credentials: credentials),
            home: paths.home, installationDirectory: installationDirectory, interactive: isatty(STDIN_FILENO) == 1,
            writeTrust: { FileHandle.standardError.write(Data(($0 + "\n").utf8)) },
            confirmTrust: {
                FileHandle.standardError.write(Data("Trust this executable plugin? [y/N] ".utf8))
                return readLine()?.lowercased() == "y"
            }, readSecret: {
                // Disable echo on a terminal; read only one bounded line on pipes too.
                var previous = termios()
                let terminal = tcgetattr(STDIN_FILENO, &previous) == 0
                if terminal {
                    var hidden = previous; hidden.c_lflag &= ~tcflag_t(ECHO)
                    _ = tcsetattr(STDIN_FILENO, TCSANOW, &hidden)
                }
                defer { if terminal { _ = tcsetattr(STDIN_FILENO, TCSANOW, &previous) } }
                var bytes = Data()
                while true {
                    let next = FileHandle.standardInput.readData(ofLength: 1)
                    if next.isEmpty || next.first == 10 { break }
                    guard bytes.count < 262_144 else { throw CLIFailure.usage("secret stdin exceeds its limit") }
                    bytes.append(next)
                }
                if bytes.last == 13 { bytes.removeLast() }
                guard let value = String(data: bytes, encoding: .utf8), !value.contains("\0") else {
                    throw CLIFailure.usage("secret stdin must be UTF-8 text")
                }
                return value
            })
    }
}

func pluginContext(_ invocation: Invocation) -> PluginCLIContext { invocation.pluginContext ?? .live(invocation) }

struct PluginDisplay: Encodable {
    let id: String
    let displayName: String
    let version: String
    let enabled: Bool
    let packageDigest: String
    let developmentLink: Bool
    init(_ record: PluginRegistration) {
        id = record.id; displayName = record.manifest.displayName; version = record.manifest.version
        enabled = record.enabled; packageDigest = record.packageDigest; developmentLink = record.developmentDirectory != nil
    }
}

func requirePlugin(_ id: String, context: PluginCLIContext) async throws -> PluginRegistration {
    guard PluginManifestValidator.validID(id) else { throw CLIFailure.usage("invalid plugin id") }
    guard let record = try await context.registry.plugin(id: id) else { throw CLIFailure.usage("plugin is not installed") }
    return record
}

func keyValue(_ raw: String) throws -> (String, String) {
    let parts = raw.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2, !parts[0].isEmpty else { throw CLIFailure.usage("expected key=value") }
    return (String(parts[0]), String(parts[1]))
}

func pluginResult<T: Encodable>(_ invocation: Invocation, value: T, text: String) throws -> CLIResult {
    renderSuccess(json: invocation.json, requestId: invocation.requestId, data: try jsonValue(value), text: text)
}

func acceptPluginTrust(_ prepared: PreparedPluginInstall, yes: Bool, context: PluginCLIContext) async throws {
    let manifest = prepared.manifest
    let source = String(decoding: try JSONEncoder().encode(prepared.sourceSpec), as: UTF8.self)
    let summary = """
    Plugin trust review: \(manifest.id) — \(manifest.displayName) \(manifest.version)
    Source: \(source)
    Revision: \(prepared.resolvedRevision ?? "local/archive")
    Package SHA-256: \(prepared.packageDigest)
    Executable: \(manifest.executable); runtime: \(manifest.runtime?.kind ?? "native")
    Capabilities: \(manifest.capabilities.joined(separator: ", "))
    Content policy: \(manifest.contentPolicy)
    Metadata policy: title=\(manifest.metadataSyncPolicy.allowTitle), tags=\(manifest.metadataSyncPolicy.allowTags), digest=\(manifest.metadataSyncPolicy.allowDigest); description only with --note
    Replaces existing: \(prepared.replacesExistingPlugin); executable changed: \(prepared.executableChanged); capabilities changed: \(prepared.capabilitiesChanged); policy broadened: \(prepared.contentPolicyBroadened)
    This plugin runs code locally with your user permissions and receives configured secrets via stdin.
    """
    context.writeTrust(summary)
    if yes { return }
    guard context.interactive else {
        throw CLIFailure(exitCode: 2, errorCode: "PLUGIN_TRUST_REQUIRED", message: "Review the trust summary and pass --yes in non-interactive mode.", details: .string(summary))
    }
    guard try await context.confirmTrust() else { throw CLIFailure.usage("plugin trust was declined; no plugin installed") }
}

private struct PreviewFile: Encodable {
    let path: String
    let text: String?
    let binary: Bool
    let byteLength: Int
    let executable: Bool
}
private struct PreviewResult: Encodable {
    let pluginId: String
    let externalId: String
    let title: String
    let slug: String
    let files: [PreviewFile]
    let diagnostics: [String]
}

func previewExternalSource(_ invocation: Invocation, pluginID: String, externalID: String) async throws -> CLIResult {
    let context = pluginContext(invocation)
    let fetched = try await context.registry.provider(id: pluginID, resolver: context.resolver)
        .fetch(ExternalSkillFetchRequest(externalId: externalID, name: externalID))
    defer { try? fetched.cleanup() }
    let package = try fetched.readExternalPackage()
    let markdown = package.file("SKILL.md")?.text ?? ""
    let frontmatter = SkillFrontmatterParser.parse(markdown)
    let slug = frontmatter.name ?? fetched.slug
    var issues = frontmatter.issues
    if !PluginManifestValidator.validID(slug) { issues.append("Skill name must be a lowercase slug; installation is blocked.") }
    if slug != fetched.skillDirectory.lastPathComponent { issues.append("Final installation directory: \(slug)") }
    let binaryFiles = package.binaryFiles
    if !binaryFiles.isEmpty {
        issues.append("Contains \(binaryFiles.count) binary file(s) (\(binaryFiles.map(\.relativePath).joined(separator: ", "))) preserved verbatim on install.")
    }
    let result = PreviewResult(pluginId: pluginID, externalId: externalID, title: fetched.title, slug: slug,
        files: package.files.map { PreviewFile(path: $0.relativePath, text: $0.text, binary: $0.isBinary, byteLength: $0.byteLength, executable: $0.executable) },
        diagnostics: issues)
    return try pluginResult(invocation, value: result,
        text: (["\(fetched.title) — \(slug)"] + package.files.map { $0.isBinary ? "\($0.relativePath) [binary, \($0.byteLength) bytes]" : $0.relativePath } + issues + [markdown]).joined(separator: "\n"))
}



func mapPluginCommandFailure(_ error: any Error) -> CLIFailure? {
    if let error = error as? PluginError {
        let code: Int32
        switch error.code {
        case "AUTH_REQUIRED": code = 3
        case "NETWORK_UNAVAILABLE", "PLUGIN_TIMEOUT", "GIT_FAILED": code = 6
        case "CONFIG_CONFLICT", "PLUGIN_CONFLICT": code = 4
        case "MODIFIED_PLUGIN", "UNOWNED_PLUGIN", "PLUGIN_RECOVERY_REQUIRED": code = 5
        case "BINARY_NOT_FOUND", "UNSUPPORTED_ACTION", "PLUGIN_DISABLED": code = 7
        case "UNSAFE_REGISTRY": code = 8
        default: code = 2
        }
        return CLIFailure(exitCode: code, errorCode: error.code, message: error.message, details: .null)
    }
    if let error = error as? ManagedInstallationError {
        let code: Int32
        let errorCode: String
        switch error {
        case .versionConflict: code = 4; errorCode = "CONFLICT"
        case .unownedTarget, .ownershipMismatch, .modifiedTarget, .missingTarget, .busy, .corruptState, .recoveryRequired:
            code = 5; errorCode = "EXTERNAL_WRITE_CONFLICT"
        case .io: code = 8; errorCode = "FORBIDDEN"
        case .unsupportedPayload: code = 7; errorCode = "VALIDATION"
        default: code = 2; errorCode = "VALIDATION"
        }
        return CLIFailure(exitCode: code, errorCode: errorCode, message: error.localizedDescription, details: .null)
    }
    if let error = error as? SkillIntakeError { return .usage(error.localizedDescription) }
    if let error = error as? HubClientError { return mapClientError(error, deploy: false) }
    return nil
}
