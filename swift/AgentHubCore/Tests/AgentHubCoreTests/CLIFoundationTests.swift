import Foundation
import XCTest
@testable import AgentHubCore

final class CLIFoundationTests: XCTestCase {
    func testStatePathsStayUnderTheInjectedHome() {
        let home = URL(fileURLWithPath: "/Users/fixture", isDirectory: true)
        let paths = StatePaths(home: home)
        XCTAssertEqual(paths.deviceLedgerDirectory.path, home.appendingPathComponent("Library/Application Support/AgentHub").path)
        XCTAssertEqual(paths.projectMappingDirectory.path, paths.deviceLedgerDirectory.path)
        XCTAssertEqual(paths.managedInstallationsDirectory.path, paths.applicationSupport.appendingPathComponent("managed-installations").path)
        XCTAssertEqual(paths.pluginRegistryDirectory.path, paths.applicationSupport.appendingPathComponent("Plugins").path)
        XCTAssertEqual(paths.cliConfigurationFile.path, paths.applicationSupport.appendingPathComponent("cli/config.json").path)
        XCTAssertEqual(paths.accountSelectionFile.path, paths.applicationSupport.appendingPathComponent("cli/accounts.json").path)
        XCTAssertEqual(paths.debugSandboxDirectory.path, paths.applicationSupport.appendingPathComponent("debug-sandbox").path)
        XCTAssertEqual(paths.checkoutHome.path, home.path)
        XCTAssertEqual(StatePaths.directoryMode, 0o700)
        XCTAssertEqual(StatePaths.fileMode, 0o600)
        XCTAssertEqual(StatePaths.cliConfigurationSchemaVersion, 1)

        let override = URL(fileURLWithPath: "/Users/fixture-state", isDirectory: true)
        let moved = StatePaths(home: home, deploymentStateOverride: override)
        XCTAssertEqual(moved.managedInstallationsDirectory.path, override.path)
        XCTAssertEqual(moved.deviceLedgerDirectory.path, paths.deviceLedgerDirectory.path)
        XCTAssertEqual(moved.pluginRegistryDirectory.path, paths.pluginRegistryDirectory.path)
        XCTAssertEqual(moved.cliConfigurationFile.path, paths.cliConfigurationFile.path)
        XCTAssertEqual(moved.checkoutHome.path, home.path)
    }

    func testContainsUsesThePathPrefixWithoutResolvingDots() {
        let home = URL(fileURLWithPath: "/Users/fixture", isDirectory: true)
        let paths = StatePaths(home: home)
        XCTAssertTrue(paths.contains(home))
        XCTAssertTrue(paths.contains(home.appendingPathComponent("Library")))
        XCTAssertFalse(paths.contains(URL(fileURLWithPath: "/Users/fixture-extra/file")))
        let raw = URL(string: "file:///Users/fixture/../other")!
        XCTAssertEqual(raw.path, "/Users/fixture/../other")
        XCTAssertTrue(paths.contains(raw))
    }

    func testResolvingUsesHomeAndIgnoresAnEmptyVariable() {
        let paths = StatePaths.resolving(environment: ["HOME": "/Users/from-env"])
        XCTAssertEqual(paths.home.path, "/Users/from-env")
        let empty = StatePaths.resolving(environment: ["HOME": ""])
        XCTAssertEqual(empty.home.path, FileManager.default.homeDirectoryForCurrentUser.path)
    }

    func testCLIKeychainNamespacesDoNotShareTheAppLogin() {
        XCTAssertFalse(CLIKeychainNamespace.sharesHubLoginWithApp)
        XCTAssertEqual(CLIKeychainNamespace.plugins, "com.agenthub.plugins")
        XCTAssertEqual(CLIKeychainNamespace.appGitHubService(bundleIdentifier: "com.ximing.agenthub"), "com.ximing.agenthub.github-token")
        let names = [
            CLIKeychainNamespace.hub, CLIKeychainNamespace.github, CLIKeychainNamespace.plugins,
            CLIKeychainNamespace.appRelease, CLIKeychainNamespace.appDebug,
            CLIKeychainNamespace.appGitHubService(bundleIdentifier: CLIKeychainNamespace.appRelease),
            CLIKeychainNamespace.appGitHubService(bundleIdentifier: CLIKeychainNamespace.appDebug),
        ]
        XCTAssertEqual(Set(names).count, names.count)
    }

    func testIdentityPrefersExplicitTokenAndIsolatesServiceAndAccount() async throws {
        let store = InMemoryCredentialStore()
        let identity = StoreBackedIdentity(credentials: store)
        let service = try XCTUnwrap(URL(string: "https://example.test/api"))
        let otherService = try XCTUnwrap(URL(string: "https://other.test/api"))
        let key = try CredentialKey(serviceURL: service, accountID: "account-a")
        let saved = await store.save(StoredCredential(token: "stored-token"), for: key, epoch: 0, expectedVersion: .absent)
        XCTAssertEqual(saved, .applied)

        let explicit = try await identity.resolve(serviceURL: service, explicitToken: "explicit-token", accountID: "account-a", deviceID: "device")
        XCTAssertEqual(explicit.origin, .explicit)
        XCTAssertEqual(explicit.bearerToken, "explicit-token")

        let persisted = try await identity.resolve(serviceURL: service, explicitToken: nil, accountID: "account-a", deviceID: "device")
        XCTAssertEqual(persisted.origin, .persisted)
        XCTAssertEqual(persisted.bearerToken, "stored-token")

        let slashed = try XCTUnwrap(URL(string: "https://example.test/api/"))
        let shared = try await identity.resolve(serviceURL: slashed, explicitToken: nil, accountID: "account-a", deviceID: nil)
        XCTAssertEqual(shared.bearerToken, "stored-token")

        let otherAccount = try await identity.resolve(serviceURL: service, explicitToken: nil, accountID: "account-b", deviceID: nil)
        XCTAssertEqual(otherAccount.origin, .absent)
        XCTAssertNil(otherAccount.bearerToken)
        let otherHost = try await identity.resolve(serviceURL: otherService, explicitToken: nil, accountID: "account-a", deviceID: nil)
        XCTAssertEqual(otherHost.origin, .absent)
        XCTAssertNil(otherHost.bearerToken)
        let missingAccount = try await identity.resolve(serviceURL: service, explicitToken: " ", accountID: nil, deviceID: nil)
        XCTAssertEqual(missingAccount.origin, .explicit)
        let noToken = try await identity.resolve(serviceURL: service, explicitToken: "", accountID: nil, deviceID: nil)
        XCTAssertEqual(noToken.origin, .absent)
        XCTAssertNil(noToken.bearerToken)
    }

    func testUnconfiguredStoreDoesNotReportASavedCredential() async throws {
        let store = UnconfiguredCredentialStore()
        let key = try CredentialKey(serviceURL: try XCTUnwrap(URL(string: "https://example.test")), accountID: "account-a")
        let read = try await store.read(key)
        XCTAssertNil(read)
        do {
            let result = try await store.save(StoredCredential(token: "not-saved"), for: key, epoch: 0, expectedVersion: .absent)
            XCTFail("save returned \(result)")
        } catch let error as CredentialStoreError {
            guard case .unavailable = error else {
                XCTFail("unexpected \(error)")
                return
            }
        }
    }

    func testConfigurationCodecRejectsSecretsAndNormalizesTheService() throws {
        let secret = "super-secret-token"
        XCTAssertThrowsError(try CLIConfigurationCodec.decode(Data(#"{"schemaVersion":1,"token":"\#(secret)"}"#.utf8))) { error in
            XCTAssertEqual(error as? CLIConfigurationError, .secretField)
            XCTAssertFalse(String(describing: error).contains(secret))
        }
        let password = "pw-value"
        XCTAssertThrowsError(try CLIConfigurationCodec.decode(Data(#"{"schemaVersion":1,"note":{"password":"\#(password)"}}"#.utf8))) { error in
            XCTAssertEqual(error as? CLIConfigurationError, .secretField)
            XCTAssertFalse(String(describing: error).contains(password))
        }
        XCTAssertThrowsError(try CLIConfigurationCodec.decode(Data(#"{"schemaVersion":true}"#.utf8))) { error in
            XCTAssertEqual(error as? CLIConfigurationError, .corrupt)
        }
        XCTAssertThrowsError(try CLIConfigurationCodec.decode(Data(#"{"schemaVersion":2}"#.utf8))) { error in
            XCTAssertEqual(error as? CLIConfigurationError, .unknownSchema(2))
        }
        XCTAssertThrowsError(try CLIConfigurationCodec.decode(Data(#"{"schemaVersion":1,"extra":"value"}"#.utf8))) { error in
            XCTAssertEqual(error as? CLIConfigurationError, .unknownField("extra"))
        }
        let encoded = try CLIConfigurationCodec.encode(CLIConfiguration(serviceURL: "HTTP://Example.com:80/path/"))
        let decoded = try CLIConfigurationCodec.decode(encoded)
        XCTAssertEqual(decoded.schemaVersion, 1)
        XCTAssertEqual(decoded.serviceURL, "http://example.com/path")
    }

    func testConfigurationFileRefusesSymlinksAndLoosePermissions() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("agent-hub-cli-config-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("config.json")
        let body = try CLIConfigurationCodec.encode(CLIConfiguration(serviceURL: "https://config.test"))
        try body.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: file.path)
        let loaded = try CLIConfigurationStore.load(from: file)
        XCTAssertEqual(loaded?.serviceURL, "https://config.test")

        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: file.path)
        XCTAssertThrowsError(try CLIConfigurationStore.load(from: file)) { error in
            XCTAssertEqual(error as? CLIConfigurationError, .unsafePermissions)
        }

        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: file.path)
        let link = root.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertThrowsError(try CLIConfigurationStore.load(from: link)) { error in
            XCTAssertEqual(error as? CLIConfigurationError, .unsafeLocation)
        }
        XCTAssertNil(try CLIConfigurationStore.load(from: root.appendingPathComponent("missing.json")))

        let huge = root.appendingPathComponent("huge.json")
        try Data(repeating: 0x20, count: 65_537).write(to: huge)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: huge.path)
        XCTAssertThrowsError(try CLIConfigurationStore.load(from: huge)) { error in
            XCTAssertEqual(error as? CLIConfigurationError, .corrupt)
        }
    }

    func testServiceURLPrecedence() throws {
        XCTAssertEqual(try ServiceURLPrecedence.resolve(flag: "https://flag.test", environment: "https://env.test", configuration: "https://cfg.test").host, "flag.test")
        XCTAssertEqual(try ServiceURLPrecedence.resolve(flag: nil, environment: "https://env.test", configuration: "https://cfg.test").host, "env.test")
        XCTAssertEqual(try ServiceURLPrecedence.resolve(flag: nil, environment: nil, configuration: "https://cfg.test").host, "cfg.test")
        XCTAssertEqual(try ServiceURLPrecedence.resolve(flag: nil, environment: nil, configuration: nil).absoluteString, ServiceURLPrecedence.fallback)
        XCTAssertThrowsError(try ServiceURLPrecedence.resolve(flag: "file:///tmp/not-http", environment: nil, configuration: nil))
    }

    func testBatchAndPartialResults() {
        let pending = OperationBatchResult(items: [OperationItemResult(target: "a", status: .pending, exitCode: 0)])
        XCTAssertFalse(pending.succeeded)
        XCTAssertEqual(pending.exitCode, ProcessExitCode.validation)
        let empty = OperationBatchResult(items: [])
        XCTAssertFalse(empty.succeeded)
        XCTAssertEqual(empty.exitCode, ProcessExitCode.validation)
        let finished = OperationBatchResult(items: [
            OperationItemResult(target: "a", status: .completed, exitCode: 0),
            OperationItemResult(target: "b", status: .skipped, exitCode: 0),
        ])
        XCTAssertTrue(finished.succeeded)
        XCTAssertEqual(finished.exitCode, ProcessExitCode.success)
        XCTAssertEqual(finished.completed, 1)
        XCTAssertEqual(finished.skipped, 1)
        let failed = OperationBatchResult(items: [OperationItemResult(target: "a", status: .failed, exitCode: 0)])
        XCTAssertFalse(failed.succeeded)
        XCTAssertEqual(failed.exitCode, ProcessExitCode.validation)
        let mixed = OperationBatchResult(items: [
            OperationItemResult(target: "a", status: .failed, exitCode: ProcessExitCode.network),
            OperationItemResult(target: "b", status: .failed, exitCode: ProcessExitCode.validation),
        ])
        XCTAssertEqual(mixed.exitCode, ProcessExitCode.network)

        let partial = PartialCompletion(installed: true, receipt: .pending, metadata: .recorded)
        XCTAssertTrue(partial.recordsLocalSuccess)
        XCTAssertFalse(PartialCompletion(installed: false, receipt: .recorded, metadata: .recorded).recordsLocalSuccess)

        XCTAssertEqual(ProcessExitCode.forServerCode("RECOVERY_REQUIRED", fallback: 2), ProcessExitCode.localConflict)
        XCTAssertEqual(ProcessExitCode.forServerCode("FORBIDDEN", fallback: 2), ProcessExitCode.forbidden)
        XCTAssertEqual(ProcessExitCode.forServerCode("NOT_MAPPED", fallback: 6), 6)
    }
}
