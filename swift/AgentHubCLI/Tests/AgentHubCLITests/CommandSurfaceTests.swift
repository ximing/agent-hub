import AgentHubCore
import Foundation
import XCTest
@testable import AgentHubCLICore

final class CommandSurfaceTests: XCTestCase {
    func testNormalizeKeepsRepeatedAgentsVariablesAndBooleanFlags() throws {
        let normalized = try CLICompatibilityAdapter.normalize([
            "sources", "install", "--agent", "claude", "--agent", "codex",
            "--var", "A=1", "--var", "B=2", "--persist", "--display-name", "Ada",
        ])
        XCTAssertEqual(normalized.arguments, [
            "sources", "install", "--agent", "claude", "--agent", "codex",
            "--var", "A=1", "--var", "B=2", "--persist", "--display-name", "Ada",
        ])
        XCTAssertTrue(normalized.valueNames.isSuperset(of: ["agent", "var", "display-name"]))
        XCTAssertFalse(normalized.valueNames.contains("persist"))

        let kept = try CLICompatibilityAdapter.normalize(["assets", "search", "--include-deleted", "--q", "hello"])
        XCTAssertTrue(kept.arguments.contains("--q"))
        XCTAssertTrue(kept.arguments.contains("hello"))
        XCTAssertFalse(kept.valueNames.contains("include-deleted"))

        XCTAssertThrowsError(try CLICompatibilityAdapter.normalize(["assets", "search", "--persist=true"])) { error in
            let failure = error as? CLIFailure
            XCTAssertEqual(failure?.exitCode, 2)
            XCTAssertEqual(failure?.errorCode, "VALIDATION")
        }
    }

    func testSensitiveFlagsAreRejectedWithoutEchoingTheValue() async throws {
        try await assertSecretRejected(["assets", "search", "--github-token", "gh-token-fixture"], secret: "gh-token-fixture")
        try await assertSecretRejected(["assets", "search", "--github-token=gh-token-fixture"], secret: "gh-token-fixture")
        try await assertSecretRejected(["assets", "search", "--code", "callback-secret-value"], secret: "callback-secret-value")
        try await assertSecretRejected(["assets", "search", "--oidc-code", "callback-secret-value"], secret: "callback-secret-value")
        XCTAssertThrowsError(try CLICompatibilityAdapter.normalize(["auth", "login", "--password", "secret-value"])) { error in
            let failure = error as? CLIFailure
            XCTAssertEqual(failure?.message, "do not pass a password flag; set AGENT_HUB_PASSWORD in the environment")
            XCTAssertFalse(failure?.message.contains("secret-value") ?? true)
        }
    }

    func testRequestIDRecoveryStaysOnTheFrozenLegacySet() {
        XCTAssertEqual(
            CLICompatibilityAdapter.failureRequestId(arguments: ["assets", "search", "--agent", "claude", "--request-id", "kept"], environment: [:]),
            "cli"
        )
        XCTAssertEqual(
            CLICompatibilityAdapter.failureRequestId(arguments: ["assets", "search", "--persist", "--request-id", "kept"], environment: [:]),
            "kept"
        )
    }

    func testSingleAgentCommandsRejectARepeatedAgent() throws {
        let repeated = try parseInvocation(arguments: [
            "sources", "install", "example.plugin", "ext-1", "--agent", "claude", "--agent", "codex", "--scope", "global",
        ], environment: [:])
        let install = try XCTUnwrap(repeated.command as? SourceInstallCommand)
        XCTAssertEqual(install.agent, ["claude", "codex"])

        XCTAssertThrowsError(try parseInvocation(arguments: [
            "installations", "adopt", "--asset-id", "22222222-2222-4222-8222-222222222222",
            "--agent", "claude", "--agent", "codex", "--configuration-root", "/tmp/agents",
        ], environment: [:])) { error in
            let failure = error as? CLIFailure
            XCTAssertEqual(failure?.exitCode, 2)
            XCTAssertEqual(failure?.errorCode, "VALIDATION")
            XCTAssertEqual(failure?.message, "duplicate --agent")
        }
    }

    func testUnimplementedFlagsAndCommandsStayOutOfHelp() async throws {
        let help = await AgentHubCLI.run(arguments: ["--help"], environment: [:])
        XCTAssertEqual(help.code, 0)
        XCTAssertTrue(help.stdout.contains("oidc-login"))
        XCTAssertTrue(help.stdout.contains("临时浏览器认证会话"))
        XCTAssertTrue(help.stdout.contains("不依赖共享浏览器 cookie"))
        XCTAssertTrue(help.stdout.contains("可能要求重新登录"))
        let oidcHelp = await AgentHubCLI.run(arguments: ["auth", "oidc-login", "--help"], environment: [:])
        XCTAssertEqual(oidcHelp.code, 0)
        XCTAssertTrue(oidcHelp.stdout.contains("临时浏览器认证会话"))
        XCTAssertTrue(oidcHelp.stdout.contains("不依赖共享浏览器 cookie"))
        XCTAssertTrue(oidcHelp.stdout.contains("可能需要重新登录"))
        XCTAssertTrue(help.stdout.contains("--persist"))
        XCTAssertTrue(help.stdout.contains("devices list"))
        XCTAssertTrue(help.stdout.contains("config get"))
        XCTAssertEqual(RootCommand.configuration.subcommands.count, 19)
        XCTAssertEqual(AuthCommand.configuration.subcommands.count, 8)
        XCTAssertEqual(CLICommandExtensions.root.count, 11)
        XCTAssertEqual(CLICommandExtensions.auth.count, 7)
        XCTAssertTrue(CLICommandExtensions.assets.isEmpty)
        XCTAssertEqual(CLICommandExtensions.bindings.count, 6)
        XCTAssertEqual(CLICommandExtensions.devices.count, 3)
        XCTAssertTrue(help.stdout.contains("projects map"))
        XCTAssertTrue(help.stdout.contains("inventory scan"))
        XCTAssertTrue(help.stdout.contains("bindings subscribe"))
        XCTAssertTrue(help.stdout.contains("profile-put"))
        XCTAssertEqual(CLICommandExtensions.imports.count, 2)
        XCTAssertEqual(CLICommandExtensions.installations.count, 8)
        XCTAssertTrue(CLICommandExtensions.plugins.isEmpty)
        XCTAssertTrue(CLICommandExtensions.sources.isEmpty)
        XCTAssertTrue(help.stdout.contains("revisions create"))
        XCTAssertTrue(help.stdout.contains("github token-set"))
        XCTAssertTrue(help.stdout.contains("sync run"))
        XCTAssertTrue(help.stdout.contains("jobs get"))
        XCTAssertTrue(help.stdout.contains("jobs wait"))
        XCTAssertTrue(help.stdout.contains("activity show"))
        XCTAssertTrue(help.stdout.contains("正式 hosted 安装不在这里删除"))
        XCTAssertTrue(help.stdout.contains("不安装后台服务"))
        XCTAssertTrue(help.stdout.contains("不带 --persist 时仍打印短期会话令牌"))
        XCTAssertTrue(help.stdout.contains("JSON 信封仍是 ok 为 true，进程退出码为 5"))
        XCTAssertFalse(help.stdout.contains("launchd"))

        let version = await AgentHubCLI.run(arguments: ["--version"], environment: [:])
        XCTAssertEqual(version.code, 0)
        XCTAssertTrue(version.stdout.hasPrefix("agent-hub "))
    }

    func testRepeatedInstallDoesNotLookSuccessful() async {
        let result = await AgentHubCLI.run(arguments: [
            "sources", "install", "example-plugin", "ext-1", "--agent", "claude", "--agent", "codex", "--scope", "global",
        ], environment: [:])
        XCTAssertEqual(result.code, 2)
        XCTAssertFalse(result.stdout.contains("\"ok\" : true"))
        XCTAssertFalse(result.stdout.contains("\"installed\" : true"))
        XCTAssertTrue(result.stderr.contains("plugin is not installed") || result.stdout.contains("plugin is not installed"))
    }

    func testIsolatedRuntimeOwnsPathsCredentialsAndTheClientFactory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("agent-hub-cli-runtime-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let decoy = root.appendingPathComponent("decoy", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: decoy, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let configDir = StatePaths(home: home).cliConfigurationDirectory
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true, attributes: [.posixPermissions: NSNumber(value: 0o700)])
        let configFile = StatePaths(home: home).cliConfigurationFile
        try CLIConfigurationCodec.encode(CLIConfiguration(serviceURL: "https://should-not-apply.test")).write(to: configFile)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: configFile.path)

        let store = InMemoryCredentialStore()
        let service = try XCTUnwrap(URL(string: "https://hub.example"))
        let key = try CredentialKey(serviceURL: service, accountID: "acct")
        let saved = await store.save(StoredCredential(token: "stored-token"), for: key, epoch: 0, expectedVersion: .absent)
        XCTAssertEqual(saved, .applied)
        let sink = CollectingProgressSink()
        let runtime = CLIRuntime.isolated(home: home, credentials: store, progress: sink)
        let pluginKey = try CredentialKey(serviceURL: try XCTUnwrap(URL(string: "https://plugins.example")), accountID: "plugin")
        let pluginSaved = try await runtime.pluginCredentials().save(StoredCredential(token: "plugin-secret"), for: pluginKey, epoch: 0, expectedVersion: .absent)
        XCTAssertEqual(pluginSaved, .applied)
        let pluginRead = await store.read(pluginKey)
        XCTAssertEqual(pluginRead?.token, "plugin-secret")

        let storedClient = try await runtime.hubClient(serviceURL: service, explicitToken: nil, accountID: "acct", deviceID: nil, session: URLSession(configuration: .ephemeral))
        XCTAssertEqual(storedClient.bearerToken, "stored-token")
        let explicitClient = try await runtime.hubClient(serviceURL: service, explicitToken: "explicit-token", accountID: "acct", deviceID: "dev", session: URLSession(configuration: .ephemeral))
        XCTAssertEqual(explicitClient.bearerToken, "explicit-token")
        XCTAssertTrue(sink.snapshot().isEmpty)

        // The parser records flag/environment/default only. AgentHubCLI.run applies CLI config when both are absent.
        let parsed = try parseInvocation(arguments: ["assets", "search"], environment: [:], runtime: runtime)
        XCTAssertEqual(parsed.baseURL.absoluteString, "http://127.0.0.1:3040")

        var listed = try parseInvocation(arguments: ["plugins", "list"], environment: ["HOME": decoy.path], runtime: runtime)
        listed.environment = ["HOME": decoy.path]
        let context = PluginCLIContext.live(listed)
        XCTAssertEqual(context.home.path, home.path)
        XCTAssertEqual(context.registry.directory.path, runtime.paths.pluginRegistryDirectory.path)
        XCTAssertEqual(context.installationDirectory.path, runtime.paths.managedInstallationsDirectory.path)
        XCTAssertFalse(context.home.path.hasPrefix(decoy.path))
        XCTAssertFalse(context.registry.directory.path.hasPrefix(decoy.path))

        let stateFlag = root.appendingPathComponent("state-flag").path
        var overridden = try parseInvocation(arguments: ["plugins", "list", "--state-directory", stateFlag], environment: ["HOME": decoy.path], runtime: runtime)
        overridden.environment = ["HOME": decoy.path]
        let flagged = PluginCLIContext.live(overridden)
        XCTAssertEqual(flagged.installationDirectory.path, URL(fileURLWithPath: stateFlag, isDirectory: true).path)
        XCTAssertEqual(flagged.registry.directory.path, runtime.paths.pluginRegistryDirectory.path)
        XCTAssertEqual(flagged.home.path, home.path)

        var plain = try parseInvocation(arguments: ["plugins", "list"], environment: ["HOME": home.path])
        plain.environment = ["HOME": home.path]
        XCTAssertNil(plain.runtime)
        let fromHome = PluginCLIContext.live(plain)
        XCTAssertEqual(fromHome.home.path, home.path)
        XCTAssertEqual(fromHome.registry.directory.path, StatePaths(home: home).pluginRegistryDirectory.path)

        let keychain = RecordingKeychain()
        let live = CLIRuntime.live(environment: ["HOME": home.path], hubSecurity: keychain)
        let absent = try await live.identity.resolve(serviceURL: service, explicitToken: nil, accountID: "acct", deviceID: nil)
        XCTAssertEqual(absent.origin, .absent)
        XCTAssertNil(absent.bearerToken)
        let serviceName = try XCTUnwrap(keychain.services.first)
        XCTAssertTrue(serviceName.hasPrefix(CLIKeychainNamespace.hub + ".gui.pat."))
        XCTAssertFalse(serviceName.hasPrefix(CLIKeychainNamespace.appRelease + ".gui.pat."))
        XCTAssertFalse(serviceName.contains(CLIKeychainNamespace.appDebug))
    }

    func testExitCodesDelegateToTheSharedMapping() {
        XCTAssertEqual(processExitCode(forServerCode: "VALIDATION", fallback: 7), 2)
        XCTAssertEqual(processExitCode(forServerCode: "NOT_FOUND", fallback: 7), 2)
        XCTAssertEqual(processExitCode(forServerCode: "UNAUTHENTICATED", fallback: 7), 3)
        XCTAssertEqual(processExitCode(forServerCode: "IDEMPOTENCY_REPLAY", fallback: 7), 4)
        XCTAssertEqual(processExitCode(forServerCode: "RECOVERY_REQUIRED", fallback: 7), 5)
        XCTAssertEqual(processExitCode(forServerCode: "PENDING_COMPILATION", fallback: 2), 7)
        XCTAssertEqual(processExitCode(forServerCode: "FORBIDDEN", fallback: 2), 8)
        XCTAssertEqual(processExitCode(forServerCode: "NETWORK", fallback: 6), 6)
    }

    final class RecordingKeychain: KeychainItemAPI, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    var services: [String] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func lookup(_ query: [String: Any]) -> (OSStatus, [KeychainLookupItem]) {
        lock.lock()
        if let service = query[kSecAttrService as String] as? String { recorded.append(service) }
        lock.unlock()
        return (errSecItemNotFound, [])
    }

    func add(_ attributes: [String: Any]) -> OSStatus { errSecUnimplemented }
    func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus { errSecUnimplemented }
    func delete(_ query: [String: Any]) -> OSStatus { errSecUnimplemented }
}

private func assertSecretRejected(_ arguments: [String], secret: String) async throws {
        XCTAssertThrowsError(try CLICompatibilityAdapter.normalize(arguments)) { error in
            let failure = error as? CLIFailure
            XCTAssertEqual(failure?.exitCode, 2)
            XCTAssertFalse(failure?.message.contains(secret) ?? true)
        }
        let result = await AgentHubCLI.run(arguments: arguments, environment: [:])
        XCTAssertEqual(result.code, 2)
        XCTAssertFalse(result.stdout.contains(secret))
        XCTAssertFalse(result.stderr.contains(secret))
    }
}
