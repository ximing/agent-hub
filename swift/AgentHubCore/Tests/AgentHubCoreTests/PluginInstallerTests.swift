import Darwin
import Foundation
import XCTest
@testable import AgentHubCore

final class PluginInstallerTests: XCTestCase, @unchecked Sendable {
    private func temporary() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("plugin-install-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }; return url
    }
    private func source(_ root: URL, version: String = "1", executable: String = "adapter.sh", policy: String = "metadataOnly") throws -> URL {
        let directory = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let manifest = PluginManifest(id: "example-skills", displayName: "Example skills", version: version, executable: executable,
            contentPolicy: policy, configSchema: [.init(key: "token", label: "Token", type: "secret")])
        try JSONEncoder().encode(manifest).write(to: directory.appendingPathComponent("provider.json"))
        let entry = directory.appendingPathComponent(executable)
        try Data("#!/bin/sh\necho executed > \"\(root.path)/unexpected-plugin-execution\"\n".utf8).write(to: entry)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: entry.path)
        return directory
    }
    private func mode(_ url: URL) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as! NSNumber).intValue & 0o777
    }
    func testPrepareIsReadOnlyAndCommitPersistsPrivateRegistryWithoutSecrets() async throws {
        let root = try temporary(), directory = root.appendingPathComponent("Plugins")
        let credentials = InMemoryCredentialStore(), registry = PluginRegistryStore(directory: directory, credentials: credentials)
        let installer = PluginInstaller(registry: registry, resolver: .init(home: root, systemDirectories: []), temporaryDirectory: root)
        let local = try source(root)
        let prepared = try await installer.prepareInstall(source: .localDirectory(url: local, developmentLink: false))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("unexpected-plugin-execution").path))
        XCTAssertTrue(prepared.requiresTrustReview)
        let record = try await installer.commitInstall(prepared: prepared)
        XCTAssertEqual(record.id, "example-skills")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("unexpected-plugin-execution").path))
        XCTAssertEqual(try mode(directory), 0o700)
        XCTAssertEqual(try mode(directory.appendingPathComponent("registry.json")), 0o600)
        XCTAssertEqual(try mode(directory.appendingPathComponent("example-skills/adapter.sh")), 0o700)
        let expected = try await registry.list(); XCTAssertEqual(expected, [record])
        try await registry.saveConfiguration(id: record.id, config: [:], secrets: ["token": "private-test-value"])
        let secrets = try await registry.secrets(id: record.id); XCTAssertEqual(secrets, ["token": "private-test-value"])
        XCTAssertFalse(try String(contentsOf: directory.appendingPathComponent("registry.json"), encoding: .utf8).contains("private-test-value"))
        do { try await registry.saveConfiguration(id: record.id, config: ["token": .string("misplaced")]); XCTFail() }
        catch let error as PluginError { XCTAssertEqual(error.code, "INVALID_CONFIG") }
        try await installer.removePlugin(id: record.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent(record.id).path))
        let remaining = try await registry.list(); XCTAssertEqual(remaining, [])
        // Reinstall uses the same Keychain key, proving removal erased secrets.
        let again = try await installer.prepareInstall(source: .localDirectory(url: local, developmentLink: false))
        _ = try await installer.commitInstall(prepared: again)
        let empty = try await registry.secrets(id: record.id); XCTAssertEqual(empty, [:])
    }
    func testUpdatesRequireFreshReviewAndPreserveExternallyModifiedPlugin() async throws {
        let root = try temporary(), registry = PluginRegistryStore(directory: root.appendingPathComponent("Plugins"), credentials: InMemoryCredentialStore())
        let installer = PluginInstaller(registry: registry, temporaryDirectory: root), local = try source(root)
        let first = try await installer.prepareInstall(source: .localDirectory(url: local, developmentLink: false))
        _ = try await installer.commitInstall(prepared: first)
        let none = try await installer.checkPluginUpdate(id: first.manifest.id); XCTAssertNil(none)
        _ = try source(root, version: "2", executable: "second.sh", policy: "hostedAllowed")
        let maybe = try await installer.checkPluginUpdate(id: first.manifest.id)
        let update = try XCTUnwrap(maybe)
        XCTAssertTrue(update.executableChanged); XCTAssertTrue(update.contentPolicyBroadened)
        let next = try await installer.applyPluginUpdate(prepared: update)
        XCTAssertEqual(next.manifest.version, "2")
        do { _ = try await installer.applyPluginUpdate(prepared: update); XCTFail() }
        catch let error as PluginError { XCTAssertEqual(error.code, "PLUGIN_CONFLICT") }
        let entry = registry.directory.appendingPathComponent("example-skills/second.sh")
        try Data("manually changed".utf8).write(to: entry)
        _ = try source(root, version: "3")
        let changed = try await installer.checkPluginUpdate(id: first.manifest.id)
        do { _ = try await installer.applyPluginUpdate(prepared: XCTUnwrap(changed)); XCTFail() }
        catch let error as PluginError { XCTAssertEqual(error.code, "MODIFIED_PLUGIN") }
        do { try await installer.removePlugin(id: first.manifest.id); XCTFail() }
        catch let error as PluginError { XCTAssertEqual(error.code, "MODIFIED_PLUGIN") }
        XCTAssertEqual(try String(contentsOf: entry, encoding: .utf8), "manually changed")
    }
    func testUnownedTargetLinksAndOversizedFilesAreRejected() async throws {
        let root = try temporary(), registry = PluginRegistryStore(directory: root.appendingPathComponent("Plugins"), credentials: InMemoryCredentialStore())
        let installer = PluginInstaller(registry: registry, temporaryDirectory: root), local = try source(root)
        let first = try await installer.prepareInstall(source: .localDirectory(url: local, developmentLink: false))
        let conflict = registry.directory.appendingPathComponent(first.manifest.id)
        try FileManager.default.createDirectory(at: conflict, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do { _ = try await installer.commitInstall(prepared: first); XCTFail() }
        catch let error as PluginError { XCTAssertEqual(error.code, "UNOWNED_PLUGIN") }
        try FileManager.default.createSymbolicLink(at: local.appendingPathComponent("escape"), withDestinationURL: root)
        do { _ = try await installer.prepareInstall(source: .localDirectory(url: local, developmentLink: false)); XCTFail() }
        catch let error as PluginError { XCTAssertEqual(error.code, "UNSAFE_PACKAGE") }
        try FileManager.default.removeItem(at: local.appendingPathComponent("escape"))
        try Data(repeating: 1, count: 2_097_153).write(to: local.appendingPathComponent("oversized"))
        do { _ = try await installer.prepareInstall(source: .localDirectory(url: local, developmentLink: false)); XCTFail() }
        catch let error as PluginError { XCTAssertEqual(error.code, "PACKAGE_LIMIT") }
    }
    func testExplicitDevelopmentLinkNeverModifiesSourceOnRemoval() async throws {
        let root = try temporary(), registry = PluginRegistryStore(directory: root.appendingPathComponent("Plugins"), credentials: InMemoryCredentialStore())
        let installer = PluginInstaller(registry: registry, temporaryDirectory: root), local = try source(root)
        let prepared = try await installer.prepareInstall(source: .localDirectory(url: local, developmentLink: true))
        let record = try await installer.commitInstall(prepared: prepared, mode: .developmentLink)
        XCTAssertEqual(record.developmentDirectory, local)
        XCTAssertFalse(FileManager.default.fileExists(atPath: registry.directory.appendingPathComponent(record.id).path))
        try await installer.removePlugin(id: record.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: local.appendingPathComponent("adapter.sh").path))
    }
    func testRegistryOSLockExcludesIndependentStoreInstances() async throws {
        let root = try temporary(), directory = root.appendingPathComponent("Plugins")
        let registry = PluginRegistryStore(directory: directory, credentials: InMemoryCredentialStore())
        let lock = try PluginRegistryFiles(directory: directory).lock(); defer { lock.release() }
        do { try await registry.setEnabled(id: "example-skills", enabled: false); XCTFail() }
        catch let error as ManagedInstallationError { XCTAssertEqual(error, .busy) }
    }
    func testHTTPSArchiveChecksDigestAndExtractsWithoutNetwork() async throws {
        let root = try temporary(), local = try source(root)
        let package = try pluginPackageFiles(root: local)
        let tar = try UstarArchive.encode(files: package.map { .init(path: "example/" + $0.key, bytes: $0.value.bytes, executable: $0.value.executable) })
        let archiveURL = root.appendingPathComponent("package.tar")
        try tar.write(to: archiveURL)
        let gzip = try await PluginProcess.execute(binary: URL(fileURLWithPath: "/usr/bin/gzip"), arguments: ["-c", archiveURL.path], directory: root,
            environment: ["PATH": "/usr/bin:/bin"], input: Data(), timeout: 5)
        let registry = PluginRegistryStore(directory: root.appendingPathComponent("Plugins"), credentials: InMemoryCredentialStore())
        let installer = PluginInstaller(registry: registry, transport: PluginArchiveTransport(data: gzip.stdout), temporaryDirectory: root)
        let source = PluginSourceSpec.archive(url: URL(string: "https://downloads.example/plugin.tgz")!, sha256: ContentDigest.bytes(gzip.stdout))
        let prepared = try await installer.prepareInstall(source: source)
        XCTAssertEqual(prepared.manifest.id, "example-skills")
        do { _ = try await installer.prepareInstall(source: .archive(url: URL(string: "https://downloads.example/plugin.tgz")!, sha256: String(repeating: "0", count: 64))); XCTFail() }
        catch let error as PluginError { XCTAssertEqual(error.code, "DIGEST_MISMATCH") }
    }
    func testHTTPSZipAndProviderDownloadManifestUseBoundedInjectedTransport() async throws {
        let root = try temporary(), local = try source(root), zip = root.appendingPathComponent("package.zip")
        let result = try await PluginProcess.execute(binary: URL(fileURLWithPath: "/usr/bin/zip"), arguments: ["-q", zip.path, "provider.json", "adapter.sh"], directory: local,
            environment: ["PATH": "/usr/bin:/bin"], input: Data(), timeout: 5)
        XCTAssertEqual(result.status, 0)
        let data = try Data(contentsOf: zip), digest = ContentDigest.bytes(data)
        let manifest = try JSONSerialization.data(withJSONObject: ["downloadUrl": "https://downloads.example/package.zip", "sha256": digest])
        let registry = PluginRegistryStore(directory: root.appendingPathComponent("Plugins"), credentials: InMemoryCredentialStore())
        let transport = PluginDownloadManifestTransport(manifest: manifest, archive: data)
        let installer = PluginInstaller(registry: registry, transport: transport, temporaryDirectory: root)
        let prepared = try await installer.prepareInstall(source: .manifest(url: URL(string: "https://downloads.example/provider.json")!))
        XCTAssertEqual(prepared.manifest.id, "example-skills")
        XCTAssertFalse(FileManager.default.fileExists(atPath: registry.directory.path))
        let installed = try await installer.commitInstall(prepared: prepared)
        XCTAssertEqual(installed.packageDigest, prepared.packageDigest)
    }
    func testInterruptedPluginPublicationRecoversRegistryUsingReviewedDirectoryIdentity() async throws {
        let root = try temporary(), local = try source(root)
        let registry = PluginRegistryStore(directory: root.appendingPathComponent("Plugins"), credentials: InMemoryCredentialStore())
        struct Crash: Error { }
        let interrupted = PluginInstaller(registry: registry, temporaryDirectory: root,
            hooks: PluginInstallerHooks(afterDirectoryCommit: { throw Crash() }))
        let prepared = try await interrupted.prepareInstall(source: .localDirectory(url: local, developmentLink: false))
        do { _ = try await interrupted.commitInstall(prepared: prepared); XCTFail() } catch is Crash { }
        let before = try await registry.list(); XCTAssertTrue(before.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: registry.directory.appendingPathComponent("plugin-pending.json").path))
        do { try await registry.setEnabled(id: prepared.manifest.id, enabled: false); XCTFail() }
        catch let error as PluginError { XCTAssertEqual(error.code, "PLUGIN_RECOVERY_REQUIRED") }
        let restarted = PluginInstaller(registry: registry, temporaryDirectory: root)
        try await restarted.recover()
        let after = try await registry.list(); XCTAssertEqual(after.first?.packageDigest, prepared.packageDigest)
        XCTAssertFalse(FileManager.default.fileExists(atPath: registry.directory.appendingPathComponent("plugin-pending.json").path))
    }
    func testPluginRemovalRecoversAfterCredentialStoreFailure() async throws {
        let root = try temporary(), local = try source(root), credentials = FailingPluginCredentialStore()
        let registry = PluginRegistryStore(directory: root.appendingPathComponent("Plugins"), credentials: credentials)
        let installer = PluginInstaller(registry: registry, temporaryDirectory: root)
        let prepared = try await installer.prepareInstall(source: .localDirectory(url: local, developmentLink: false))
        _ = try await installer.commitInstall(prepared: prepared)
        try await registry.saveConfiguration(id: prepared.manifest.id, config: [:], secrets: ["token": "private-test-value"])
        do { try await installer.removePlugin(id: prepared.manifest.id); XCTFail() }
        catch let error as CredentialStoreError { XCTAssertEqual(error, .locked) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: registry.directory.appendingPathComponent("plugin-removal.json").path))
        try await PluginInstaller(registry: registry, temporaryDirectory: root).recover()
        let after = try await registry.list(); XCTAssertTrue(after.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: registry.directory.appendingPathComponent("plugin-removal.json").path))
    }
}

private struct PluginArchiveTransport: BoundedHTTPTransport {
    let data: Data
    func read(_ request: URLRequest, budget: HTTPReadBudget) async throws -> BoundedHTTPResponse {
        XCTAssertLessThanOrEqual(data.count, budget.maxBytes)
        return BoundedHTTPResponse(data: data, response: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, receivedBytes: data.count)
    }
}
private struct PluginDownloadManifestTransport: BoundedHTTPTransport {
    let manifest: Data
    let archive: Data
    func read(_ request: URLRequest, budget: HTTPReadBudget) async throws -> BoundedHTTPResponse {
        let data = request.url!.lastPathComponent == "provider.json" ? manifest : archive
        XCTAssertLessThanOrEqual(data.count, budget.maxBytes)
        return BoundedHTTPResponse(data: data, response: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, receivedBytes: data.count)
    }
}
private actor FailingPluginCredentialStore: CredentialStore {
    var items: [CredentialKey: StoredCredential] = [:]
    var activeEpoch: UInt64 = 0
    var failNextRemoval = true
    func read(_ key: CredentialKey) -> StoredCredential? { items[key] }
    func activateEpoch(_ epoch: UInt64) { activeEpoch = max(activeEpoch, epoch) }
    func save(_ credential: StoredCredential, for key: CredentialKey, epoch: UInt64, expectedVersion: ExpectedCredentialVersion) -> CredentialMutationResult {
        guard epoch == activeEpoch, expectedVersion.matches(items[key]) else { return .superseded }
        items[key] = credential; return .applied
    }
    func remove(_ key: CredentialKey, epoch: UInt64, expectedVersion: ExpectedCredentialVersion) throws -> CredentialMutationResult {
        if failNextRemoval { failNextRemoval = false; throw CredentialStoreError.locked }
        guard epoch == activeEpoch, expectedVersion.matches(items[key]) else { return .superseded }
        items[key] = nil; return .applied
    }
}
