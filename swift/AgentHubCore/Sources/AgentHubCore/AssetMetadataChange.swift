import AgentHubContract
import Foundation

/// Explicit metadata edit. Omitted fields stay omitted on the wire. A clear flag sends null or an empty list.
public struct AssetMetadataChange: Equatable, Sendable {
    public var slug: String?
    public var title: String?
    public var description: String?
    public var clearDescription: Bool
    public var tags: [String]
    public var clearTags: Bool
    public var favorite: Bool?
    public var sourceName: String?
    public var sourceExternalID: String?
    public var clearSource: Bool

    public init(
        slug: String? = nil,
        title: String? = nil,
        description: String? = nil,
        clearDescription: Bool = false,
        tags: [String] = [],
        clearTags: Bool = false,
        favorite: Bool? = nil,
        sourceName: String? = nil,
        sourceExternalID: String? = nil,
        clearSource: Bool = false
    ) {
        self.slug = slug
        self.title = title
        self.description = description
        self.clearDescription = clearDescription
        self.tags = tags
        self.clearTags = clearTags
        self.favorite = favorite
        self.sourceName = sourceName
        self.sourceExternalID = sourceExternalID
        self.clearSource = clearSource
    }
}

public enum AssetMetadataChangeError: Error, Equatable, Sendable {
    case empty
    case descriptionConflict
    case tagsConflict
    case favoriteConflict
    case sourceConflict
    case sourceExternalIDWithoutName
}

public enum AssetMetadataChangeBuilder {
    public static func request(_ change: AssetMetadataChange) throws -> UpdateAssetRequest {
        if change.clearDescription && change.description != nil { throw AssetMetadataChangeError.descriptionConflict }
        if change.clearTags && !change.tags.isEmpty { throw AssetMetadataChangeError.tagsConflict }
        if change.sourceExternalID != nil && change.sourceName == nil {
            throw AssetMetadataChangeError.sourceExternalIDWithoutName
        }
        if change.clearSource && (change.sourceName != nil || change.sourceExternalID != nil) {
            throw AssetMetadataChangeError.sourceConflict
        }
        let description: NullablePatch<String>
        if change.clearDescription {
            description = .null
        } else if let value = change.description {
            description = .value(value)
        } else {
            description = .unchanged
        }
        let tags = change.clearTags ? [String]() : (change.tags.isEmpty ? nil : change.tags)
        let source: NullablePatch<AssetSourceBody>
        if change.clearSource {
            source = .null
        } else if let name = change.sourceName {
            source = .value(AssetSourceBody(name: name, externalId: change.sourceExternalID))
        } else {
            source = .unchanged
        }
        let request = UpdateAssetRequest(
            slug: change.slug,
            title: change.title,
            description: description,
            tags: tags,
            favorite: change.favorite,
            source: source
        )
        if request.slug == nil, request.title == nil, request.description == .unchanged,
           request.tags == nil, request.favorite == nil, request.source == .unchanged {
            throw AssetMetadataChangeError.empty
        }
        return request
    }
}
