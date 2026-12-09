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
    var hasUpdate = true
    func healthcheck() async throws -> PluginHealthcheckResult { .init(status: "ok", message: "Connected") }
    func search(_ request: ExternalSkillSearchRequest) async throws -> ExternalSkillSearchResult { .init(page: request.page, pageSize: 20, total: 0, hasMore: false, items: []) }
    func fetch(_ request: ExternalSkillFetchRequest) async throws -> ExternalSkillFetchResult { throw CancellationError() }
    func checkUpdates(_ items: [ExternalSkillUpdateItem]) async throws -> [ExternalSkillUpdate] { items.map { .init(externalId: $0.externalId, latestVersion: "2", hasUpdate: hasUpdate) } }
}

private actor BlockingUpdateProvider: SkillSourceProvider {
    private(set) var calls = 0
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false

    func healthcheck() async throws -> PluginHealthcheckResult { .init(status: "ok", message: "Connected") }
    func search(_ request: ExternalSkillSearchRequest) async throws -> ExternalSkillSearchResult { .init(page: 1, pageSize: 20, total: 0, hasMore: false, items: []) }
    func fetch(_ request: ExternalSkillFetchRequest) async throws -> ExternalSkillFetchResult { throw CancellationError() }
    func checkUpdates(_ items: [ExternalSkillUpdateItem]) async throws -> [ExternalSkillUpdate] {
        calls += 1
        await withCheckedContinuation { continuation in
            if released { continuation.resume() } else { self.continuation = continuation }
        }
        return items.map { .init(externalId: $0.externalId, latestVersion: "2", hasUpdate: false) }
    }
    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }

    func waitUntilCalled() async {
        while calls == 0 { await Task.yield() }
    }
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

private actor StaleRefreshGate {
    let record: ManagedInstallationRecord
    private var calls = 0
    private var started = false
    private var continuation: CheckedContinuation<Void, Never>?

    init(record: ManagedInstallationRecord) { self.record = record }

    func records() async -> [ManagedInstallationRecord] {
        calls += 1
        if calls == 1 {
            started = true
            await withCheckedContinuation { continuation = $0 }
            return [record]
        }
        return []
    }

    func waitUntilStarted() async {
        while !started { await Task.yield() }
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}

private func temporaryPluginHome() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
private func sampleManifest(capabilities: [String] = ["search", "fetch"]) -> PluginManifest {
    .init(id: "example-skills", displayName: "Example", version: "1.0.0", executable: "adapter", capabilities: capabilities,
          configSchema: [.init(key: "environment", label: "Environment", type: "enum", options: ["prod", "test"], defaultValue: .string("prod")),
                         .init(key: "credential", label: "Credential", type: "secret")],
          filters: [.init(key: "verified", label: "Verified", type: "boolean", defaultValue: .bool(false))])
}
private func samplePackage(_ directory: URL) throws -> SkillPackageDraft {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try "---\nname: sample-skill\ndescription: A sample skill\n---\n# Sample\n".write(to: directory.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
    return try LiveSkillPackageImporter().readLocalDirectory(url: directory)
}

private final class ConsentRaceGate: @unchecked Sendable {
    var revoke = false
    var creates = 0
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

    @Test func busyLockIsNeutralAndSuccessfulRefreshRecoversWithoutHidingRealErrors() async throws {
        let home = try temporaryPluginHome(); defer { try? FileManager.default.removeItem(at: home) }
        let source = home.appendingPathComponent("source"); let package = try samplePackage(source)
        let preview = ExternalSkillPreview(summary: .init(externalId: "1", slug: "sample-skill", name: "sample-skill", title: "Sample"),
            package: package, directory: source)
        let store = ManagedInstallationStore(directory: home.appendingPathComponent("state"))
        var busyServices = ExternalInstallationServices(installer: .init(stateDirectory: store.directory), store: store)
        busyServices.apply = { _ in throw ManagedInstallationError.busy }
        let busyCoordinator = ExternalInstallationCoordinator(services: busyServices)

        let result = try await busyCoordinator.install(preview: preview, pluginID: "example-skills",
            authorization: .init(home: home, product: .claude))
        #expect(result == nil)
        #expect(busyCoordinator.failure == nil)
        #expect(busyCoordinator.waitingStatus?.contains("另一个安装任务") == true)
        #expect(!busyCoordinator.isBusy)
        #expect(busyCoordinator.activity == nil)
        #expect(externalFailure(ManagedInstallationError.busy).code == "INSTALLATION_BUSY")

        await busyCoordinator.refresh()
        #expect(busyCoordinator.waitingStatus == nil)

        var corruptServices = ExternalInstallationServices(installer: .init(stateDirectory: store.directory), store: store)
        corruptServices.apply = { _ in throw ManagedInstallationError.corruptState }
        let corruptCoordinator = ExternalInstallationCoordinator(services: corruptServices)
        _ = try await corruptCoordinator.install(preview: preview, pluginID: "example-skills",
            authorization: .init(home: home, product: .claude))
        #expect(corruptCoordinator.failure?.code == "INSTALLATION_ERROR")
        #expect(corruptCoordinator.failure?.message.contains("损坏") == true)
        #expect(corruptCoordinator.waitingStatus == nil)
        await corruptCoordinator.refresh()
        #expect(corruptCoordinator.failure?.code == "INSTALLATION_ERROR", "A background refresh must not hide a real operation failure")
    }

    @Test func latestCheckSuccessIsTransientAndOldDismissalCannotClearNewFeedback() async throws {
        let home = try temporaryPluginHome(); defer { try? FileManager.default.removeItem(at: home) }
        let source = home.appendingPathComponent("source"); let package = try samplePackage(source)
        let preview = ExternalSkillPreview(summary: .init(externalId: "1", slug: "sample-skill", name: "sample-skill", title: "Sample"),
            package: package, directory: source)
        let store = ManagedInstallationStore(directory: home.appendingPathComponent("state"))
        var services = ExternalInstallationServices(installer: .init(stateDirectory: store.directory), store: store)
        services.fetchPreview = { _, _, _ in preview }
        let coordinator = ExternalInstallationCoordinator(services: services)
        let record = try #require(await coordinator.install(preview: preview, pluginID: "example-skills",
            authorization: .init(home: home, product: .claude)))
        let installFeedbackID = try #require(coordinator.successStatus?.id)

        await coordinator.checkUpdate(record: record, provider: FakeUpdatesProvider(hasUpdate: false), manifest: sampleManifest(capabilities: ["search", "fetch", "checkUpdates"]))
        let firstCheckID = try #require(coordinator.successStatus?.id)
        #expect(coordinator.successStatus?.message == "已是最新版本。")
        #expect(firstCheckID != installFeedbackID)
        coordinator.dismissSuccess(id: installFeedbackID)
        #expect(coordinator.successStatus?.id == firstCheckID)

        await coordinator.checkUpdate(record: record, provider: FakeUpdatesProvider(hasUpdate: false), manifest: sampleManifest(capabilities: ["search", "fetch", "checkUpdates"]))
        let secondCheckID = try #require(coordinator.successStatus?.id)
        #expect(secondCheckID != firstCheckID)
        coordinator.dismissSuccess(id: firstCheckID)
        #expect(coordinator.successStatus?.id == secondCheckID)
        coordinator.dismissSuccess(id: secondCheckID)
        #expect(coordinator.successStatus == nil)
        #expect(coordinator.activity == nil)
    }

    @Test func sourceBrowserPublishesAndClearsRealSearchAndFetchActivities() async throws {
        let home = try temporaryPluginHome(); defer { try? FileManager.default.removeItem(at: home) }
        let source = home.appendingPathComponent("source"); let package = try samplePackage(source)
        let summary = ExternalSkillSummary(externalId: "1", slug: "sample-skill", name: "sample-skill", title: "Sample")
        let (searchStarted, searchContinuation) = AsyncStream<Void>.makeStream()
        let (searchRelease, searchReleaseContinuation) = AsyncStream<Void>.makeStream()
        let (fetchStarted, fetchStartedContinuation) = AsyncStream<Void>.makeStream()
        let (fetchRelease, fetchReleaseContinuation) = AsyncStream<Void>.makeStream()
        var activities: [String: BackgroundActivityItem] = [:]
        let model = ExternalSourceBrowserModel(manifest: sampleManifest(), services: .init(search: { _ in
            searchContinuation.yield()
            for await _ in searchRelease { break }
            return .init(page: 1, pageSize: 20, total: 1, hasMore: false, items: [summary])
        }, fetch: { summary in
            fetchStartedContinuation.yield()
            for await _ in fetchRelease { break }
            return ExternalSkillPreview(summary: summary, package: package, directory: source)
        }), activityChange: { id, activity in activities[id] = activity })

        let search = Task { await model.goToPage(1) }
        for await _ in searchStarted { break }
        #expect(activities.count == 1)
        #expect(activities.values.first?.stage == .checking)
        searchReleaseContinuation.yield()
        await search.value
        #expect(activities.isEmpty)

        let fetch = Task { await model.select(summary) }
        for await _ in fetchStarted { break }
        #expect(activities.values.first?.stage == .validating)
        model.close()
        fetchReleaseContinuation.yield()
        await fetch.value
        #expect(activities.isEmpty)
    }

    @Test func supersededSearchCompletionCannotClearTheNewActivity() async {
        let (oldStarted, oldStartedContinuation) = AsyncStream<Void>.makeStream()
        let (newStarted, newStartedContinuation) = AsyncStream<Void>.makeStream()
        let (oldRelease, oldReleaseContinuation) = AsyncStream<Void>.makeStream()
        let (newRelease, newReleaseContinuation) = AsyncStream<Void>.makeStream()
        var activities: [String: BackgroundActivityItem] = [:]
        let model = ExternalSourceBrowserModel(manifest: sampleManifest(), services: .init(search: { request in
            if request.query == "old" {
                oldStartedContinuation.yield()
                for await _ in oldRelease { break }
            } else {
                newStartedContinuation.yield()
                for await _ in newRelease { break }
            }
            return .init(page: 1, pageSize: 20, total: 1, hasMore: false,
                         items: [.init(externalId: request.query, slug: "sample-skill", name: "sample-skill", title: request.query)])
        }, fetch: { _ in throw CancellationError() }), activityChange: { id, activity in activities[id] = activity })

        model.query = "old"
        let oldSearch = Task { await model.goToPage(1) }
        for await _ in oldStarted { break }
        model.query = "new"
        let newSearch = Task { await model.goToPage(1) }
        for await _ in newStarted { break }
        #expect(activities.values.first?.detail == "正在搜索“new”")

        oldReleaseContinuation.yield()
        await oldSearch.value
        #expect(activities.values.first?.detail == "正在搜索“new”")
        #expect(model.isSearching)

        newReleaseContinuation.yield()
        await newSearch.value
        #expect(activities.isEmpty)
        #expect(model.items.map(\.title) == ["new"])
    }

    @Test func staleExternalRefreshCannotOverwriteNewerRecords() async throws {
        let home = try temporaryPluginHome(); defer { try? FileManager.default.removeItem(at: home) }
        let source = home.appendingPathComponent("source"); let package = try samplePackage(source)
        let preview = ExternalSkillPreview(summary: .init(externalId: "1", slug: "sample-skill", name: "sample-skill", title: "Sample"),
            package: package, directory: source)
        let store = ManagedInstallationStore(directory: home.appendingPathComponent("state"))
        let installer = LocalExternalSkillInstaller(stateDirectory: store.directory)
        let writer = ExternalInstallationCoordinator(services: .init(installer: installer, store: store))
        let record = try #require(await writer.install(preview: preview, pluginID: "example-skills",
            authorization: .init(home: home, product: .claude)))
        let gate = StaleRefreshGate(record: record)
        var services = ExternalInstallationServices(installer: installer, store: store)
        services.records = { await gate.records() }
        let reader = ExternalInstallationCoordinator(services: services)

        let oldRead = Task { await reader.refresh() }
        await gate.waitUntilStarted()
        await reader.refresh()
        #expect(reader.records.isEmpty)
        await gate.release()
        await oldRead.value
        #expect(reader.records.isEmpty)
        #expect(reader.integrity.isEmpty)
    }

    @Test func manualAndAutomaticExternalChecksDoNotOverlap() async throws {
        let home = try temporaryPluginHome(); defer { try? FileManager.default.removeItem(at: home) }
        let source = home.appendingPathComponent("source"); let package = try samplePackage(source)
        let preview = ExternalSkillPreview(summary: .init(externalId: "1", slug: "sample-skill", name: "sample-skill", title: "Sample"),
            package: package, directory: source)
        let store = ManagedInstallationStore(directory: home.appendingPathComponent("state"))
        let coordinator = ExternalInstallationCoordinator(services: .init(installer: .init(stateDirectory: store.directory), store: store))
        let record = try #require(await coordinator.install(preview: preview, pluginID: "example-skills",
            authorization: .init(home: home, product: .claude)))
        let registry = PluginRegistryStore(directory: home.appendingPathComponent("registry"), credentials: InMemoryCredentialStore())
        var pluginServices = PluginManagementServices(registry: registry, installer: PluginInstaller(registry: registry))
        let registration = PluginRegistration(manifest: sampleManifest(capabilities: ["search", "fetch", "checkUpdates"]),
            sourceSpec: .localDirectory(url: source, developmentLink: false),
            resolvedRevision: nil, packageDigest: String(repeating: "a", count: 64), installedAt: Date(), enabled: true, config: [:], developmentDirectory: nil)
        pluginServices.list = { [registration] in [registration] }
        let blocking = BlockingUpdateProvider()
        pluginServices.provider = { _ in blocking }
        let plugins = PluginManagementModel(services: pluginServices); await plugins.refresh()

        let automatic = Task { await coordinator.checkAutomaticUpdates(plugins: plugins) }
        await blocking.waitUntilCalled()

        // Both manual entries must be refused while the automatic round is in its
        // non-busy gaps (record refresh, checkout sync, between records).
        await coordinator.checkExternalUpdatesManually(plugins: plugins)
        await coordinator.checkUpdate(record: record, provider: blocking,
            manifest: sampleManifest(capabilities: ["search", "fetch", "checkUpdates"]))
        #expect(await blocking.calls == 1)
        #expect(coordinator.isCheckingUpdates)

        await blocking.release()
        await automatic.value
        #expect(!coordinator.isCheckingUpdates)
        #expect(!coordinator.isBusy)
        #expect(await blocking.calls == 1, "Exactly one round may run")
        #expect(coordinator.successStatus == nil, "The background round must not produce a success pill")
    }

    @Test func manualExternalCheckReportsHonestSummaryAndBackgroundStaysSilent() async throws {
        let home = try temporaryPluginHome(); defer { try? FileManager.default.removeItem(at: home) }
        let source = home.appendingPathComponent("source"); let package = try samplePackage(source)
        let preview = ExternalSkillPreview(summary: .init(externalId: "1", slug: "sample-skill", name: "sample-skill", title: "Sample"),
            package: package, directory: source)
        let store = ManagedInstallationStore(directory: home.appendingPathComponent("state"))
        var services = ExternalInstallationServices(installer: .init(stateDirectory: store.directory), store: store)
        services.fetchPreview = { _, _, _ in preview }
        let coordinator = ExternalInstallationCoordinator(services: services)
        let record = try #require(await coordinator.install(preview: preview, pluginID: "example-skills",
            authorization: .init(home: home, product: .claude)))
        let registry = PluginRegistryStore(directory: home.appendingPathComponent("registry"), credentials: InMemoryCredentialStore())
        var pluginServices = PluginManagementServices(registry: registry, installer: PluginInstaller(registry: registry))
        let registration = PluginRegistration(manifest: sampleManifest(capabilities: ["search", "fetch", "checkUpdates"]),
            sourceSpec: .localDirectory(url: source, developmentLink: false),
            resolvedRevision: nil, packageDigest: String(repeating: "a", count: 64), installedAt: Date(), enabled: true, config: [:], developmentDirectory: nil)
        pluginServices.list = { [registration] in [registration] }
        pluginServices.provider = { _ in FakeUpdatesProvider(hasUpdate: false) }
        let plugins = PluginManagementModel(services: pluginServices); await plugins.refresh()

        await coordinator.checkExternalUpdatesManually(plugins: plugins)
        let manual = try #require(coordinator.successStatus)
        #expect(manual.message == "检查完成：已是最新版本。")
        coordinator.dismissSuccess(id: manual.id)
        #expect(coordinator.successStatus == nil)
        #expect(coordinator.status == "检查完成：已是最新版本。")

        // The background round reuses the same path without refreshing a success pill.
        await coordinator.checkAutomaticUpdates(plugins: plugins)
        #expect(coordinator.successStatus == nil)

        // An empty ledger states that there is nothing to check instead of "up to date".
        let emptyHome = try temporaryPluginHome(); defer { try? FileManager.default.removeItem(at: emptyHome) }
        let emptyStore = ManagedInstallationStore(directory: emptyHome.appendingPathComponent("state"))
        let empty = ExternalInstallationCoordinator(services: .init(installer: .init(stateDirectory: emptyStore.directory), store: emptyStore))
        await empty.checkExternalUpdatesManually(plugins: plugins)
        #expect(empty.successStatus?.message == "没有可检查的外部来源安装。")
        _ = record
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

    @Test func leadingBracketDescriptionInstallsWithSignature() async throws {
        let home = try temporaryPluginHome(); defer { try? FileManager.default.removeItem(at: home) }
        let source = home.appendingPathComponent("bracketed")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let markdown = """
        ---
        name: mtsso-skills-official
        description: 【官方权威认证协作体系】美团内部 SSO 统一身份认证 Skill，当调用美团内部技能需要身份认证（例如传参需要 ssoid、应用身份票据）时使用。
        ---
        # SSO
        """
        try markdown.write(to: source.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        try Data([0x30, 0x80]).write(to: source.appendingPathComponent("skill.sig"))
        let preview = ExternalSkillPreview(
            summary: .init(externalId: "6556", slug: "mtsso-skills-official", name: "mtsso-skills-official", title: "美团 SSO 官方技能"),
            externalPackage: try ExternalSkillPackageReader.read(url: source), directory: source
        )
        #expect(preview.canInstall)
        #expect(preview.installBlockers.isEmpty)
        #expect(preview.parsedFrontmatter.description?.hasPrefix("【官方权威认证协作体系】") == true)
        #expect(preview.diagnostics.contains { $0.contains("skill.sig") })
        #expect(!preview.diagnostics.contains { $0.contains("不能为空") })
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
        var savedConsents: [String: ExternalReferenceSyncConsent] = [:]
        let metadata = ExternalReferenceSyncModel(persist: { saved = $0 }, persistConsents: { savedConsents = $0 },
            link: { try await store.setExternalHubAssetID(id: $0, identity: $1, hubAssetID: $2) })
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
        let restored = ExternalReferenceSyncModel(pending: saved, persist: { saved = $0 }, consents: savedConsents,
            persistConsents: { savedConsents = $0 }, link: { try await store.setExternalHubAssetID(id: $0, identity: $1, hubAssetID: $2) })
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

    @Test func refreshDoesNotResurrectConsentWhenRevokeHappensDuringList() async throws {
        let home = try temporaryPluginHome(); defer { try? FileManager.default.removeItem(at: home) }
        let source = home.appendingPathComponent("source"); let package = try samplePackage(source)
        let preview = ExternalSkillPreview(summary: .init(externalId: "1", slug: "sample-skill", name: "sample-skill", title: "Sample"),
            package: package, directory: source)
        let store = ManagedInstallationStore(directory: home.appendingPathComponent("state"))
        let coordinator = ExternalInstallationCoordinator(services: .init(installer: .init(stateDirectory: store.directory), store: store))
        let record = try #require(await coordinator.install(preview: preview, pluginID: "example-skills", authorization: .init(home: home, product: .claude)))
        let hub = FakeHub()
        var consentLog: [[String: ExternalReferenceSyncConsent]] = []
        let gate = ConsentRaceGate()
        let metadata = ExternalReferenceSyncModel(persistConsents: { consentLog.append($0) })
        let context = ExternalReferenceSyncContext(api: hub, serviceURL: "https://hub.test", accountID: "11111111-1111-4111-8111-111111111111", isCurrent: { true })
        metadata.contextProvider = { context }
        hub.listAssetsHandler = { _ in
            if gate.revoke { await metadata.disableAutomaticSync(record.id) }
            return try ModelTestFixtures.assetPage(assets: [])
        }
        hub.createAssetHandler = { request in
            gate.creates += 1
            return try cloudReferenceAsset(try #require(request.externalReference))
        }
        await metadata.enqueueAndSync(record: record, preview: preview, manifest: sampleManifest(), note: "", context: context)
        #expect(gate.creates == 1)
        #expect(consentLog.count == 1)
        #expect(consentLog.last?[record.id] != nil)
        gate.revoke = true
        await metadata.syncUpdateIfSelected(record: record, preview: preview, manifest: sampleManifest())
        #expect(gate.creates == 1)
        #expect(consentLog.count == 2)
        #expect(consentLog.last?[record.id] == nil)
        #expect(hub.updateAssetRequests.isEmpty)
        #expect(metadata.failures[record.id] == nil)
        #expect(!metadata.isPending(record.id))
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

    @Test func automaticUpdatesDetectSameVersionRepublishAcrossAgentsAndPauseForEdits() async throws {
        let home = try temporaryPluginHome(); defer { try? FileManager.default.removeItem(at: home) }
        let source = home.appendingPathComponent("source"); let original = try samplePackage(source)
        let summary = ExternalSkillSummary(externalId: "1", slug: "sample-skill", name: "sample-skill", title: "Sample")
        let initial = ExternalSkillPreview(summary: summary, package: original, directory: source, upstreamVersion: "2")
        let store = ManagedInstallationStore(directory: home.appendingPathComponent("state"))
        let installer = LocalExternalSkillInstaller(stateDirectory: store.directory)
        var services = ExternalInstallationServices(installer: installer, store: store)
        let updateSource = home.appendingPathComponent("update"); _ = try samplePackage(updateSource)
        try "new version".write(to: updateSource.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        let updatePackage = try LiveSkillPackageImporter().readLocalDirectory(url: updateSource)
        services.fetchPreview = { _, summary, _ in ExternalSkillPreview(summary: summary, package: updatePackage, directory: updateSource, upstreamVersion: "2") }
        let coordinator = ExternalInstallationCoordinator(services: services)
        let installed = await coordinator.install(preview: initial, pluginID: "example-skills", products: [.claude, .codex], home: home)
        #expect(installed.count == 2)
        let record = try #require(installed.first)
        let registry = PluginRegistryStore(directory: home.appendingPathComponent("registry"), credentials: InMemoryCredentialStore())
        var pluginServices = PluginManagementServices(registry: registry, installer: PluginInstaller(registry: registry))
        let registration = PluginRegistration(manifest: sampleManifest(capabilities: ["search", "fetch", "checkUpdates"]), sourceSpec: .localDirectory(url: source, developmentLink: false),
            resolvedRevision: nil, packageDigest: String(repeating: "a", count: 64), installedAt: Date(), enabled: true, config: [:], developmentDirectory: nil)
        pluginServices.list = { [registration] in [registration] }
        pluginServices.provider = { _ in FakeUpdatesProvider(hasUpdate: false) }
        let plugins = PluginManagementModel(services: pluginServices); await plugins.refresh()
        await coordinator.checkAutomaticUpdates(plugins: plugins)
        #expect(try String(contentsOf: record.installedURL.appendingPathComponent("README.md"), encoding: .utf8) == "new version")
        for owner in installed {
            #expect(try String(contentsOf: owner.rootURL.appendingPathComponent("sample-skill/README.md"), encoding: .utf8) == "new version")
        }
        try "user edit".write(to: record.installedURL.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        await coordinator.checkAutomaticUpdates(plugins: plugins)
        #expect(coordinator.status == "本机有修改，未覆盖。")
        #expect(try String(contentsOf: record.installedURL.appendingPathComponent("README.md"), encoding: .utf8) == "user edit")
        await coordinator.setAutomaticUpdates(try #require(coordinator.records.first { $0.id == record.id }), enabled: false)
        #expect(coordinator.failure == nil)
        #expect(coordinator.records.first { $0.id == record.id }?.automaticUpdates == false)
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
        #expect(try String(contentsOf: checkoutReadme, encoding: .utf8) == "user edit")
        #expect(checkouts.record(pluginID: "example-skills", externalID: "1") != nil)
    }

    @Test func replaceSelectedFlowsFromTheInstallEntryAndAutomaticUpdateDoesNot() async throws {
        let home = try temporaryPluginHome(); defer { try? FileManager.default.removeItem(at: home) }
        let source = home.appendingPathComponent("source"); let package = try samplePackage(source)
        let summary = ExternalSkillSummary(externalId: "1", slug: "sample-skill", name: "sample-skill", title: "Sample")
        let preview = ExternalSkillPreview(summary: summary, package: package, directory: source)
        let store = ManagedInstallationStore(directory: home.appendingPathComponent("state"))
        let services = ExternalInstallationServices(installer: .init(stateDirectory: store.directory), store: store)
        let coordinator = ExternalInstallationCoordinator(services: services)
        let skills = home.appendingPathComponent(".claude/skills")
        let selected = skills.appendingPathComponent("sample-skill")
        try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: true)
        let skillFile = selected.appendingPathComponent("SKILL.md")
        try "old local skill".write(to: skillFile, atomically: true, encoding: .utf8)
        let sibling = skills.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        try "keep sibling".write(to: sibling.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        let outside = home.appendingPathComponent("outside-target")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try "foreign target".write(to: outside.appendingPathComponent("KEEP.md"), atomically: true, encoding: .utf8)
        let link = skills.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let project = home.appendingPathComponent("project")
        let projectLink = project.appendingPathComponent(".claude/skills/sample-skill")
        let foreign = home.appendingPathComponent("foreign-skill")
        try FileManager.default.createDirectory(at: foreign, withIntermediateDirectories: true)
        try "do not follow".write(to: foreign.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: projectLink.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: projectLink, withDestinationURL: foreign)

        let blockedLink = await coordinator.install(preview: preview, pluginID: "example-skills", products: [.claude],
            projectDirectory: project, home: home, replacePolicy: .replaceSelectedDirectory)
        #expect(blockedLink.isEmpty)
        #expect(coordinator.failure?.code == "INSTALLATION_ERROR")
        #expect(try String(contentsOf: foreign.appendingPathComponent("SKILL.md"), encoding: .utf8) == "do not follow")
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: projectLink.path)) != nil)

        let refused = await coordinator.install(preview: preview, pluginID: "example-skills",
            authorization: try .init(home: home, product: .claude))
        #expect(refused == nil)
        #expect(coordinator.failure?.code == "INSTALLATION_ERROR")
        #expect(try String(contentsOf: skillFile, encoding: .utf8) == "old local skill")
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: selected.path)) == nil)

        let installed = await coordinator.install(preview: preview, pluginID: "example-skills", products: [.claude],
            home: home, replacePolicy: .replaceSelectedDirectory)
        let record = try #require(installed.first)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: selected.path)) != nil)
        #expect(try String(contentsOf: skillFile, encoding: .utf8).contains("# Sample"))
        #expect(try String(contentsOf: sibling.appendingPathComponent("SKILL.md"), encoding: .utf8) == "keep sibling")
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil)
        #expect(try String(contentsOf: outside.appendingPathComponent("KEEP.md"), encoding: .utf8) == "foreign target")
        try "user edit".write(to: record.installedURL.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        let registry = PluginRegistryStore(directory: home.appendingPathComponent("registry"), credentials: InMemoryCredentialStore())
        let plugins = PluginManagementModel(services: PluginManagementServices(registry: registry, installer: PluginInstaller(registry: registry)))
        await plugins.refresh()
        await coordinator.checkAutomaticUpdates(plugins: plugins)
        #expect(coordinator.status == "本机有修改，未覆盖。")
        #expect(try String(contentsOf: record.installedURL.appendingPathComponent("SKILL.md"), encoding: .utf8) == "user edit")
    }
}
