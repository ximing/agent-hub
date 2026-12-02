import AgentHubCore
import Foundation

/// The skill being installed. Slug, hub asset id on an external record, and other projects do not match.
public enum InstalledSkillIdentity: Equatable, Sendable {
    /// A library asset. Matches a hub revision or hub checkout of this asset id.
    case hubAsset(assetID: String)
    /// A marketplace skill. Matches this plugin id and external id.
    case externalSource(pluginID: String, externalID: String)
}

/// Checkbox defaults for the install sheets. Unchecking a product only changes the next install request.
public enum InstalledAgentChoice {
    /// Used when this skill is not currently present in the selected scope.
    public static let fallbackProducts: Set<LocalAgentProduct> = [.claude]

    /// Agents whose current target directory already contains this skill.
    ///
    /// A directory shared by several agents, as grouped by `InstallationAgentSelection.destinations`,
    /// counts for every agent that resolves there. A ledger row whose files are missing, unreadable,
    /// or not yet checked does not count: only `present` and `modified` are on disk.
    public static func installedProducts(
        records: [ManagedInstallationRecord],
        localStates: [String: InstallationLocalState],
        identity: InstalledSkillIdentity,
        home: URL,
        projectDirectory: URL?
    ) -> Set<LocalAgentProduct> {
        let presentRoots = Set(records.compactMap { record -> String? in
            guard matches(record, identity: identity),
                  matchesScope(record, projectDirectory: projectDirectory),
                  isOnDisk(record, localStates: localStates) else { return nil }
            return record.rootURL.standardizedFileURL.path
        })
        guard !presentRoots.isEmpty else { return [] }
        var installed = Set<LocalAgentProduct>()
        for product in LocalAgentProduct.allCases {
            guard let authorization = try? ManagedInstallationAuthorization(
                home: home, product: product, projectDirectory: projectDirectory
            ) else { continue }
            if presentRoots.contains(authorization.rootURL.standardizedFileURL.path) {
                installed.insert(product)
            }
        }
        return installed
    }

    public static func proposedProducts(installed: Set<LocalAgentProduct>) -> Set<LocalAgentProduct> {
        installed.isEmpty ? fallbackProducts : installed
    }

    public static func localStates(for integrity: [String: ManagedInstallationStatus]) -> [String: InstallationLocalState] {
        integrity.mapValues(InstallationLocalState.init)
    }

    private static func matches(_ record: ManagedInstallationRecord, identity: InstalledSkillIdentity) -> Bool {
        switch identity {
        case .hubAsset(let assetID):
            guard record.assetID == assetID else { return false }
            switch record.origin {
            case .hubRevision(let originAsset, _, _, _, _, _, _, _):
                return originAsset == assetID
            case .hubCheckout:
                return true
            case .externalPlugin:
                return false
            }
        case .externalSource(let pluginID, let externalID):
            guard case .externalPlugin(let plugin, let external, _, _, _, _) = record.origin else { return false }
            return plugin == pluginID && external == externalID
        }
    }

    private static func matchesScope(_ record: ManagedInstallationRecord, projectDirectory: URL?) -> Bool {
        switch (record.projectDirectory, projectDirectory) {
        case (nil, nil):
            return true
        case let (stored?, selected?):
            return stored.standardizedFileURL.path == selected.standardizedFileURL.path
        default:
            return false
        }
    }

    private static func isOnDisk(_ record: ManagedInstallationRecord, localStates: [String: InstallationLocalState]) -> Bool {
        switch localStates[record.id] {
        case .present, .modified:
            return true
        case .missing, .unreadable, .unknown, nil:
            return false
        }
    }
}

public extension InstallationLocalState {
    init(_ status: ManagedInstallationStatus) {
        switch status {
        case .intact: self = .present
        case .modified: self = .modified
        case .missing: self = .missing
        case .unreadable: self = .unreadable
        }
    }
}

/// Remembers a manual agent selection until the scope or project changes.
/// A later record refresh in the same context keeps that selection.
public struct InstalledAgentChoiceSession: Equatable, Sendable {
    private var override: Set<LocalAgentProduct>?
    private var overrideContext: String?

    public init() {}

    public func products(proposed: Set<LocalAgentProduct>, context: String) -> Set<LocalAgentProduct> {
        if let override, overrideContext == context { return override }
        return proposed
    }

    public mutating func userEdited(_ products: Set<LocalAgentProduct>, context: String) {
        override = products
        overrideContext = context
    }

    /// Drops a manual selection that belongs to a previous scope or project.
    /// An edit already recorded for `context` is kept, so a tap during the change is not discarded.
    public mutating func noteContext(_ context: String) {
        guard overrideContext == context else {
            override = nil
            overrideContext = nil
            return
        }
    }
}
