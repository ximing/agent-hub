import AgentHubCore
import AgentHubContract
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

private struct FakeUpdatesProvider: SkillSourceProvider {
    func healthcheck() async throws -> PluginHealthcheckResult { .init(status: "ok", message: "Connected") }
    func search(_ request: ExternalSkillSearchRequest) async throws -> ExternalSkillSearchResult { .init(page: request.page, pageSize: 20, total: 0, hasMore: false, items: []) }
    func fetch(_ request: ExternalSkillFetchRequest) async throws -> ExternalSkillFetchResult { throw CancellationError() }
    func checkUpdates(_ items: [ExternalSkillUpdateItem]) async throws -> [ExternalSkillUpdate] { items.map { .init(externalId: $0.externalId, latestVersion: "2", hasUpdate: true) } }
}

private final class InstallGate: @unchecked Sendable {
    var blockCursor = true
}

private actor CheckoutFetchGate {
    private var started = false
    private var releaseContinuation: CheckedContinuation<Void, Never>?
    func pause() async {
        started = true
        await withCheckedContinuation { releaseContinuation = $0 }
    }
    func waitUntilStarted() async {
        while !started { await Task.yield() }
    }
    func release() { releaseContinuation?.resume(); releaseContinuation = nil }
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

private func cloudReferenceAsset(_ reference: ExternalReference, slug: String = "sample-skill") throws -> Asset {
    let referenceObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(reference))
    let object: [String: Any] = ["id": "22222222-2222-4222-8222-222222222222", "kind": "skill", "slug": slug,
        "title": "Sample", "description": NSNull(), "tags": [], "favorite": false, "headRevisionId": NSNull(),
        "source": NSNull(), "createdAt": "2026-11-22T12:00:00.000Z", "updatedAt": "2026-11-22T12:00:00.000Z",
        "storageMode": "externalReference", "externalReference": referenceObject]
    return try JSONDecoder().decode(Asset.self, from: JSONSerialization.data(withJSONObject: object))
}

@MainActor struct ExternalPluginModelTests {
    @Test(arguments: [true, false]) func checkoutFetchUsesCurrentInstallations(removeLastInstallation: Bool) async throws {
        let home = try temporaryPluginHome(); defer { try? FileManager.default.removeItem(at: home) }
        let source = home.appendingPathComponent("source"); let package = try samplePackage(source)
        let summary = ExternalSkillSummary(externalId: "1", slug: "sample-skill", name: "sample-skill", title: "Sample")
        let preview = ExternalSkillPreview(summary: summary, package: package, directory: source)
        let store = ManagedInstallationStore(directory: home.appendingPathComponent("state"))
        let gate = CheckoutFetchGate()
        var services = ExternalInstallationServices(installer: .init(stateDirectory: store.directory), store: store)
        services.fetchPreview = { _, summary, _ in
            await gate.pause()
            return ExternalSkillPreview(summary: summary, package: package, directory: source)
        }
        let checkouts = LocalExternalSkillCheckoutStore(home: home)
        let coordinator = ExternalInstallationCoordinator(services: services, checkouts: checkouts)
        let record = try #require(await coordinator.install(preview: preview, pluginID: "example-skills",
            authorization: .init(home: home, product: .claude), automaticUpdates: false))
        let registry = PluginRegistryStore(directory: home.appendingPathComponent("registry"), credentials: InMemoryCredentialStore())
        var pluginServices = PluginManagementServices(registry: registry, installer: PluginInstaller(registry: registry))
        let registration = PluginRegistration(manifest: sampleManifest(), sourceSpec: .localDirectory(url: source, developmentLink: false),
            resolvedRevision: nil, packageDigest: String(repeating: "a", count: 64), installedAt: Date(), enabled: true, config: [:], developmentDirectory: nil)
        pluginServices.list = { [registration] in [registration] }
        pluginServices.provider = { _ in FakeUpdatesProvider() }
        let plugins = PluginManagementModel(services: pluginServices); await plugins.refresh()
        let sync = Task { await coordinator.checkAutomaticUpdates(plugins: plugins) }
        await gate.waitUntilStarted()
        if removeLastInstallation {
            await coordinator.uninstall(record)
            #expect(coordinator.records.isEmpty)
        } else {
            let otherSource = home.appendingPathComponent("other-source")
            try FileManager.default.createDirectory(at: otherSource, withIntermediateDirectories: true)
            try "---\nname: other-skill\ndescription: Another skill\n---\n# Other\n".write(
                to: otherSource.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
            let otherPackage = try LiveSkillPackageImporter().readLocalDirectory(url: otherSource)
            let otherSummary = ExternalSkillSummary(externalId: "2", slug: "other-skill", name: "other-skill", title: "Other")
            let other = ExternalSkillPreview(summary: otherSummary, package: otherPackage, directory: otherSource)
            let installed = try await coordinator.install(preview: other, pluginID: "example-skills",
                authorization: .init(home: home, product: .claude), automaticUpdates: false)
            #expect(installed != nil)
        }
        await gate.release()
        await sync.value
        if removeLastInstallation {
            #expect(checkouts.record(pluginID: "example-skills", externalID: "1") == nil)
            #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".agent-hub/external/example-skills/sample-skill").path))
        } else {
            #expect(checkouts.record(pluginID: "example-skills", externalID: "1") != nil)
            #expect(checkouts.record(pluginID: "example-skills", externalID: "2") != nil)
        }
    }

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
        services.provider = { _ in FakeUpdatesProvider() }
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
        await model.testConnection("example-skills")
        #expect(model.health["example-skills"]?.status == "ok")
        let updatedManifest = PluginManifest(id: "example-skills", displayName: "Example", version: "2.0.0", executable: "adapter")
        try JSONEncoder().encode(updatedManifest).write(to: source.appendingPathComponent("provider.json"))
        await model.checkUpdate("example-skills")
        #expect(model.pendingTrust?.manifest.version == "2.0.0")
        #expect(model.plugins.first?.manifest.version == "1.0.0")
        await model.acceptTrust()
        #expect(model.plugins.first?.manifest.version == "2.0.0")
        #expect(model.configuration.isEmpty)
        await model.setEnabled("example-skills", false)
        #expect(model.searchablePlugins.isEmpty)
        await model.remove("example-skills")
        #expect(model.plugins.isEmpty)
    }

    @Test func searchPassesDynamicFiltersAndPages() async throws {
        let calls = PluginCalls()
        let model = ExternalSourceBrowserModel(manifest: sampleManifest(), services: .init(search: { await calls.search($0) }, fetch: { _ in throw CancellationError() }))
        model.query = "sample"; model.filters["verified"] = .bool(true)
        await model.search(); await model.search(nextPage: true)
        #expect(model.items.map(\.id) == ["1", "2"])
        #expect(model.total == 2)
        #expect(!model.hasMore)
        #expect(await calls.requests.first?.filters["verified"] == .bool(true))
        #expect(await calls.requests.last?.page == 2)
        // Page-by-page navigation replaces items and supports previous/next transitions.
        await model.previousPage()
        #expect(model.page == 1)
        #expect(model.items.map(\.id) == ["1"])
        #expect(model.hasNextPage)
        #expect(!model.hasPreviousPage)
        await model.nextPage()
        #expect(model.page == 2)
        #expect(model.items.map(\.id) == ["2"])
        #expect(model.hasPreviousPage)
        #expect(!model.hasNextPage)
    }

    @Test func externalPreviewAllowsBinaryFilesAndFormatsIntakeErrors() async throws {
        let home = try temporaryPluginHome(); defer { try? FileManager.default.removeItem(at: home) }
        let source = home.appendingPathComponent("source")
        _ = try samplePackage(source)
        let sigBytes = Data([0x00, 0xFF, 0x10, 0x20, 0x30])
        try sigBytes.write(to: source.appendingPathComponent("skill.sig"))
        let extPackage = try ExternalSkillPackageReader.read(url: source)
        let preview = ExternalSkillPreview(
            summary: .init(externalId: "1", slug: "sample-skill", name: "sample-skill", title: "Sample"),
            externalPackage: extPackage, directory: source
        )
        #expect(preview.canInstall)
        #expect(preview.externalPackage.binaryFiles.map(\.relativePath) == ["skill.sig"])
        #expect(preview.diagnostics.contains { $0.contains("skill.sig") })
        let installer = LocalExternalSkillInstaller(stateDirectory: home.appendingPathComponent("state"))
        let model = ExternalInstallationCoordinator(services: .init(installer: installer, store: .init(directory: installer.stateDirectory)))
        let record = try #require(await model.install(preview: preview, pluginID: "example-skills", authorization: .init(home: home, product: .claude)))
        #expect(try Data(contentsOf: record.installedURL.appendingPathComponent("skill.sig")) == sigBytes)
        let presented = externalFailure(SkillIntakeError.notUTF8(path: "SKILL.md"))
        #expect(presented.code == "INVALID_SKILL_PACKAGE")
        #expect(presented.message.contains("UTF-8"))
    }

    @Test func eeCodeFrontmatterAllowsManagedInstallAndPreservesPackage() async throws {
        let home = try temporaryPluginHome(); defer { try? FileManager.default.removeItem(at: home) }
        let source = home.appendingPathComponent("download")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let markdown = """
        ---
        name: ee-code
        description: Manage PRs, review comments, and run `code-cli`.
        version: 2.1.0
        tag: [PR, PullRequest, CodeReview, CI]

        metadata:
          skillhub.version: "V4"
          skillhub.source: "FRIDAY Skillhub"
        ---
        # Code
        """
        try Data(markdown.utf8).write(to: source.appendingPathComponent("SKILL.md"))
        let signature = Data([0x00, 0xFF, 0x10, 0x20, 0x30])
        try signature.write(to: source.appendingPathComponent("skill.sig"))
        let package = try ExternalSkillPackageReader.read(url: source)
        let preview = ExternalSkillPreview(
            summary: .init(externalId: "3439", slug: "ee-code", name: "ee-code", title: "Code-代码托管"),
            externalPackage: package, directory: source
        )
        #expect(preview.canInstall)
        #expect(preview.parsedFrontmatter.issues.isEmpty)
        #expect(package.suggestedSlug == "ee-code")
        let installer = LocalExternalSkillInstaller(stateDirectory: home.appendingPathComponent("state"))
        let model = ExternalInstallationCoordinator(services: .init(installer: installer, store: .init(directory: installer.stateDirectory)))
        let record = try #require(await model.install(preview: preview, pluginID: "example-skills", authorization: .init(home: home, product: .claude)))
        #expect(record.installedURL.lastPathComponent == "ee-code")
        #expect(try Data(contentsOf: record.installedURL.appendingPathComponent("SKILL.md")) == Data(markdown.utf8))
        #expect(try Data(contentsOf: record.installedURL.appendingPathComponent("skill.sig")) == signature)
    }

    @Test func nestedMetadataMapFrontmatterAllowsInstallAndNewSearchSupersedesInFlightSearch() async throws {
        let home = try temporaryPluginHome(); defer { try? FileManager.default.removeItem(at: home) }
        let source = home.appendingPathComponent("nested-meta")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let markdown = """
        ---
        name: nested-meta
        description: "Skill with nested metadata map"

        metadata:
          vendor.creator: "team-a"
          vendor.version: "V12"
        ---

        # Nested Metadata Skill
        """
        try markdown.write(to: source.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        try Data([0x00, 0xAB, 0xCD]).write(to: source.appendingPathComponent("skill.sig"))
        let extPackage = try ExternalSkillPackageReader.read(url: source)
        let preview = ExternalSkillPreview(
            summary: .init(externalId: "1", slug: "nested-meta", name: "nested-meta", title: "Nested"),
            externalPackage: extPackage, directory: source
        )
        #expect(preview.canInstall)
        #expect(preview.parsedFrontmatter.issues.isEmpty)

        // Superseding search cancels the previous slow request instead of ignoring user input.
        let (firstStarted, firstStartedCont) = AsyncStream<Void>.makeStream()
        let model = ExternalSourceBrowserModel(manifest: sampleManifest(), services: .init(search: { request in
            if request.query == "slow" {
                firstStartedCont.yield()
                try await Task.sleep(for: .seconds(5))
                return .init(page: 1, pageSize: 20, total: 1, hasMore: false,
                             items: [.init(externalId: "slow", slug: "slow", name: "slow", title: "Slow")])
            }
            return .init(page: 1, pageSize: 20, total: 1, hasMore: false,
                         items: [.init(externalId: "fast", slug: "fast", name: "fast", title: "Fast")])
        }, fetch: { _ in throw CancellationError() }))
        model.query = "slow"
        let slowTask = Task { await model.goToPage(1) }
        for await _ in firstStarted { break }
        #expect(model.isSearching)
        model.query = "fast"
        await model.goToPage(1)
        await slowTask.value
        #expect(!model.isSearching)
        #expect(model.items.map(\.id) == ["fast"])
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
        let hubSession = SessionModel(makeClient: { _ in FakeHub() })
        let hosted = InstallationModel(session: hubSession, stateDirectory: installer.stateDirectory)
        await hosted.refreshRecords()
        #expect(hosted.records.isEmpty)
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
        let (started, startedContinuation) = AsyncStream<Void>.makeStream()
        let model = ExternalSourceBrowserModel(manifest: sampleManifest(), services: .init(search: { _ in .init(page: 1, pageSize: 20, total: 0, hasMore: false, items: []) }, fetch: { summary in
            startedContinuation.yield()
            try await Task.sleep(for: .milliseconds(20))
            return ExternalSkillPreview(summary: summary, package: package, directory: source, cleanup: { try? FileManager.default.removeItem(at: source) })
        }))
        let selection = Task { await model.select(summary) }
        for await _ in started { break }
        model.close(); await selection.value
        #expect(model.preview == nil)
        #expect(!FileManager.default.fileExists(atPath: source.path))
    }

    @Test func metadataFailureRetainsLocalInstallAndDurableRetrySendsNoContent() async throws {
        let home = try temporaryPluginHome(); defer { try? FileManager.default.removeItem(at: home) }
        let source = home.appendingPathComponent("source"); let package = try samplePackage(source)
        let preview = ExternalSkillPreview(summary: .init(externalId: "1", slug: "sample-skill", name: "sample-skill", title: "Sample",
            description: "private upstream description", tags: ["review"]), package: package, directory: source, upstreamVersion: "1")
        let store = ManagedInstallationStore(directory: home.appendingPathComponent("state"))
        let coordinator = ExternalInstallationCoordinator(services: .init(installer: .init(stateDirectory: store.directory), store: store))
        let record = try #require(await coordinator.install(preview: preview, pluginID: "example-skills", authorization: .init(home: home, product: .claude)))
        let hub = FakeHub(); hub.pages["skill"] = try ModelTestFixtures.assetPage(assets: [])
        var requests: [CreateAssetRequest] = []
        hub.createAssetHandler = { request in requests.append(request); throw URLError(.notConnectedToInternet) }
        var saved: [PendingExternalReferenceSync] = []
        let metadata = ExternalReferenceSyncModel(persist: { saved = $0 }, link: { try await store.setExternalHubAssetID(id: $0, identity: $1, hubAssetID: $2) })
        let context = ExternalReferenceSyncContext(api: hub, serviceURL: "https://hub.test", accountID: "11111111-1111-4111-8111-111111111111", isCurrent: { true })
        metadata.contextProvider = { context }
        await metadata.enqueueAndSync(record: record, preview: preview, manifest: sampleManifest(), note: "", context: context)
        #expect(metadata.isPending(record.id))
        #expect(metadata.failures[record.id] != nil)
        #expect(coordinator.installedRecord != nil)
        #expect(FileManager.default.fileExists(atPath: record.installedURL.appendingPathComponent("SKILL.md").path))
        let request = try #require(requests.first)
        #expect(request.storageMode == .externalReference)
        #expect(request.description == "")
        let serialized = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        #expect(!serialized.contains("private upstream description"))
        #expect(!serialized.contains("SKILL.md"))
        #expect(!serialized.contains("A sample skill"))
        #expect(hub.revisionRequests.isEmpty)
        #expect(hub.assetQueries.allSatisfy { $0.storageMode == .externalReference })
        let savedID = try #require(saved.first?.id)
        let restored = ExternalReferenceSyncModel(pending: saved, persist: { saved = $0 }, link: { try await store.setExternalHubAssetID(id: $0, identity: $1, hubAssetID: $2) })
        restored.contextProvider = { context }
        hub.createAssetHandler = { request in requests.append(request); return try cloudReferenceAsset(#require(request.externalReference)) }
        await restored.retry(record.id)
        #expect(!restored.isPending(record.id))
        #expect(saved.isEmpty)
        #expect(requests.count == 2)
        #expect(requests[0] == requests[1])
        #expect(savedID.count > 0)
        #expect(try await store.records().first?.externalHubAssetID == "22222222-2222-4222-8222-222222222222")
    }

    @Test func existingReferenceIsPatchedAndAccountSwitchStopsCloudWrites() async throws {
        let home = try temporaryPluginHome(); defer { try? FileManager.default.removeItem(at: home) }
        let source = home.appendingPathComponent("source"); let package = try samplePackage(source)
        let preview = ExternalSkillPreview(summary: .init(externalId: "1", slug: "sample-skill", name: "sample-skill", title: "Sample"), package: package, directory: source)
        let store = ManagedInstallationStore(directory: home.appendingPathComponent("state"))
        let coordinator = ExternalInstallationCoordinator(services: .init(installer: .init(stateDirectory: store.directory), store: store))
        let record = try #require(await coordinator.install(preview: preview, pluginID: "example-skills", authorization: .init(home: home, product: .claude)))
        let reference = try ExternalReference(pluginId: "example-skills", externalId: "1", externalName: "sample-skill", upstreamVersion: nil, expectedDigest: nil, locatorHints: [:])
        let asset = try cloudReferenceAsset(reference)
        let hub = FakeHub(); hub.pages["skill"] = try ModelTestFixtures.assetPage(assets: [asset]); hub.updateAssetResult = .success(asset)
        let metadata = ExternalReferenceSyncModel()
        var current = true
        let context = ExternalReferenceSyncContext(api: hub, serviceURL: "https://hub.test", accountID: "11111111-1111-4111-8111-111111111111", isCurrent: { current })
        metadata.contextProvider = { context }
        await metadata.enqueueAndSync(record: record, preview: preview, manifest: sampleManifest(), note: "manual public note", context: context)
        #expect(hub.updateAssetRequests.count == 1)
        #expect(hub.updateAssetRequests.first?.description == .value("manual public note"))
        #expect(hub.updateAssetRequests.first?.externalReference?.expectedDigest != .unchanged)
        #expect(!metadata.isPending(record.id))
        hub.listAssetsHandler = { _ in current = false; return try ModelTestFixtures.assetPage(assets: []) }
        await metadata.enqueueAndSync(record: record, preview: preview, manifest: sampleManifest(), note: "", context: context)
        #expect(metadata.isPending(record.id))
        #expect(!metadata.canRetry(record.id))
        #expect(hub.updateAssetRequests.count == 1)
        #expect(hub.revisionRequests.isEmpty)
    }

    @Test func multipleAgentsInstallDistinctDirectoriesAndRetryContinuesAfterAPartialFailure() async throws {
        let home = try temporaryPluginHome(); defer { try? FileManager.default.removeItem(at: home) }
        let source = home.appendingPathComponent("source"); let package = try samplePackage(source)
        let preview = ExternalSkillPreview(summary: .init(externalId: "1", slug: "sample-skill", name: "sample-skill", title: "Sample"),
            package: package, directory: source)
        let store = ManagedInstallationStore(directory: home.appendingPathComponent("state"))
        let installer = LocalExternalSkillInstaller(stateDirectory: store.directory)
        var services = ExternalInstallationServices(installer: installer, store: store)
        let apply = services.apply
        let gate = InstallGate()
        services.apply = { request in
            if gate.blockCursor && request.authorization.product == .cursor { throw ManagedInstallationError.io("disk full") }
            return try await apply(request)
        }
        let coordinator = ExternalInstallationCoordinator(services: services)
        let empty = await coordinator.install(preview: preview, pluginID: "example-skills", products: [], home: home)
        #expect(empty.isEmpty)
        #expect(coordinator.failure?.code == "INVALID_REQUEST")

        let first = await coordinator.install(preview: preview, pluginID: "example-skills", products: [.cursor, .claude, .grok, .codex], home: home)
        #expect(first.map(\.product) == [.claude, .codex])
        #expect(coordinator.failure?.message.contains("Cursor 未安装") == true)
        #expect(coordinator.failure?.message.contains("已安装到 Claude、Codex、Grok") == true)
        #expect(FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude/skills/sample-skill/SKILL.md").path))
        #expect(FileManager.default.fileExists(atPath: home.appendingPathComponent(".agents/skills/sample-skill/SKILL.md").path))
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".cursor/skills/sample-skill/SKILL.md").path))
        #expect(coordinator.records.map(\.product).sorted { $0.rawValue < $1.rawValue } == [.claude, .codex])

        gate.blockCursor = false
        let retried = await coordinator.install(preview: preview, pluginID: "example-skills", products: [.claude, .codex, .cursor], home: home)
        #expect(retried.map(\.product) == [.claude, .codex, .cursor])
        #expect(coordinator.failure == nil)
        #expect(coordinator.records.map(\.product).sorted { $0.rawValue < $1.rawValue } == [.claude, .codex, .cursor])
        #expect(FileManager.default.fileExists(atPath: home.appendingPathComponent(".cursor/skills/sample-skill/SKILL.md").path))
        #expect(coordinator.status.contains("已安装到 Claude、Codex、Cursor"))
    }

    @Test func automaticUpdatesApplyLocallyAndPauseForUserEdits() async throws {
        let home = try temporaryPluginHome(); defer { try? FileManager.default.removeItem(at: home) }
        let source = home.appendingPathComponent("source"); let original = try samplePackage(source)
        let summary = ExternalSkillSummary(externalId: "1", slug: "sample-skill", name: "sample-skill", title: "Sample")
        let initial = ExternalSkillPreview(summary: summary, package: original, directory: source)
        let store = ManagedInstallationStore(directory: home.appendingPathComponent("state"))
        let installer = LocalExternalSkillInstaller(stateDirectory: store.directory)
        var services = ExternalInstallationServices(installer: installer, store: store)
        let updateSource = home.appendingPathComponent("update"); _ = try samplePackage(updateSource)
        try "new version".write(to: updateSource.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        let updatePackage = try LiveSkillPackageImporter().readLocalDirectory(url: updateSource)
        services.fetchPreview = { _, summary, _ in ExternalSkillPreview(summary: summary, package: updatePackage, directory: updateSource, upstreamVersion: "2") }
        let coordinator = ExternalInstallationCoordinator(services: services)
        let record = try #require(await coordinator.install(preview: initial, pluginID: "example-skills", authorization: .init(home: home, product: .claude)))
        let registry = PluginRegistryStore(directory: home.appendingPathComponent("registry"), credentials: InMemoryCredentialStore())
        var pluginServices = PluginManagementServices(registry: registry, installer: PluginInstaller(registry: registry))
        let registration = PluginRegistration(manifest: sampleManifest(), sourceSpec: .localDirectory(url: source, developmentLink: false),
            resolvedRevision: nil, packageDigest: String(repeating: "a", count: 64), installedAt: Date(), enabled: true, config: [:], developmentDirectory: nil)
        pluginServices.list = { [registration] in [registration] }
        pluginServices.provider = { _ in FakeUpdatesProvider() }
        let plugins = PluginManagementModel(services: pluginServices); await plugins.refresh()
        await coordinator.checkAutomaticUpdates(plugins: plugins)
        #expect(try String(contentsOf: record.installedURL.appendingPathComponent("README.md"), encoding: .utf8) == "new version")
        #expect(coordinator.records.first?.externalPluginID == "example-skills")
        try "user edit".write(to: record.installedURL.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        await coordinator.checkAutomaticUpdates(plugins: plugins)
        #expect(coordinator.status == "本机有修改，未覆盖。")
        #expect(try String(contentsOf: record.installedURL.appendingPathComponent("README.md"), encoding: .utf8) == "user edit")
        await coordinator.setAutomaticUpdates(try #require(coordinator.records.first), enabled: false)
        #expect(coordinator.records.first?.automaticUpdates == false)
    }

    @Test func marketplaceCheckoutFollowsUpstreamAndSurvivesAgentEdits() async throws {
        let home = try temporaryPluginHome(); defer { try? FileManager.default.removeItem(at: home) }
        let source = home.appendingPathComponent("source"); let original = try samplePackage(source)
        let summary = ExternalSkillSummary(externalId: "1", slug: "sample-skill", name: "sample-skill", title: "Sample")
        let initial = ExternalSkillPreview(summary: summary, package: original, directory: source)
        let store = ManagedInstallationStore(directory: home.appendingPathComponent("state"))
        let installer = LocalExternalSkillInstaller(stateDirectory: store.directory)
        var services = ExternalInstallationServices(installer: installer, store: store)
        let updateSource = home.appendingPathComponent("update"); _ = try samplePackage(updateSource)
        try "new version".write(to: updateSource.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        let updatePackage = try LiveSkillPackageImporter().readLocalDirectory(url: updateSource)
        services.fetchPreview = { _, summary, _ in
            ExternalSkillPreview(summary: summary, package: updatePackage, directory: updateSource, upstreamVersion: "2")
        }
        let checkouts = LocalExternalSkillCheckoutStore(home: home)
        let coordinator = ExternalInstallationCoordinator(services: services, checkouts: checkouts)
        let installed = try #require(await coordinator.install(preview: initial, pluginID: "example-skills", authorization: .init(home: home, product: .claude)))
        let checkout = home.appendingPathComponent(".agent-hub/external/example-skills/sample-skill/SKILL.md")
        let ready = coordinator.externalCheckoutPath(pluginID: "example-skills", externalID: "1", slug: "sample-skill")
        #expect(ready?.ready == true)
        #expect(ready?.path.hasSuffix("/.agent-hub/external/example-skills/sample-skill/SKILL.md") == true)
        #expect(try String(contentsOf: checkout, encoding: .utf8).contains("Sample"))
        await coordinator.uninstall(installed)
        #expect(coordinator.externalCheckoutPath(pluginID: "example-skills", externalID: "1", slug: "sample-skill")?.ready == false)
        #expect(checkouts.record(pluginID: "example-skills", externalID: "1") == nil)
        let record = try #require(await coordinator.install(preview: initial, pluginID: "example-skills", authorization: .init(home: home, product: .claude)))
        let registry = PluginRegistryStore(directory: home.appendingPathComponent("registry"), credentials: InMemoryCredentialStore())
        var pluginServices = PluginManagementServices(registry: registry, installer: PluginInstaller(registry: registry))
        let registration = PluginRegistration(manifest: sampleManifest(), sourceSpec: .localDirectory(url: source, developmentLink: false),
            resolvedRevision: nil, packageDigest: String(repeating: "a", count: 64), installedAt: Date(), enabled: true, config: [:], developmentDirectory: nil)
        pluginServices.list = { [registration] in [registration] }
        pluginServices.provider = { _ in FakeUpdatesProvider() }
        let plugins = PluginManagementModel(services: pluginServices); await plugins.refresh()
        await coordinator.checkAutomaticUpdates(plugins: plugins)
        let checkoutReadme = checkout.deletingLastPathComponent().appendingPathComponent("README.md")
        #expect(try String(contentsOf: checkoutReadme, encoding: .utf8) == "new version")
        #expect(try String(contentsOf: record.installedURL.appendingPathComponent("README.md"), encoding: .utf8) == "new version")
        try "user edit".write(to: record.installedURL.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        await coordinator.checkAutomaticUpdates(plugins: plugins)
        #expect(try String(contentsOf: record.installedURL.appendingPathComponent("README.md"), encoding: .utf8) == "user edit")
        #expect(try String(contentsOf: checkoutReadme, encoding: .utf8) == "new version")
        #expect(checkouts.record(pluginID: "example-skills", externalID: "1") != nil)
    }
}
