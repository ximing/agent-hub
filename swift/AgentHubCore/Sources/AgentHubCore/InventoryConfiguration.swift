import Foundation

/// In-memory inventory authorization. Roots are derived from profiles and projects; they are not an upload.
public struct InventoryEditableState: Equatable, Sendable {
    public var profiles: [LocalAgentProfile]
    public var projects: [InventoryProject]
    public var roots: [InventoryRoot]
    public var authorizedRootIDs: Set<String>
    public var additionalReadRoots: [URL]
    public var historyManifestURLs: [URL]
    public var excludedProjectIDs: Set<String>
    public var excludedHistoryManifestURLs: Set<URL>
    public var selectedProfileID: String?
    public var projectFilter: String

    public init(profiles: [LocalAgentProfile] = [], projects: [InventoryProject] = [], roots: [InventoryRoot] = [],
                authorizedRootIDs: Set<String> = [], additionalReadRoots: [URL] = [], historyManifestURLs: [URL] = [],
                excludedProjectIDs: Set<String> = [], excludedHistoryManifestURLs: Set<URL> = [],
                selectedProfileID: String? = nil, projectFilter: String = "all") {
        self.profiles = profiles
        self.projects = projects
        self.roots = roots
        self.authorizedRootIDs = authorizedRootIDs
        self.additionalReadRoots = additionalReadRoots
        self.historyManifestURLs = historyManifestURLs
        self.excludedProjectIDs = excludedProjectIDs
        self.excludedHistoryManifestURLs = excludedHistoryManifestURLs
        self.selectedProfileID = selectedProfileID
        self.projectFilter = projectFilter
    }

    public var authorizedRoots: [InventoryRoot] { roots.filter { authorizedRootIDs.contains($0.id) } }
}

public enum InventoryConfigurationEditor {
    public static func authorize(_ state: inout InventoryEditableState, rootIDs: Set<String>) {
        state.authorizedRootIDs = rootIDs.intersection(Set(state.roots.map(\.id)))
    }

    public static func addReadRoot(_ state: inout InventoryEditableState, directory: URL) {
        guard !state.additionalReadRoots.contains(directory) else { return }
        state.additionalReadRoots.append(directory)
    }

    public static func revokeReadRoot(_ state: inout InventoryEditableState, directory: URL) {
        state.additionalReadRoots.removeAll { $0 == directory }
    }

    public static func addHistoryManifest(_ state: inout InventoryEditableState, file: URL) {
        guard !state.historyManifestURLs.contains(file) else { return }
        state.excludedHistoryManifestURLs.remove(file)
        state.historyManifestURLs.append(file)
    }

    public static func removeHistoryManifest(_ state: inout InventoryEditableState, file: URL) {
        state.historyManifestURLs.removeAll { $0 == file }
        state.excludedHistoryManifestURLs.insert(file)
    }

    /// `authorizeNewRoots` is true for the app's existing discovery. The CLI passes false.
    public static func addProfile(_ state: inout InventoryEditableState, product: LocalAgentProduct, directory: URL,
                                  label: String? = nil, version: String? = nil, home: URL, authorizeNewRoots: Bool) {
        let profile = LocalAgentProfile(product: product, label: label, configurationRoot: directory, version: version)
        guard !state.profiles.contains(where: { $0.id == profile.id }) else { return }
        state.profiles.append(profile)
        let added = InventoryCatalog.roots(profile: profile, projects: state.projects, home: home)
        state.roots.append(contentsOf: added)
        if authorizeNewRoots { state.authorizedRootIDs.formUnion(added.map(\.id)) }
    }

    public static func setProfileVersion(_ state: inout InventoryEditableState, id: String, version: String?, home: URL) {
        guard let index = state.profiles.firstIndex(where: { $0.id == id }) else { return }
        state.profiles[index].version = version
        let oldRoots = state.roots.filter { $0.profileID == id }
        state.roots.removeAll { $0.profileID == id }
        let rebuilt = InventoryCatalog.roots(profile: state.profiles[index], projects: state.projects, home: home)
        state.roots.append(contentsOf: rebuilt)
        let approved = Set(oldRoots.filter { state.authorizedRootIDs.contains($0.id) }.map(\.id))
        state.authorizedRootIDs.formUnion(rebuilt.filter { approved.contains($0.id) }.map(\.id))
    }

    public static func addProject(_ state: inout InventoryEditableState, directory: URL, home: URL, authorizeNewRoots: Bool) {
        let project = InventoryProject(directory: directory)
        guard !state.projects.contains(where: { $0.id == project.id }) else { return }
        state.projects.append(project)
        state.excludedProjectIDs.remove(project.id)
        let existingIDs = Set(state.roots.map(\.id))
        let added = state.profiles.flatMap {
            InventoryCatalog.roots(profile: $0, projects: [project], home: home)
        }.filter { !existingIDs.contains($0.id) }
        state.roots.append(contentsOf: added)
        if authorizeNewRoots { state.authorizedRootIDs.formUnion(added.map(\.id)) }
    }

    public static func removeProject(_ state: inout InventoryEditableState, id: String) {
        state.projects.removeAll { $0.id == id }
        state.excludedProjectIDs.insert(id)
        let removed = Set(state.roots.filter { $0.scope.projectID == id }.map(\.id))
        state.roots.removeAll { removed.contains($0.id) }
        state.authorizedRootIDs.subtract(removed)
        if state.projectFilter == id { state.projectFilter = "all" }
    }

    public static func removeProfile(_ state: inout InventoryEditableState, id: String) {
        state.profiles.removeAll { $0.id == id }
        let removed = Set(state.roots.filter { $0.profileID == id }.map(\.id))
        state.roots.removeAll { removed.contains($0.id) }
        state.authorizedRootIDs.subtract(removed)
        if state.selectedProfileID == id { state.selectedProfileID = nil }
    }

    /// Rebuilds roots from profiles and projects. Ids that were not already authorized stay unauthorized.
    public static func rebuilt(profiles: [LocalAgentProfile], projects: [InventoryProject], authorizedRootIDs: Set<String>,
                               additionalReadRoots: [URL], historyManifestURLs: [URL], excludedProjectIDs: Set<String>,
                               excludedHistoryManifestURLs: Set<URL>, home: URL) -> InventoryEditableState {
        let keptProjects = projects.filter { !excludedProjectIDs.contains($0.id) }
        let roots = profiles.flatMap { InventoryCatalog.roots(profile: $0, projects: keptProjects, home: home) }
        let known = Set(roots.map(\.id))
        return InventoryEditableState(
            profiles: profiles, projects: keptProjects, roots: roots,
            authorizedRootIDs: authorizedRootIDs.intersection(known),
            additionalReadRoots: additionalReadRoots, historyManifestURLs: historyManifestURLs,
            excludedProjectIDs: excludedProjectIDs, excludedHistoryManifestURLs: excludedHistoryManifestURLs
        )
    }
}

public enum InventoryConfigurationError: Error, Equatable {
    case corrupt
    case unsafe
    case unreadable
    case unknownProduct(String)
}

/// CLI inventory file. Missing means an empty configuration, not the app's UserDefaults.
public struct InventoryConfigurationStore: Sendable {
    public var file: URL
    public init(file: URL) { self.file = file }

    public func load(home: URL) throws -> InventoryEditableState {
        let data: Data?
        do { data = try CLIStateFile.read(file) }
        catch let error as CLIConfigurationError {
            switch error {
            case .unsafeLocation, .unsafePermissions: throw InventoryConfigurationError.unsafe
            case .corrupt, .unknownSchema, .secretField, .unknownField, .invalidServiceURL: throw InventoryConfigurationError.corrupt
            case .unreadable: throw InventoryConfigurationError.unreadable
            }
        } catch { throw InventoryConfigurationError.unreadable }
        guard let data else { return InventoryEditableState() }
        let body: InventoryConfigurationFile
        do { body = try JSONDecoder().decode(InventoryConfigurationFile.self, from: data) }
        catch { throw InventoryConfigurationError.corrupt }
        guard body.schemaVersion == 1 else { throw InventoryConfigurationError.corrupt }
        return InventoryConfigurationEditor.rebuilt(
            profiles: body.profiles, projects: body.projects, authorizedRootIDs: Set(body.authorizedRootIDs),
            additionalReadRoots: body.additionalReadRoots, historyManifestURLs: body.historyManifestURLs,
            excludedProjectIDs: Set(body.excludedProjectIDs),
            excludedHistoryManifestURLs: Set(body.excludedHistoryManifestURLs), home: home
        )
    }

    /// Reads, edits and writes while the directory lock is held. A caller cannot replace the file with a snapshot it loaded earlier.
    public func mutate(home: URL, _ body: (inout InventoryEditableState) throws -> Void) throws {
        let directory = file.deletingLastPathComponent()
        try translate { try CLIStateFile.ensurePrivateDirectory(directory) }
        let lock = try translateLock { try CLIStateLock.acquire(directory: directory) }
        defer { lock.release() }
        var state = try load(home: home)
        try body(&state)
        try writeUnlocked(state)
    }

    private func writeUnlocked(_ state: InventoryEditableState) throws {
        let body = InventoryConfigurationFile(
            schemaVersion: 1, profiles: state.profiles, projects: state.projects,
            authorizedRootIDs: state.authorizedRootIDs.sorted(),
            additionalReadRoots: state.additionalReadRoots, historyManifestURLs: state.historyManifestURLs,
            excludedProjectIDs: state.excludedProjectIDs.sorted(),
            excludedHistoryManifestURLs: Array(state.excludedHistoryManifestURLs)
        )
        let data: Data
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            data = try encoder.encode(body)
        } catch { throw InventoryConfigurationError.corrupt }
        try translate { try CLIStateFile.writeUnlocked(data, to: file) }
    }

    private func translate(_ body: () throws -> Void) throws {
        do { try body() }
        catch let error as CLIConfigurationError { throw Self.configurationError(error) }
        catch let error as InventoryConfigurationError { throw error }
        catch { throw InventoryConfigurationError.unreadable }
    }

    private func translateLock(_ body: () throws -> CLIStateLock) throws -> CLIStateLock {
        do { return try body() }
        catch let error as CLIConfigurationError { throw Self.configurationError(error) }
        catch { throw InventoryConfigurationError.unreadable }
    }

    private static func configurationError(_ error: CLIConfigurationError) -> InventoryConfigurationError {
        switch error {
        case .unsafeLocation, .unsafePermissions: return .unsafe
        case .corrupt, .unknownSchema, .secretField, .unknownField, .invalidServiceURL: return .corrupt
        case .unreadable: return .unreadable
        }
    }
}

struct InventoryConfigurationFile: Codable {
    var schemaVersion: Int
    var profiles: [LocalAgentProfile]
    var projects: [InventoryProject]
    var authorizedRootIDs: [String]
    var additionalReadRoots: [URL]
    var historyManifestURLs: [URL]
    var excludedProjectIDs: [String]
    var excludedHistoryManifestURLs: [URL]
}

public struct InventoryScanOutcome: Sendable {
    public var snapshot: LocalInventorySnapshot
    public var index: LocalInventoryIndex
    /// False when no root was authorized. The scanner did not walk the disk.
    public var scanned: Bool
    public var authorizedRootCount: Int
}

/// Reads only authorized roots. It has no write API.
public enum InventoryScanService {
    public static func scan(home: URL, state: InventoryEditableState, generation: UInt64 = 1) async -> InventoryScanOutcome {
        let chosen = state.authorizedRoots
        let history = state.historyManifestURLs
        if chosen.isEmpty && history.isEmpty {
            let empty = LocalInventorySnapshot(generation: generation, profiles: state.profiles)
            return InventoryScanOutcome(snapshot: empty, index: LocalInventoryIndex(snapshot: empty), scanned: false, authorizedRootCount: 0)
        }
        let urls = chosen.map(\.directory) + state.additionalReadRoots + history
        guard let authorization = try? ReadOnlyInventoryAuthorization(roots: urls) else {
            let empty = LocalInventorySnapshot(generation: generation, profiles: state.profiles)
            return InventoryScanOutcome(snapshot: empty, index: LocalInventoryIndex(snapshot: empty), scanned: false, authorizedRootCount: chosen.count)
        }
        let sources = history.map { InventoryCatalog.managementSource(manifestURL: $0, roots: chosen, profiles: state.profiles) }
        let snapshot = await LocalAssetInventoryReader().scan(
            profiles: state.profiles, roots: chosen, authorization: authorization,
            generation: generation, managementSources: sources
        )
        return InventoryScanOutcome(
            snapshot: snapshot, index: LocalInventoryIndex(snapshot: snapshot),
            scanned: true, authorizedRootCount: chosen.count
        )
    }
}
