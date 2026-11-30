import Darwin
import Foundation

/// Installation records supply known locations and provenance, never substitute
/// for observed files or create inventory instances, readers, or ownership.
public enum ManagedInventoryFacts {
    public static func locations(records: [ManagedInstallationRecord], projects: [InventoryProject])
        -> (profiles: [LocalAgentProfile], roots: [InventoryRoot], readRoots: [URL]) {
        var profiles: [LocalAgentProfile] = [], roots: [InventoryRoot] = [], readRoots: [URL] = []
        for record in records {
            if let directory = record.projectDirectory,
               !projects.contains(where: { $0.directory.standardizedFileURL.path == directory.standardizedFileURL.path }) { continue }
            let profile = LocalAgentProfile(product: record.product, configurationRoot: record.configurationRoot)
            if !profiles.contains(where: { $0.id == profile.id }) { profiles.append(profile) }
            let relevantProjects = record.projectDirectory.map { [InventoryProject(directory: $0)] } ?? []
            let catalog = InventoryCatalog.roots(profile: profile, projects: relevantProjects, home: record.homeDirectory)
            // Include the exact installed directory or its required manifest adapter.
            for root in catalog where root.directory.standardizedFileURL.path == record.rootURL.standardizedFileURL.path ||
                (record.product == .antigravity && record.projectDirectory == nil && root.format == .antigravityManifest) {
                guard root.scope.projectID == nil || projects.contains(where: { $0.id == root.scope.projectID }) else { continue }
                if !roots.contains(where: { $0.id == root.id }) { roots.append(root) }
            }
            if record.origin == .hubCheckout,
               !roots.contains(where: { $0.profileID == profile.id && $0.directory.standardizedFileURL.path == record.rootURL.standardizedFileURL.path }) {
                roots.append(InventoryRoot(profileID: profile.id, scope: record.scope, directory: record.rootURL,
                    format: .skills, ruleEvidence: "用户明确选择的已纳管 Skill 入口；客户端进程未运行"))
            }
            // Manifest adapters may read only this already selected installation root.
            if !readRoots.contains(record.rootURL) { readRoots.append(record.rootURL) }
            if let central = record.centralEntityURL, !readRoots.contains(central) { readRoots.append(central) }
        }
        return (profiles, roots, readRoots)
    }

    public static func annotating(_ snapshot: LocalInventorySnapshot, records: [ManagedInstallationRecord]) -> LocalInventorySnapshot {
        var result = snapshot
        for index in result.instances.indices {
            let instance = result.instances[index]
            guard instance.state != .stale else { continue }
            let match = records.contains { record in
                let identity = record.filesystemIdentity
                let device = Int32(bitPattern: UInt32(truncatingIfNeeded: identity.device))
                let physicalID = "\(device):\(identity.inode):\(identity.mode & UInt32(S_IFMT))"
                return instance.entityURL.standardizedFileURL.path == (record.centralEntityURL ?? record.entityURL).standardizedFileURL.path &&
                    instance.physicalIdentity == physicalID
            }
            if match { result.instances[index].source = "Agent Hub 管理（本机安装记录）" }
        }
        return result
    }
}
