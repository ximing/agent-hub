import Foundation

/// The same asset filter the app list uses. `present` and `discoverable` are extra CLI statuses.
public struct InventoryViewFilter: Equatable, Sendable {
    public var query: String
    public var kind: String
    public var project: String
    public var profileID: String?
    public var source: String
    public var status: String
    public var profiles: [LocalAgentProfile]

    public init(query: String = "", kind: String = "all", project: String = "all", profileID: String? = nil,
                source: String = "all", status: String = "all", profiles: [LocalAgentProfile] = []) {
        self.query = query
        self.kind = kind
        self.project = project
        self.profileID = profileID
        self.source = source
        self.status = status
        self.profiles = profiles
    }
}

public enum InventoryProjection {
    public static func scopeMatches(_ exposure: AssetExposure, project: String, inheritGlobal: Bool) -> Bool {
        if project == "all" { return true }
        if project == "global" { return exposure.scope.projectID == nil }
        return exposure.scope.projectID == project || (inheritGlobal && exposure.scope.projectID == nil)
    }

    public static func assets(snapshot: LocalInventorySnapshot, index: LocalInventoryIndex, filter: InventoryViewFilter, duplicateIDs: Set<String>) -> [LocalAsset] {
        let text = filter.query.trimmingCharacters(in: .whitespacesAndNewlines)
        return snapshot.assets.filter { asset in
            let instances = index.instancesByAsset[asset.id] ?? []
            let exposures = index.exposuresByAsset[asset.id] ?? []
            guard filter.kind == "all" || asset.kind.rawValue == filter.kind else { return false }
            guard filter.project == "all" || exposures.contains(where: { scopeMatches($0, project: filter.project, inheritGlobal: false) }) else { return false }
            guard filter.profileID == nil || exposures.contains(where: { $0.profileID == filter.profileID }) else { return false }
            guard filter.source == "all" || instances.contains(where: { $0.source == filter.source }) else { return false }
            guard filter.status != "issues" || instances.contains(where: { $0.state != .present }) || exposures.contains(where: { $0.visibility == .unresolved }) else { return false }
            guard filter.status != "stale" || instances.contains(where: { $0.state == .stale }) else { return false }
            guard filter.status != "duplicate" || duplicateIDs.contains(asset.id) else { return false }
            guard filter.status != "present" || instances.contains(where: { $0.state == .present }) else { return false }
            guard filter.status != "discoverable" || exposures.contains(where: { $0.visibility == .discoverable }) else { return false }
            guard !text.isEmpty else { return true }
            let agentNames = filter.profiles.filter { profile in exposures.contains { $0.profileID == profile.id } }.map(\.label)
            return ([asset.name, asset.summary] + instances.map(\.entityURL.path) + exposures.map(\.entryURL.path) + agentNames)
                .contains { $0.localizedCaseInsensitiveContains(text) }
        }
    }

    public static func agentExposures(snapshot: LocalInventorySnapshot, index: LocalInventoryIndex, filter: InventoryViewFilter) -> [AssetExposure] {
        guard let profileID = filter.profileID else { return [] }
        let entries = index.exposuresByProfile[profileID] ?? []
        let text = filter.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty, filter.kind == "all" {
            return entries.filter { scopeMatches($0, project: filter.project, inheritGlobal: true) }
        }
        let matchingAssets = Set(snapshot.assets.filter { asset in
            (filter.kind == "all" || asset.kind.rawValue == filter.kind) &&
            (text.isEmpty || asset.name.localizedCaseInsensitiveContains(text) || asset.summary.localizedCaseInsensitiveContains(text) ||
             (index.instancesByAsset[asset.id] ?? []).contains { instance in
                 instance.entityURL.path.localizedCaseInsensitiveContains(text) ||
                 (index.exposuresByInstance[instance.id] ?? []).contains { $0.entryURL.path.localizedCaseInsensitiveContains(text) }
             })
        }.map(\.id))
        let matchingInstances = Set(matchingAssets.flatMap { index.instancesByAsset[$0] ?? [] }.map(\.id))
        return entries.filter {
            scopeMatches($0, project: filter.project, inheritGlobal: true) &&
            ($0.instanceID.map { matchingInstances.contains($0) } ??
                (filter.kind == "all" && (text.isEmpty || $0.entryURL.path.localizedCaseInsensitiveContains(text)
                    || $0.linkTarget?.localizedCaseInsensitiveContains(text) == true)))
        }
    }
}
