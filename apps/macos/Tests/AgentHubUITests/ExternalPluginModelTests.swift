import AgentHubCore
import Foundation
import Testing
@testable import AgentHubUI

private actor PluginCalls {
    var requests: [ExternalSkillSearchRequest] = []
    var configurations: [[String: PluginValue]] = []
    var secrets: [[String: String]] = []
    func search(_ request: ExternalSkillSearchRequest) -> ExternalSkillSearchResult {
        requests.append(request)
        return .init(page: request.page, pageSize: 20, total: 2, hasMore: request.page == 1,
                     items: [.init(externalId: "\(request.page)", slug: "sample-skill", name: "sample-skill", title: "Sample")])
    }
    func configure(_ values: [String: PluginValue], _ secretValues: [String: String]) {
        configurations.append(values); secrets.append(secretValues)
    }
}

private func temporaryPluginHome() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
private func sampleManifest() -> PluginManifest {
    .init(id: "example-skills", displayName: "Example", version: "1.0.0", executable: "adapter",
          configSchema: [.init(key: "environment", label: "Environment", type: "enum", options: ["prod", "test"], defaultValue: .string("prod")),
                         .init(key: "credential", label: "Credential", type: "secret")],
          filters: [.init(key: "verified", label: "Verified", type: "boolean", defaultValue: .bool(false))])
}
private func samplePackage(_ directory: URL) throws -> SkillPackageDraft {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try "---\nname: sample-skill\ndescription: A sample skill\n---\n# Sample\n".write(to: directory.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
    return try LiveSkillPackageImporter().readLocalDirectory(url: directory)
}

@MainActor struct ExternalPluginModelTests {
    @Test func trustCancellationDoesNotInstallAndSecretsStaySeparate() async throws {
        let home = try temporaryPluginHome(); defer { try? FileManager.default.removeItem(at: home) }
        let source = home.appendingPathComponent("source"); try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try JSONEncoder().encode(sampleManifest()).write(to: source.appendingPathComponent("provider.json"))
        try "#!/bin/sh\nexit 0\n".write(to: source.appendingPathComponent("adapter"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: source.appendingPathComponent("adapter").path)
        let registry = PluginRegistryStore(directory: home.appendingPathComponent("registry"), credentials: InMemoryCredentialStore())
        var services = PluginManagementServices(registry: registry, installer: PluginInstaller(registry: registry))
        let calls = PluginCalls()
        services.configure = { _, config, secrets in await calls.configure(config, secrets) }
        let model = PluginManagementModel(services: services)
        await model.prepare(directory: source)
        #expect(model.pendingTrust?.manifest.id == "example-skills")
        #expect(try await registry.list().isEmpty)
        model.cancelTrust()
        #expect(model.pendingTrust == nil)
        #expect(try await registry.list().isEmpty)
        await model.prepare(directory: source); await model.acceptTrust()
        #expect(model.plugins.count == 1)
        #expect(model.configuration["environment"] == .string("prod"))
        model.secrets["credential"] = "sample-private-value"
        await model.saveConfiguration()
        #expect(model.secrets.isEmpty)
        #expect(await calls.configurations.first?["credential"] == nil)
        #expect(await calls.secrets.first?["credential"] == "sample-private-value")
        await model.setEnabled("example-skills", false)
        #expect(model.searchablePlugins.isEmpty)
    }

    @Test func searchPassesDynamicFiltersAndPages() async throws {
        let calls = PluginCalls()
        let model = ExternalSourceBrowserModel(manifest: sampleManifest(), services: .init(search: { await calls.search($0) }, fetch: { _ in throw CancellationError() }))
        model.query = "sample"; model.filters["verified"] = .bool(true)
        await model.search(); await model.search(nextPage: true)
        #expect(model.items.map(\.id) == ["1", "2"])
        #expect(!model.hasMore)
        #expect(await calls.requests.first?.filters["verified"] == .bool(true))
        #expect(await calls.requests.last?.page == 2)
    }

    @Test func previewCleanupAndSignedOutInstallationProtectUserChanges() async throws {
        let home = try temporaryPluginHome(); defer { try? FileManager.default.removeItem(at: home) }
        let source = home.appendingPathComponent("source")
        let package = try samplePackage(source)
        let preview = ExternalSkillPreview(summary: .init(externalId: "1", slug: "sample-skill", name: "sample-skill", title: "Sample"),
            package: package, directory: source, cleanup: { try? FileManager.default.removeItem(at: source) })
        let installer = LocalExternalSkillInstaller(stateDirectory: home.appendingPathComponent("state"))
        let model = ExternalInstallationCoordinator(services: .init(installer: installer, store: .init(directory: installer.stateDirectory)))
        let authorization = try ManagedInstallationAuthorization(home: home, product: .claude)
        let record = try #require(await model.install(preview: preview, pluginID: "example-skills", authorization: authorization))
        #expect(record.identity == .localOnly)
        #expect(model.records.count == 1)
        #expect(model.integrity[record.id] == .intact)
        try "user edit".write(to: record.installedURL.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        #expect(await model.install(preview: preview, pluginID: "example-skills", authorization: authorization, existing: record) == nil)
        await model.uninstall(record)
        #expect(model.failure != nil)
        #expect(try String(contentsOf: record.installedURL.appendingPathComponent("SKILL.md"), encoding: .utf8) == "user edit")
        preview.cleanup(); preview.cleanup()
        #expect(!FileManager.default.fileExists(atPath: source.path))
    }

    @Test func closedBrowserDiscardsLateFetchAndCleansPreview() async throws {
        let home = try temporaryPluginHome(); defer { try? FileManager.default.removeItem(at: home) }
        let source = home.appendingPathComponent("source"); let package = try samplePackage(source)
        let summary = ExternalSkillSummary(externalId: "1", slug: "sample-skill", name: "sample-skill", title: "Sample")
        let model = ExternalSourceBrowserModel(manifest: sampleManifest(), services: .init(search: { _ in .init(page: 1, pageSize: 20, total: 0, hasMore: false, items: []) }, fetch: { summary in
            try await Task.sleep(for: .milliseconds(20))
            return ExternalSkillPreview(summary: summary, package: package, directory: source, cleanup: { try? FileManager.default.removeItem(at: source) })
        }))
        let selection = Task { await model.select(summary) }
        await Task.yield(); model.close(); await selection.value
        #expect(model.preview == nil)
        #expect(!FileManager.default.fileExists(atPath: source.path))
    }
}
