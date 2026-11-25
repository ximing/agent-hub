import AgentHubCore
import Foundation
import Observation

/// One process-lifetime snapshot drives both views. Authentication never owns this model.
@MainActor @Observable
public final class LocalInventoryModel {
    public private(set) var profiles: [LocalAgentProfile]
    public private(set) var roots: [InventoryRoot]
    public private(set) var projects: [InventoryProject]
    public private(set) var authorizedRootIDs: Set<String>
    public private(set) var additionalReadRoots: [URL]
    public private(set) var historyManifestURLs: [URL]
    public private(set) var startupIssues: [InventoryIssue] = []
    @ObservationIgnored private var managedInstallations: [ManagedInstallationRecord] = []
    @ObservationIgnored private var managedReadRoots: [URL] = []
    public private(set) var snapshot: LocalInventorySnapshot?
    public private(set) var index: LocalInventoryIndex?
    @ObservationIgnored private var projectionRevision: UInt64 = 0
    @ObservationIgnored private var cachedAssetProjection: (key: AssetProjectionKey, assets: [LocalAsset])?
    @ObservationIgnored private var cachedAgentProjection: (key: AssetProjectionKey, exposures: [AssetExposure])?
    private struct AssetProjectionKey: Equatable {
        let revision: UInt64
        let query: String
        let kind: String
        let project: String
        let profile: String?
        let source: String
        let status: String
    }
    public private(set) var isScanning = false
    public private(set) var scanProgress: InventoryScanProgress?
    public private(set) var activeRootID: String?
    public private(set) var failure: String?
    public var selectedAssetID: String?
    public var selectedInstanceID: String?
    public var selectedExposureID: String?
    public var selectedProfileID: String?
    public var projectFilter: String = "all"
    public var kindFilter: String = "all"
    public var sourceFilter: String = "all"
    public var statusFilter: String = "all"
    public var query = ""
    public var searchFocusRequest = 0
    public var presentsAuthorization = false
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let home: URL
    @ObservationIgnored private let applicationSupport: URL?
    @ObservationIgnored private var excludedProjectIDs: Set<String> = []
    @ObservationIgnored private var excludedHistoryManifestURLs: Set<URL> = []
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var task: Task<LocalInventorySnapshot, Never>?
    @ObservationIgnored private var hasRefreshed = false
    @ObservationIgnored private var startupTask: Task<InventoryStartupCatalog, Never>?
    @ObservationIgnored private var authorizationTask: Task<ReadOnlyInventoryAuthorization, Error>?
    @ObservationIgnored private let startupLoader: @Sendable (URL, URL?, [LocalAgentProfile], [InventoryProject]) async -> InventoryStartupCatalog
    public private(set) var preparationCanceled = false
    @ObservationIgnored private var assetReturnContext: AssetReturnContext?
    private struct AssetReturnContext {
        let assetID: String?
        let profileID: String?
        let query: String
        let project: String
        let kind: String
        let source: String
        let status: String
    }
    private static let preferenceKey = "hub.localInventory.authorization.v1"

    private struct Configuration: Codable {
        let profiles: [LocalAgentProfile]
        let roots: [InventoryRoot]
        let projects: [InventoryProject]
        let authorizedRootIDs: Set<String>
        let additionalReadRoots: [URL]
        let historyManifestURLs: [URL]?
        let automaticStartupVersion: Int?
        let excludedProjectIDs: Set<String>?
        let excludedHistoryManifestURLs: Set<URL>?
    }

    public init(defaults: UserDefaults? = .standard,
                home: URL = FileManager.default.homeDirectoryForCurrentUser,
                applicationSupport: URL? = nil,
                startupLoader: @escaping @Sendable (URL, URL?, [LocalAgentProfile], [InventoryProject]) async -> InventoryStartupCatalog = { home, state, profiles, projects in
                    InventoryStartupCatalog.make(home: home, applicationSupport: state, profiles: profiles, projects: projects)
                }) {
        self.defaults = defaults; self.home = home; self.applicationSupport = applicationSupport
        self.startupLoader = startupLoader
        let saved: Configuration? = (defaults?.data(forKey: Self.preferenceKey)).flatMap {
            try? JSONDecoder().decode(Configuration.self, from: $0)
        }
        // Initial composition is entirely in memory. Disk reads start only in the background refresh.
        let standard = InventoryCatalog.standard(home: home)
        let resolvedProfiles = saved?.profiles ?? standard.profiles
        let excludedProjects = saved?.excludedProjectIDs ?? []
        let resolvedProjects = (saved?.projects ?? []).filter { !excludedProjects.contains($0.id) }
        let resolvedRoots = resolvedProfiles.flatMap { InventoryCatalog.roots(profile: $0, projects: resolvedProjects, home: home) }
        profiles = resolvedProfiles; projects = resolvedProjects; roots = resolvedRoots
        excludedProjectIDs = excludedProjects
        excludedHistoryManifestURLs = saved?.excludedHistoryManifestURLs ?? []
        let currentIDs = Set(resolvedRoots.map(\.id))
        if let saved {
            let knownIDs = Set(saved.roots.map(\.id))
            if saved.automaticStartupVersion == nil, saved.authorizedRootIDs.isEmpty {
                // Build 6 required first-use selection; migrate that empty gate once.
                authorizedRootIDs = currentIDs
            } else {
                // Keep deliberate exclusions. Only newly known locations default to discovery.
                authorizedRootIDs = saved.authorizedRootIDs.intersection(currentIDs)
                    .union(currentIDs.subtracting(knownIDs))
            }
            additionalReadRoots = saved.additionalReadRoots
        } else {
            authorizedRootIDs = currentIDs
            additionalReadRoots = []
        }
        historyManifestURLs = saved?.historyManifestURLs ?? []
        persist()
    }

    public var authorizedRoots: [InventoryRoot] { roots.filter { authorizedRootIDs.contains($0.id) } }
    public var coverageSummary: String {
        if preparationCanceled { return snapshot == nil ? "已取消读取，可手动刷新" : "已取消刷新；保留上次结果" }
        if isScanning {
            if let snapshot, !snapshot.assets.isEmpty { return "正在刷新；下方保留上次扫描结果" }
            if let count = snapshot?.managementRecords.count, count > 0 { return "已有 \(count) 条安装记录，正在核验本机文件…" }
            return "正在读取本机资产…"
        }
        guard let snapshot else { return "正在准备本机记录与资产" }
        let assetCount = Set(snapshot.instances.filter { $0.state != .stale }.map(\.assetID)).count
        let suffix = snapshot.staleInstanceCount > 0 ? "，另有 \(snapshot.staleInstanceCount) 个位置待重新确认" : ""
        return "本轮确认 \(assetCount) 项资产、\(snapshot.confirmedInstanceCount) 个安装位置\(suffix)" + (snapshot.isComplete ? "" : "；部分范围未完成")
    }
    public var selectedAsset: LocalAsset? { selectedAssetID.flatMap { index?.assetsByID[$0] } }
    public var selectedProfile: LocalAgentProfile? { profiles.first { $0.id == selectedProfileID } }

    public func authorize(rootIDs: Set<String>) {
        invalidateConfiguration()
        authorizedRootIDs = rootIDs.intersection(Set(roots.map(\.id)))
        persist()
    }
    public func addReadRoot(_ directory: URL) {
        guard !additionalReadRoots.contains(directory) else { return }
        invalidateConfiguration(); additionalReadRoots.append(directory); persist()
    }
    public func revokeReadRoot(_ directory: URL) {
        invalidateConfiguration(); additionalReadRoots.removeAll { $0 == directory }; persist()
    }
    public func addHistoryManifest(_ file: URL) {
        guard !historyManifestURLs.contains(file) else { return }
        invalidateConfiguration(); excludedHistoryManifestURLs.remove(file)
        historyManifestURLs.append(file); persist()
    }
    public func removeHistoryManifest(_ file: URL) {
        invalidateConfiguration(); historyManifestURLs.removeAll { $0 == file }
        excludedHistoryManifestURLs.insert(file); persist()
    }
    /// Saved local project mappings are established locations, not cloud installation facts.
    public func addMappedProjectCandidates(from store: LocalCheckoutStore = .applicationSupport()) {
        do { for checkout in try store.checkouts() { addProject(URL(fileURLWithPath: checkout.directoryPath)) } }
        catch { failure = "本机项目映射无法读取；现有清单和用户目录未作修改。" }
    }
    public func addProfile(product: LocalAgentProduct, directory: URL, label: String? = nil, version: String? = nil) {
        let profile = LocalAgentProfile(product: product, label: label, configurationRoot: directory, version: version)
        guard !profiles.contains(where: { $0.id == profile.id }) else { return }
        invalidateConfiguration(); profiles.append(profile)
        let addedRoots = InventoryCatalog.roots(profile: profile, projects: projects, home: home)
        roots.append(contentsOf: addedRoots)
        authorizedRootIDs.formUnion(addedRoots.map(\.id))
        persist()
    }
    public func setProfileVersion(id: String, version: String?) {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        invalidateConfiguration(); profiles[index].version = version
        let oldRoots = roots.filter { $0.profileID == id }
        roots.removeAll { $0.profileID == id }
        let rebuilt = InventoryCatalog.roots(profile: profiles[index], projects: projects, home: home)
        roots.append(contentsOf: rebuilt)
        let approved = Set(oldRoots.filter { authorizedRootIDs.contains($0.id) }.map(\.id))
        authorizedRootIDs.formUnion(rebuilt.filter { approved.contains($0.id) }.map(\.id))
        persist()
    }
    public func addProject(_ directory: URL) {
        let project = InventoryProject(directory: directory)
        guard !projects.contains(where: { $0.id == project.id }) else { return }
        invalidateConfiguration(); projects.append(project); excludedProjectIDs.remove(project.id)
        let existingIDs = Set(roots.map(\.id))
        let addedRoots = profiles.flatMap {
            InventoryCatalog.roots(profile: $0, projects: [project], home: home)
        }.filter { !existingIDs.contains($0.id) }
        roots.append(contentsOf: addedRoots); authorizedRootIDs.formUnion(addedRoots.map(\.id))
        persist()
    }
    public func removeProject(id: String) {
        invalidateConfiguration(); projects.removeAll { $0.id == id }; excludedProjectIDs.insert(id)
        let removed = Set(roots.filter { $0.scope.projectID == id }.map(\.id))
        roots.removeAll { removed.contains($0.id) }; authorizedRootIDs.subtract(removed)
        if projectFilter == id { projectFilter = "all" }; persist()
    }
    public func removeProfile(id: String) {
        invalidateConfiguration(); profiles.removeAll { $0.id == id }
        let removed = Set(roots.filter { $0.profileID == id }.map(\.id))
        roots.removeAll { removed.contains($0.id) }; authorizedRootIDs.subtract(removed)
        if selectedProfileID == id { selectedProfileID = nil }; persist()
    }
    public func refreshIfNeeded() async {
        guard !hasRefreshed else { return }
        hasRefreshed = true
        await refresh()
    }
    public func refresh() async {
        task?.cancel(); startupTask?.cancel(); authorizationTask?.cancel(); generation &+= 1
        let request = generation
        isScanning = true; preparationCanceled = false; failure = nil; scanProgress = nil; activeRootID = nil
        let loader = startupLoader, home = home, state = applicationSupport
        let requestedProfiles = profiles, requestedProjects = projects
        let startup = Task.detached(priority: .utility) {
            await loader(home, state, requestedProfiles, requestedProjects)
        }
        startupTask = startup
        let catalog = await startup.value
        guard generation == request else { return }
        startupTask = nil
        guard !startup.isCancelled else { isScanning = false; return }
        applyAutomaticInputs(catalog)
        let chosenRoots = authorizedRoots
        guard !chosenRoots.isEmpty || !historyManifestURLs.isEmpty else {
            let empty = LocalInventorySnapshot(generation: request, profiles: profiles)
            index = LocalInventoryIndex(snapshot: empty); snapshot = empty; projectionRevision &+= 1; cachedAssetProjection = nil; cachedAgentProjection = nil
            isScanning = false; task = nil; activeRootID = nil; scanProgress = nil; failure = nil
            return
        }
        let readRoots = chosenRoots.map(\.directory) + additionalReadRoots + historyManifestURLs + managedReadRoots
        let preparingAuthorization = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            return try ReadOnlyInventoryAuthorization(roots: readRoots)
        }
        authorizationTask = preparingAuthorization
        let authorization: ReadOnlyInventoryAuthorization
        do { authorization = try await preparingAuthorization.value }
        catch {
            guard generation == request else { return }
            isScanning = false; task = nil; authorizationTask = nil
            failure = "无法建立只读目录授权，请调整发现设置。"; return
        }
        guard generation == request, !preparingAuthorization.isCancelled else { return }
        authorizationTask = nil
        let profiles = profiles, previous = snapshot
        let managementSources = historyManifestURLs.map { InventoryCatalog.managementSource(manifestURL: $0, roots: chosenRoots, profiles: profiles) }
        if !managementSources.isEmpty, previous == nil {
            // Existing installation records appear before metadata checks across asset roots.
            let recordsTask = Task.detached(priority: .userInitiated) {
                await LocalAssetInventoryReader().scan(profiles: profiles, roots: [], authorization: authorization,
                    generation: request, managementSources: managementSources)
            }
            task = recordsTask
            let records = await recordsTask.value
            guard generation == request else { return }
            guard await publish(records, request: request) else { return }
            if recordsTask.isCancelled { isScanning = false; task = nil; return }
        }
        let scan = Task.detached(priority: .userInitiated) {
            await LocalAssetInventoryReader().scan(profiles: profiles, roots: chosenRoots,
                authorization: authorization, generation: request, previous: previous, managementSources: managementSources,
                onProgress: { [weak self] update in
                    Task { @MainActor [weak self] in self?.receiveProgress(update) }
                })
        }
        task = scan
        let result = await scan.value
        guard generation == request else { return }
        guard await publish(result, request: request) else { return }
        isScanning = false; task = nil; activeRootID = nil
        // Stable IDs retain selection. A removed position stays selected and shows an explanation.
    }
    private func publish(_ result: LocalInventorySnapshot, request: UInt64) async -> Bool {
        let records = managedInstallations
        let projection = await Task.detached(priority: .utility) {
            let annotated = ManagedInventoryFacts.annotating(result, records: records)
            return (annotated, LocalInventoryIndex(snapshot: annotated))
        }.value
        let result = projection.0, built = projection.1
        guard generation == request else { return false }
        index = built; snapshot = result; projectionRevision &+= 1; cachedAssetProjection = nil; cachedAgentProjection = nil
        return true
    }
    public func instances(for assetID: String) -> [InstalledAssetInstance] { index?.instancesByAsset[assetID] ?? [] }
    public func exposures(for instanceID: String) -> [AssetExposure] { index?.exposuresByInstance[instanceID] ?? [] }
    public var sourceOptions: [String] { index?.sources ?? [] }
    public func hasSameNameCopy(_ assetID: String) -> Bool { index?.duplicateAssetIDs.contains(assetID) == true }
    public func cancel() {
        task?.cancel()
        if startupTask != nil || authorizationTask != nil {
            startupTask?.cancel(); startupTask = nil; authorizationTask?.cancel(); authorizationTask = nil
            generation &+= 1; isScanning = false; preparationCanceled = true
        }
    }
    private func applyAutomaticInputs(_ startup: InventoryStartupCatalog) {
        let allowedProjects = startup.projects.filter { !excludedProjectIDs.contains($0.id) }
        managedInstallations = startup.managedInstallations
        let managed = ManagedInventoryFacts.locations(records: managedInstallations, projects: allowedProjects)
        managedReadRoots = managed.readRoots
        for profile in managed.profiles where !profiles.contains(where: { $0.id == profile.id }) { profiles.append(profile) }
        let currentProfiles = profiles
        var updatedRoots = currentProfiles.flatMap {
            InventoryCatalog.roots(profile: $0, projects: allowedProjects, home: home)
        }
        for root in managed.roots where !updatedRoots.contains(where: { $0.id == root.id }) { updatedRoots.append(root) }
        let knownIDs = Set(roots.map(\.id)), updatedIDs = Set(updatedRoots.map(\.id))
        let changed = projects != allowedProjects || roots != updatedRoots
        projects = allowedProjects; roots = updatedRoots
        authorizedRootIDs = authorizedRootIDs.intersection(updatedIDs).union(updatedIDs.subtracting(knownIDs))
        var addedManifest = false
        for source in startup.managementSources where !excludedHistoryManifestURLs.contains(source.manifestURL) {
            if !historyManifestURLs.contains(source.manifestURL) {
                historyManifestURLs.append(source.manifestURL); addedManifest = true
            }
        }
        startupIssues = startup.issues
        if changed || addedManifest { persist() }
    }
    private func receiveProgress(_ update: InventoryScanProgress) {
        guard generation == update.generation, isScanning,
              update.completed >= (scanProgress?.completed ?? 0) else { return }
        scanProgress = update
        if update.phase == .started { activeRootID = update.rootID }
        else if activeRootID == update.rootID { activeRootID = nil }
    }
    private func invalidateConfiguration() {
        task?.cancel(); task = nil; startupTask?.cancel(); startupTask = nil
        authorizationTask?.cancel(); authorizationTask = nil; generation &+= 1; isScanning = false
        scanProgress = nil; activeRootID = nil
        // Revocation must remove old readable facts immediately, rather than retain unauthorized paths.
        snapshot = nil; index = nil; projectionRevision &+= 1; cachedAssetProjection = nil; cachedAgentProjection = nil; hasRefreshed = false
    }
    private func persist() {
        let config = Configuration(profiles: profiles, roots: roots, projects: projects,
            authorizedRootIDs: authorizedRootIDs, additionalReadRoots: additionalReadRoots, historyManifestURLs: historyManifestURLs,
            automaticStartupVersion: 1, excludedProjectIDs: excludedProjectIDs,
            excludedHistoryManifestURLs: excludedHistoryManifestURLs)
        do { defaults?.set(try JSONEncoder().encode(config), forKey: Self.preferenceKey) }
        catch { failure = "授权设置未保存；当前窗口仍可使用，重启后需重新选择范围。" }
    }

    public var unmatchedInstallationRecords: [InventoryManagementRecord] {
        guard let snapshot else { return [] }
        return snapshot.managementRecords.filter { record in
            record.instanceID == nil && (query.isEmpty || record.entryURL.path.localizedCaseInsensitiveContains(query)
                || record.message.localizedCaseInsensitiveContains(query))
        }
    }

    public var filteredAssets: [LocalAsset] {
        guard let snapshot else { return [] }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = AssetProjectionKey(revision: projectionRevision, query: text, kind: kindFilter,
            project: projectFilter, profile: selectedProfileID, source: sourceFilter, status: statusFilter)
        if let cachedAssetProjection, cachedAssetProjection.key == key { return cachedAssetProjection.assets }
        let projected = snapshot.assets.filter { asset in
            let instances = index?.instancesByAsset[asset.id] ?? []
            let exposures = index?.exposuresByAsset[asset.id] ?? []
            guard kindFilter == "all" || asset.kind.rawValue == kindFilter else { return false }
            guard projectFilter == "all" || exposures.contains(where: { scopeMatches($0) }) else { return false }
            guard selectedProfileID == nil || exposures.contains(where: { $0.profileID == selectedProfileID }) else { return false }
            guard sourceFilter == "all" || instances.contains(where: { $0.source == sourceFilter }) else { return false }
            guard statusFilter != "issues" || instances.contains(where: { $0.state != .present }) || exposures.contains(where: { $0.visibility == .unresolved }) else { return false }
            guard statusFilter != "stale" || instances.contains(where: { $0.state == .stale }) else { return false }
            guard statusFilter != "duplicate" || hasSameNameCopy(asset.id) else { return false }
            guard !text.isEmpty else { return true }
            let agentNames = profiles.filter { profile in exposures.contains { $0.profileID == profile.id } }.map(\.label)
            return ([asset.name, asset.summary] + instances.map { $0.entityURL.path } + exposures.map { $0.entryURL.path } + agentNames).contains { $0.localizedCaseInsensitiveContains(text) }
        }
        cachedAssetProjection = (key, projected)
        return projected
    }
    public func scopeMatches(_ exposure: AssetExposure, inheritGlobal: Bool = false) -> Bool {
        if projectFilter == "all" { return true }
        if projectFilter == "global" { return exposure.scope.projectID == nil }
        return exposure.scope.projectID == projectFilter || (inheritGlobal && exposure.scope.projectID == nil)
    }
    public var agentExposures: [AssetExposure] {
        guard let index, let selectedProfileID else { return [] }
        let key = AssetProjectionKey(revision: projectionRevision, query: query, kind: kindFilter,
            project: projectFilter, profile: selectedProfileID, source: sourceFilter, status: statusFilter)
        if let cachedAgentProjection, cachedAgentProjection.key == key { return cachedAgentProjection.exposures }
        let entries = index.exposuresByProfile[selectedProfileID] ?? []
        let projected: [AssetExposure]
        if query.isEmpty, kindFilter == "all" {
            projected = entries.filter { scopeMatches($0, inheritGlobal: true) }
        } else {
            let matchingAssets = Set(filteredAssetsIgnoringProfileAndScope.map(\.id))
            let matchingInstances = Set(matchingAssets.flatMap { index.instancesByAsset[$0] ?? [] }.map(\.id))
            projected = entries.filter {
                scopeMatches($0, inheritGlobal: true) &&
                ($0.instanceID.map { matchingInstances.contains($0) } ??
                    (kindFilter == "all" && (query.isEmpty || $0.entryURL.path.localizedCaseInsensitiveContains(query)
                        || $0.linkTarget?.localizedCaseInsensitiveContains(query) == true)))
            }
        }
        cachedAgentProjection = (key, projected)
        return projected
    }
    private var filteredAssetsIgnoringProfileAndScope: [LocalAsset] {
        guard let snapshot else { return [] }
        return snapshot.assets.filter { asset in
            (kindFilter == "all" || asset.kind.rawValue == kindFilter) &&
            (query.isEmpty || asset.name.localizedCaseInsensitiveContains(query) || asset.summary.localizedCaseInsensitiveContains(query) ||
             instances(for: asset.id).contains { $0.entityURL.path.localizedCaseInsensitiveContains(query) || exposures(for: $0.id).contains { $0.entryURL.path.localizedCaseInsensitiveContains(query) } })
        }
    }
    public func selectAsset(id: String, instanceID: String? = nil, exposureID: String? = nil) {
        selectedAssetID = id; selectedInstanceID = instanceID; selectedExposureID = exposureID
    }
    public func showAgent(for exposure: AssetExposure) {
        let assetID = exposure.instanceID.flatMap { index?.instancesByID[$0]?.assetID }
        assetReturnContext = AssetReturnContext(assetID: assetID, profileID: selectedProfileID,
            query: query, project: projectFilter, kind: kindFilter, source: sourceFilter, status: statusFilter)
        query = ""; kindFilter = "all"; sourceFilter = "all"; statusFilter = "all"
        selectedProfileID = exposure.profileID
        projectFilter = exposure.scope.projectID ?? "global"
        selectedExposureID = exposure.id; selectedInstanceID = exposure.instanceID
    }
    public func showAsset(for exposure: AssetExposure) {
        guard let instanceID = exposure.instanceID,
              let instance = index?.instancesByID[instanceID] else { return }
        selectAsset(id: instance.assetID, instanceID: instanceID, exposureID: exposure.id)
        if let previous = assetReturnContext, previous.assetID == instance.assetID {
            query = previous.query; kindFilter = previous.kind; projectFilter = previous.project
            selectedProfileID = previous.profileID; sourceFilter = previous.source; statusFilter = previous.status
        } else {
            query = ""; kindFilter = "all"; projectFilter = "all"; selectedProfileID = nil
            sourceFilter = "all"; statusFilter = "all"
        }
        assetReturnContext = nil
    }
}
