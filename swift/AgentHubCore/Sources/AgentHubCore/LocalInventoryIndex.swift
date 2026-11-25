import Foundation

/// Build once off the UI executor and publish alongside its immutable snapshot.
/// Each asset, instance and exposure is visited once. This index does not infer
/// ownership, merge same-name copies, or read/hash any asset content.
public struct LocalInventoryIndex: Sendable {
    public let assetsByID: [String: LocalAsset]
    public let instancesByID: [String: InstalledAssetInstance]
    public let instancesByAsset: [String: [InstalledAssetInstance]]
    public let exposuresByInstance: [String: [AssetExposure]]
    public let exposuresByAsset: [String: [AssetExposure]]
    public let exposuresByProfile: [String: [AssetExposure]]
    /// Same kind/name with distinct asset IDs: similarity only, never identity.
    public let duplicateAssetIDs: Set<String>
    public let confirmedInstanceIDs: Set<String>
    /// Distinct labels in first-observed order; callers may sort once for display.
    public let sources: [String]

    public init(snapshot: LocalInventorySnapshot) {
        var assetsByID: [String: LocalAsset] = [:]
        var instancesByID: [String: InstalledAssetInstance] = [:]
        var instancesByAsset: [String: [InstalledAssetInstance]] = [:]
        var exposuresByInstance: [String: [AssetExposure]] = [:]
        var exposuresByAsset: [String: [AssetExposure]] = [:]
        var exposuresByProfile: [String: [AssetExposure]] = [:]
        var duplicateAssetIDs: Set<String> = []
        var confirmedInstanceIDs: Set<String> = []
        var sources: [String] = []
        var seenSources = Set<String>()
        var firstAssetByName: [Data: String] = [:]

        for asset in snapshot.assets {
            assetsByID[asset.id] = asset
            // Raw UTF-8 keeps identity-sensitive NFC/NFD spellings separate. The
            // kind prefix prevents a Command and a Skill sharing a display name
            // from being labeled as independent copies of the same native type.
            var key = Data(asset.kind.rawValue.utf8)
            key.append(0)
            key.append(Data(asset.name.utf8))
            if let firstID = firstAssetByName[key], firstID != asset.id {
                duplicateAssetIDs.insert(firstID)
                duplicateAssetIDs.insert(asset.id)
            } else { firstAssetByName[key] = asset.id }
        }
        for instance in snapshot.instances {
            instancesByID[instance.id] = instance
            instancesByAsset[instance.assetID, default: []].append(instance)
            if instance.state != .stale { confirmedInstanceIDs.insert(instance.id) }
            if seenSources.insert(instance.source).inserted { sources.append(instance.source) }
        }
        for exposure in snapshot.exposures {
            exposuresByProfile[exposure.profileID, default: []].append(exposure)
            if let instanceID = exposure.instanceID {
                exposuresByInstance[instanceID, default: []].append(exposure)
                if let assetID = instancesByID[instanceID]?.assetID {
                    exposuresByAsset[assetID, default: []].append(exposure)
                }
            }
        }

        self.assetsByID = assetsByID
        self.instancesByID = instancesByID
        self.instancesByAsset = instancesByAsset
        self.exposuresByInstance = exposuresByInstance
        self.exposuresByAsset = exposuresByAsset
        self.exposuresByProfile = exposuresByProfile
        self.duplicateAssetIDs = duplicateAssetIDs
        self.confirmedInstanceIDs = confirmedInstanceIDs
        self.sources = sources
    }
}
