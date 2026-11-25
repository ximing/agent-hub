public import AgentHubContract
import CryptoKit
import Foundation

/// Password login body. The server accepts `{displayName, password}` and rejects unknown keys.
public struct LoginRequest: Encodable, Equatable, Sendable {
    public var displayName: String
    public var password: String

    public init(displayName: String, password: String) {
        self.displayName = displayName
        self.password = password
    }
}

/// Short-lived session bearer. Not a device PAT and not stored by this client.
public struct LoginResponse: Decodable, Equatable, Sendable {
    public var token: String

    public init(token: String) {
        self.token = token
    }
}

/// `POST /api/v1/auth/access-tokens` body. Nullable `deviceId` is written as null.
public struct IssueAccessTokenBody: Encodable, Equatable, Sendable {
    public var deviceId: String?
    public var label: String

    public init(deviceId: String?, label: String) {
        self.deviceId = deviceId
        self.label = label
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeNull(deviceId, forKey: .deviceId)
        try container.encode(label, forKey: .label)
    }

    enum CodingKeys: String, CodingKey { case deviceId, label }
}

public struct AssetSourceBody: Encodable, Equatable, Sendable {
    public var name: String
    public var externalId: String?

    public init(name: String, externalId: String?) {
        self.name = name
        self.externalId = externalId
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encodeNull(externalId, forKey: .externalId)
    }

    enum CodingKeys: String, CodingKey { case name, externalId }
}

/// `POST /api/v1/assets` body. Server-assigned id and timestamps are not sent. No create-asset schema exists in the DTO.
public struct CreateAssetRequest: Encodable, Equatable, Sendable {
    public var storageMode: AssetStorageMode
    public var externalReference: ExternalReference?
    public var kind: String
    public var slug: String
    public var title: String
    public var description: String?
    public var tags: [String]
    public var favorite: Bool
    public var source: AssetSourceBody?

    public init(
        kind: String,
        slug: String,
        title: String,
        description: String?,
        tags: [String],
        favorite: Bool,
        source: AssetSourceBody?,
        storageMode: AssetStorageMode = .hosted,
        externalReference: ExternalReference? = nil
    ) {
        self.kind = kind
        self.slug = slug
        self.title = title
        self.description = description
        self.tags = tags
        self.favorite = favorite
        self.source = source
        self.storageMode = storageMode
        self.externalReference = externalReference
    }

    public func encode(to encoder: Encoder) throws {
        guard (storageMode == .externalReference && kind == "skill" && externalReference != nil)
            || (storageMode == .hosted && externalReference == nil) else {
            throw EncodingError.invalidValue(self, .init(codingPath: encoder.codingPath, debugDescription: "Inconsistent asset storage mode"))
        }
        guard (externalReference?.locatorHints.count ?? 0) <= 16 else {
            throw EncodingError.invalidValue(self, .init(codingPath: encoder.codingPath, debugDescription: "At most 16 locator hints are allowed"))
        }
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(storageMode, forKey: .storageMode)
        try container.encodeIfPresent(externalReference, forKey: .externalReference)
        try container.encode(kind, forKey: .kind)
        try container.encode(slug, forKey: .slug)
        try container.encode(title, forKey: .title)
        try container.encodeNull(description, forKey: .description)
        try container.encode(tags, forKey: .tags)
        try container.encode(favorite, forKey: .favorite)
        try container.encodeNull(source, forKey: .source)
    }

    enum CodingKeys: String, CodingKey {
        case kind, slug, title, description, tags, favorite, source, storageMode, externalReference
    }
}

/// A nullable PATCH field: `.unchanged` omits the key, `.null` clears it, and `.value` replaces it.
public enum NullablePatch<Value: Encodable & Equatable & Sendable>: Equatable, Sendable {
    case unchanged
    case null
    case value(Value)
}

/// `PATCH /api/v1/assets/{id}` body. Unset fields are omitted rather than sent as null.
public struct UpdateAssetRequest: Encodable, Equatable, Sendable {
    public var externalReference: ExternalReferenceUpdate?
    public var slug: String?
    public var title: String?
    public var description: NullablePatch<String>
    public var tags: [String]?
    public var favorite: Bool?
    public var source: NullablePatch<AssetSourceBody>

    public init(
        slug: String? = nil,
        title: String? = nil,
        description: NullablePatch<String> = .unchanged,
        tags: [String]? = nil,
        favorite: Bool? = nil,
        source: NullablePatch<AssetSourceBody> = .unchanged,
        externalReference: ExternalReferenceUpdate? = nil
    ) {
        self.slug = slug
        self.title = title
        self.description = description
        self.tags = tags
        self.favorite = favorite
        self.source = source
        self.externalReference = externalReference
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(slug, forKey: .slug)
        try container.encodeIfPresent(externalReference, forKey: .externalReference)
        try container.encodeIfPresent(title, forKey: .title)
        switch description {
        case .unchanged:
            break
        case .null:
            try container.encodeNil(forKey: .description)
        case let .value(value):
            try container.encode(value, forKey: .description)
        }
        try container.encodeIfPresent(tags, forKey: .tags)
        try container.encodeIfPresent(favorite, forKey: .favorite)
        switch source {
        case .unchanged:
            break
        case .null:
            try container.encodeNil(forKey: .source)
        case let .value(value):
            try container.encode(value, forKey: .source)
        }
    }

    enum CodingKeys: String, CodingKey { case slug, title, description, tags, favorite, source, externalReference }
}

/// Mutable reference metadata only; pluginId, externalId and storageMode cannot be patched.
public struct ExternalReferenceUpdate: Encodable, Equatable, Sendable {
    public var externalName: String?
    public var upstreamVersion: NullablePatch<String>
    public var expectedDigest: NullablePatch<Sha256Hex>
    public var locatorHints: [String: String]?

    public init(externalName: String? = nil, upstreamVersion: NullablePatch<String> = .unchanged,
                expectedDigest: NullablePatch<Sha256Hex> = .unchanged, locatorHints: [String: String]? = nil) {
        self.externalName = externalName; self.upstreamVersion = upstreamVersion
        self.expectedDigest = expectedDigest; self.locatorHints = locatorHints
    }

    public func encode(to encoder: Encoder) throws {
        guard externalName.map({ !$0.isEmpty && $0.utf16.count <= 256 }) ?? true,
              (locatorHints?.count ?? 0) <= 16,
              locatorHints?.allSatisfy({ !$0.key.isEmpty && $0.key.utf16.count <= 64 && $0.value.utf16.count <= 256 }) ?? true else {
            throw EncodingError.invalidValue(self, .init(codingPath: encoder.codingPath, debugDescription: "Invalid reference metadata"))
        }
        if case .value(let version) = upstreamVersion, version.isEmpty || version.utf16.count > 128 {
            throw EncodingError.invalidValue(version, .init(codingPath: encoder.codingPath, debugDescription: "Invalid upstream version"))
        }
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(externalName, forKey: .externalName)
        try container.encodeIfPresent(locatorHints, forKey: .locatorHints)
        switch upstreamVersion {
        case .unchanged: break
        case .null: try container.encodeNil(forKey: .upstreamVersion)
        case .value(let value): try container.encode(value, forKey: .upstreamVersion)
        }
        switch expectedDigest {
        case .unchanged: break
        case .null: try container.encodeNil(forKey: .expectedDigest)
        case .value(let value): try container.encode(value, forKey: .expectedDigest)
        }
    }
    enum CodingKeys: String, CodingKey { case externalName, upstreamVersion, expectedDigest, locatorHints }
}

public struct AssetListQuery: Equatable, Sendable {
    public var storageMode: AssetStorageMode?
    public var kind: String?
    public var q: String?
    public var tag: String?
    public var favorite: Bool?
    /// Decimal cursor string. Callers pass `AssetPage.nextCursor?.raw` unchanged.
    public var cursor: String?
    /// Encoded as a decimal query string. The server accepts 1...100.
    public var limit: Int?

    public init(
        kind: String? = nil,
        q: String? = nil,
        tag: String? = nil,
        favorite: Bool? = nil,
        cursor: String? = nil,
        limit: Int? = nil,
        storageMode: AssetStorageMode? = nil
    ) {
        self.kind = kind
        self.q = q
        self.tag = tag
        self.favorite = favorite
        self.cursor = cursor
        self.limit = limit
        self.storageMode = storageMode
    }
}

public struct PageQuery: Equatable, Sendable {
    /// Decimal cursor string. Callers pass `nextCursor?.raw` unchanged.
    public var cursor: String?
    /// Encoded as a decimal query string. The server accepts 1...100.
    public var limit: Int?

    public init(cursor: String? = nil, limit: Int? = nil) {
        self.cursor = cursor
        self.limit = limit
    }
}

public struct RevisionPage: Decodable, Equatable, Sendable {
    public let items: [Revision]
    public let nextCursor: Cursor?

    enum CodingKeys: String, CodingKey { case items, nextCursor }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        items = try container.decode([Revision].self, forKey: .items)
        nextCursor = try container.decode(Cursor?.self, forKey: .nextCursor)
    }
}

public struct CreateDeviceRequest: Encodable, Equatable, Sendable {
    public var name: String

    public init(name: String) {
        self.name = name
    }
}

public struct CreateProjectRequest: Encodable, Equatable, Sendable {
    public var name: String
    public var repositoryHint: String?

    public init(name: String, repositoryHint: String?) {
        self.name = name
        self.repositoryHint = repositoryHint
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encodeNull(repositoryHint, forKey: .repositoryHint)
    }

    enum CodingKeys: String, CodingKey { case name, repositoryHint }
}

public struct PutDeviceProjectRequest: Encodable, Equatable, Sendable {
    public var deviceId: String
    public var projectId: String
    public var localInstanceId: String
    public var baseGeneration: String

    public init(deviceId: String, projectId: String, localInstanceId: String, baseGeneration: String) {
        self.deviceId = deviceId
        self.projectId = projectId
        self.localInstanceId = localInstanceId
        self.baseGeneration = baseGeneration
    }
}

public struct RevisionManifestEntryBody: Encodable, Equatable, Sendable {
    public var relativePath: String
    public var byteLength: Int
    public var digest: String
    public var mediaType: String
    public var executable: Bool

    public init(relativePath: String, byteLength: Int, digest: String, mediaType: String, executable: Bool) {
        self.relativePath = relativePath
        self.byteLength = byteLength
        self.digest = digest
        self.mediaType = mediaType
        self.executable = executable
    }
}

/// `POST /api/v1/assets/{id}/revisions`. The server accepts only these two keys.
public struct CreateRevisionRequest: Encodable, Equatable, Sendable {
    public var baseRevisionId: String?
    public var content: JSONValue

    public init(baseRevisionId: String?, content: JSONValue) {
        self.baseRevisionId = baseRevisionId
        self.content = content
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeNull(baseRevisionId, forKey: .baseRevisionId)
        try container.encode(content, forKey: .content)
    }

    enum CodingKeys: String, CodingKey {
        case baseRevisionId, content
    }
}

/// `POST /api/v1/uploads`. Every documented key is written, including null `baseRevisionId`.
public struct CreateUploadRequest: Encodable, Equatable, Sendable {
    public var assetId: String
    public var baseRevisionId: String?
    public var contentDigest: String
    public var byteLength: Int
    public var fileCount: Int
    public var content: JSONValue

    public init(
        assetId: String,
        baseRevisionId: String?,
        contentDigest: String,
        byteLength: Int,
        fileCount: Int,
        content: JSONValue
    ) {
        self.assetId = assetId
        self.baseRevisionId = baseRevisionId
        self.contentDigest = contentDigest
        self.byteLength = byteLength
        self.fileCount = fileCount
        self.content = content
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(assetId, forKey: .assetId)
        try container.encodeNull(baseRevisionId, forKey: .baseRevisionId)
        try container.encode(contentDigest, forKey: .contentDigest)
        try container.encode(byteLength, forKey: .byteLength)
        try container.encode(fileCount, forKey: .fileCount)
        try container.encode(content, forKey: .content)
    }

    enum CodingKeys: String, CodingKey {
        case assetId, baseRevisionId, contentDigest, byteLength, fileCount, content
    }
}

public struct UploadPutTarget: Decodable, Equatable, Sendable {
    public var method: String
    public var url: String
    public var expiresAt: String
    public var contentType: String
}

public struct CreateUploadResponse: Decodable, Equatable, Sendable {
    public var upload: UploadSession
    public var put: UploadPutTarget
}

public struct BindingTargetBody: Encodable, Equatable, Sendable {
    public var product: String
    public var surface: String
    public var nativeEntry: String

    public init(product: String, surface: String, nativeEntry: String) {
        self.product = product
        self.surface = surface
        self.nativeEntry = nativeEntry
    }
}

public struct RevisionSelectorBody: Encodable, Equatable, Sendable {
    public var kind: String
    public var revisionId: String?

    public init(kind: String, revisionId: String?) {
        self.kind = kind
        self.revisionId = revisionId
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encodeNull(revisionId, forKey: .revisionId)
    }

    enum CodingKeys: String, CodingKey { case kind, revisionId }
}

public struct RequiredSemanticsBody: Encodable, Equatable, Sendable {
    public var invocation: String
    public var toolAuthorization: Bool
    public var subAgent: Bool
    public var dynamicPreprocess: Bool

    public init(invocation: String, toolAuthorization: Bool, subAgent: Bool, dynamicPreprocess: Bool) {
        self.invocation = invocation
        self.toolAuthorization = toolAuthorization
        self.subAgent = subAgent
        self.dynamicPreprocess = dynamicPreprocess
    }
}

/// `POST /api/v1/bindings` body. `generation` is a decimal string. Nullable keys are null, not omitted.
public struct BindingCreateRequest: Encodable, Equatable, Sendable {
    public var assetId: String
    public var scope: String
    public var projectId: String?
    public var targets: [BindingTargetBody]
    public var revisionSelector: RevisionSelectorBody
    public var enabled: Bool
    public var generation: String
    public var requiredSemantics: RequiredSemanticsBody?

    public init(
        assetId: String,
        scope: String,
        projectId: String?,
        targets: [BindingTargetBody],
        revisionSelector: RevisionSelectorBody,
        enabled: Bool,
        generation: String,
        requiredSemantics: RequiredSemanticsBody?
    ) {
        self.assetId = assetId
        self.scope = scope
        self.projectId = projectId
        self.targets = targets
        self.revisionSelector = revisionSelector
        self.enabled = enabled
        self.generation = generation
        self.requiredSemantics = requiredSemantics
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(assetId, forKey: .assetId)
        try container.encode(scope, forKey: .scope)
        try container.encodeNull(projectId, forKey: .projectId)
        try container.encode(targets, forKey: .targets)
        try container.encode(revisionSelector, forKey: .revisionSelector)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(generation, forKey: .generation)
        try container.encodeNull(requiredSemantics, forKey: .requiredSemantics)
    }

    enum CodingKeys: String, CodingKey {
        case assetId, scope, projectId, targets, revisionSelector, enabled, generation, requiredSemantics
    }
}

/// `PATCH /api/v1/bindings/{id}` body. Nullable fields distinguish omission from an explicit clear.
public struct PatchBindingRequest: Encodable, Equatable, Sendable {
    public var baseGeneration: String
    public var scope: String?
    public var projectId: NullablePatch<String>
    public var targets: [BindingTargetBody]?
    public var revisionSelector: RevisionSelectorBody?
    public var enabled: Bool?
    public var requiredSemantics: NullablePatch<RequiredSemanticsBody>

    public init(
        baseGeneration: String,
        scope: String? = nil,
        projectId: NullablePatch<String> = .unchanged,
        targets: [BindingTargetBody]? = nil,
        revisionSelector: RevisionSelectorBody? = nil,
        enabled: Bool? = nil,
        requiredSemantics: NullablePatch<RequiredSemanticsBody> = .unchanged
    ) {
        self.baseGeneration = baseGeneration
        self.scope = scope
        self.projectId = projectId
        self.targets = targets
        self.revisionSelector = revisionSelector
        self.enabled = enabled
        self.requiredSemantics = requiredSemantics
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(baseGeneration, forKey: .baseGeneration)
        try container.encodeIfPresent(scope, forKey: .scope)
        switch projectId {
        case .unchanged:
            break
        case .null:
            try container.encodeNil(forKey: .projectId)
        case let .value(value):
            try container.encode(value, forKey: .projectId)
        }
        try container.encodeIfPresent(targets, forKey: .targets)
        try container.encodeIfPresent(revisionSelector, forKey: .revisionSelector)
        try container.encodeIfPresent(enabled, forKey: .enabled)
        switch requiredSemantics {
        case .unchanged:
            break
        case .null:
            try container.encodeNil(forKey: .requiredSemantics)
        case let .value(value):
            try container.encode(value, forKey: .requiredSemantics)
        }
    }

    enum CodingKeys: String, CodingKey {
        case baseGeneration, scope, projectId, targets, revisionSelector, enabled, requiredSemantics
    }
}

extension KeyedEncodingContainer {
    mutating func encodeNull<T: Encodable>(_ value: T?, forKey key: Key) throws {
        if let value {
            try encode(value, forKey: key)
        } else {
            try encodeNil(forKey: key)
        }
    }
}

public struct ArtifactDownload: Decodable, Equatable, Sendable {
    public var url: String
    public var digest: String
    public var expiresAt: String
}

public struct SubscriptionBody: Encodable, Equatable, Sendable {
    public var baseGeneration: String
    public var localInstanceIds: [String]
    public var enabled: Bool
    public var tombstone: Bool

    public init(baseGeneration: String, localInstanceIds: [String], enabled: Bool, tombstone: Bool) {
        self.baseGeneration = baseGeneration
        self.localInstanceIds = localInstanceIds
        self.enabled = enabled
        self.tombstone = tombstone
    }
}

public struct ProfileEvidenceBody: Encodable, Equatable, Sendable {
    public var kind: String
    public var ref: String?
    public var note: String?

    public init(kind: String, ref: String?, note: String?) {
        self.kind = kind
        self.ref = ref
        self.note = note
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encodeNull(ref, forKey: .ref)
        try container.encodeNull(note, forKey: .note)
    }

    enum CodingKeys: String, CodingKey { case kind, ref, note }
}

/// `PUT /api/v1/devices/{deviceId}/agent-profiles/{profileId}` body.
public struct PutAgentProfileRequest: Encodable, Equatable, Sendable {
    public var baseGeneration: String
    public var product: String
    public var surface: String
    public var version: String
    public var adapterVersion: String
    public var support: String
    public var evidence: [ProfileEvidenceBody]
    public var runtimeVerified: Bool
    public var capabilitiesDigest: String?

    public init(
        baseGeneration: String,
        product: String,
        surface: String,
        version: String,
        adapterVersion: String,
        support: String,
        evidence: [ProfileEvidenceBody],
        runtimeVerified: Bool,
        capabilitiesDigest: String?
    ) {
        self.baseGeneration = baseGeneration
        self.product = product
        self.surface = surface
        self.version = version
        self.adapterVersion = adapterVersion
        self.support = support
        self.evidence = evidence
        self.runtimeVerified = runtimeVerified
        self.capabilitiesDigest = capabilitiesDigest
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(baseGeneration, forKey: .baseGeneration)
        try container.encode(product, forKey: .product)
        try container.encode(surface, forKey: .surface)
        try container.encode(version, forKey: .version)
        try container.encode(adapterVersion, forKey: .adapterVersion)
        try container.encode(support, forKey: .support)
        try container.encode(evidence, forKey: .evidence)
        try container.encode(runtimeVerified, forKey: .runtimeVerified)
        try container.encodeNull(capabilitiesDigest, forKey: .capabilitiesDigest)
    }

    enum CodingKeys: String, CodingKey {
        case baseGeneration, product, surface, version, adapterVersion, support, evidence, runtimeVerified, capabilitiesDigest
    }
}

public struct GenerationRefBody: Encodable, Equatable, Sendable {
    public var id: String
    public var generation: String

    public init(id: String, generation: String) {
        self.id = id
        self.generation = generation
    }
}

public struct GenerationSnapshotBody: Encodable, Equatable, Sendable {
    public var bindings: [GenerationRefBody]
    public var subscriptions: [GenerationRefBody]
    public var deviceProjects: [GenerationRefBody]
    public var agentProfiles: [GenerationRefBody]

    public init(
        bindings: [GenerationRefBody],
        subscriptions: [GenerationRefBody],
        deviceProjects: [GenerationRefBody],
        agentProfiles: [GenerationRefBody]
    ) {
        self.bindings = bindings
        self.subscriptions = subscriptions
        self.deviceProjects = deviceProjects
        self.agentProfiles = agentProfiles
    }

    var allGenerations: [String] {
        (bindings + subscriptions + deviceProjects + agentProfiles).map(\.generation)
    }
}

public struct NodeIdentityBody: Encodable, Equatable, Sendable {
    public var device: String
    public var inode: String

    public init(device: String, inode: String) {
        self.device = device
        self.inode = inode
    }
}

/// Expected node sent with a plan. Every key is present; unused values are null.
public struct ExpectedExistingStateBody: Encodable, Equatable, Sendable {
    public var kind: String
    public var digest: String?
    public var identity: NodeIdentityBody?
    public var mode: String?
    public var linkTarget: String?

    public init(kind: String, digest: String?, identity: NodeIdentityBody?, mode: String?, linkTarget: String?) {
        self.kind = kind
        self.digest = digest
        self.identity = identity
        self.mode = mode
        self.linkTarget = linkTarget
    }

    public static func absent() -> ExpectedExistingStateBody {
        ExpectedExistingStateBody(kind: "absent", digest: nil, identity: nil, mode: nil, linkTarget: nil)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encodeNull(digest, forKey: .digest)
        try container.encodeNull(identity, forKey: .identity)
        try container.encodeNull(mode, forKey: .mode)
        try container.encodeNull(linkTarget, forKey: .linkTarget)
    }

    enum CodingKeys: String, CodingKey {
        case kind, digest, identity, mode, linkTarget
    }
}

/// Discovery summary sent to `POST /api/v1/deployment-plans`. Absolute paths are not fields.
public struct CreateDeploymentPlanBody: Encodable, Equatable, Sendable {
    public var deviceId: String
    public var localInstanceId: String
    public var targetGroupId: String
    public var logicalPath: LogicalPathBody
    public var expectedExistingState: ExpectedExistingStateBody
    public var localMappingGeneration: String
    public var rootIdentityDigest: String
    public var discoveredReaders: [String]

    public init(
        deviceId: String,
        localInstanceId: String,
        targetGroupId: String,
        logicalPath: LogicalPathBody,
        expectedExistingState: ExpectedExistingStateBody,
        localMappingGeneration: String,
        rootIdentityDigest: String,
        discoveredReaders: [String]
    ) {
        self.deviceId = deviceId
        self.localInstanceId = localInstanceId
        self.targetGroupId = targetGroupId
        self.logicalPath = logicalPath
        self.expectedExistingState = expectedExistingState
        self.localMappingGeneration = localMappingGeneration
        self.rootIdentityDigest = rootIdentityDigest
        self.discoveredReaders = discoveredReaders
    }
}

public struct OwnershipBaselineBody: Encodable, Equatable, Sendable {
    public var baselineId: String
    public var digest: String
    public var originallyPresent: Bool
    public var logicalPath: LogicalPathBody
    public var ownerIds: [String]

    public init(
        baselineId: String,
        digest: String,
        originallyPresent: Bool,
        logicalPath: LogicalPathBody,
        ownerIds: [String]
    ) {
        self.baselineId = baselineId
        self.digest = digest
        self.originallyPresent = originallyPresent
        self.logicalPath = logicalPath
        self.ownerIds = ownerIds
    }
}

public struct TransactionPreimageBody: Encodable, Equatable, Sendable {
    public var preimageId: String
    public var digest: String
    public var phase: String
    public var logicalPath: LogicalPathBody
    public var capturedAt: String

    public init(preimageId: String, digest: String, phase: String, logicalPath: LogicalPathBody, capturedAt: String) {
        self.preimageId = preimageId
        self.digest = digest
        self.phase = phase
        self.logicalPath = logicalPath
        self.capturedAt = capturedAt
    }
}

public struct LogicalPathBody: Encodable, Equatable, Sendable {
    public var root: String
    public var relativePath: String

    public init(root: String, relativePath: String) {
        self.root = root
        self.relativePath = relativePath
    }
}

/// `POST /api/v1/deployment-plans/{id}/begin`. Nullable summaries are null, not omitted.
public struct BeginDeploymentBody: Encodable, Equatable, Sendable {
    public var planDigest: String
    public var ownerSetDigest: String
    public var generations: GenerationSnapshotBody
    public var localMappingGeneration: String
    public var rootIdentityDigest: String
    public var ownershipBaseline: OwnershipBaselineBody?
    public var transactionPreimage: TransactionPreimageBody?

    public init(
        planDigest: String,
        ownerSetDigest: String,
        generations: GenerationSnapshotBody,
        localMappingGeneration: String,
        rootIdentityDigest: String,
        ownershipBaseline: OwnershipBaselineBody?,
        transactionPreimage: TransactionPreimageBody?
    ) {
        self.planDigest = planDigest
        self.ownerSetDigest = ownerSetDigest
        self.generations = generations
        self.localMappingGeneration = localMappingGeneration
        self.rootIdentityDigest = rootIdentityDigest
        self.ownershipBaseline = ownershipBaseline
        self.transactionPreimage = transactionPreimage
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(planDigest, forKey: .planDigest)
        try container.encode(ownerSetDigest, forKey: .ownerSetDigest)
        try container.encode(generations, forKey: .generations)
        try container.encode(localMappingGeneration, forKey: .localMappingGeneration)
        try container.encode(rootIdentityDigest, forKey: .rootIdentityDigest)
        try container.encodeNull(ownershipBaseline, forKey: .ownershipBaseline)
        try container.encodeNull(transactionPreimage, forKey: .transactionPreimage)
    }

    enum CodingKeys: String, CodingKey {
        case planDigest, ownerSetDigest, generations, localMappingGeneration, rootIdentityDigest
        case ownershipBaseline, transactionPreimage
    }
}

public struct ReceiptFileHashBody: Encodable, Equatable, Sendable {
    public var logicalPath: LogicalPathBody
    public var digest: String

    public init(logicalPath: LogicalPathBody, digest: String) {
        self.logicalPath = logicalPath
        self.digest = digest
    }
}

public struct ReceiptErrorBody: Encodable, Equatable, Sendable {
    public var code: String
    public var message: String
    public var details: JSONValue

    public init(code: String, message: String, details: JSONValue) {
        self.code = code
        self.message = message
        self.details = details
    }
}

/// Device receipt body matching the server's full `DeploymentReceipt` DTO. File bytes are not included.
/// Callers must reuse the same explicit `id`, body, and idempotency key when retrying a receipt.
public struct SubmitDeploymentReceiptBody: Encodable, Equatable, Sendable {
    public var id: String
    public var planId: String
    public var operationId: String
    public var attemptId: String
    public var phase: String
    public var groupId: String
    public var ownerSetDigest: String
    public var outputDigest: String?
    public var fileHashes: [ReceiptFileHashBody]
    public var managementState: String
    public var discoveryState: String
    public var discoverySource: String?
    public var runtimeState: String
    public var error: ReceiptErrorBody?
    public var appliedAt: String
    public var ownershipBaseline: OwnershipBaselineBody?
    public var transactionPreimage: TransactionPreimageBody?
    /// Legacy source-compatibility metadata only. It is empty for the full initializer, is not part of the server DTO, and is never encoded.
    public var localMappingGeneration: String

    public init(
        id: String,
        planId: String,
        operationId: String,
        attemptId: String,
        phase: String,
        groupId: String,
        ownerSetDigest: String,
        outputDigest: String?,
        fileHashes: [ReceiptFileHashBody],
        managementState: String,
        discoveryState: String,
        discoverySource: String?,
        runtimeState: String,
        error: ReceiptErrorBody?,
        appliedAt: String,
        ownershipBaseline: OwnershipBaselineBody?,
        transactionPreimage: TransactionPreimageBody?
    ) {
        self.id = id
        self.planId = planId
        self.operationId = operationId
        self.attemptId = attemptId
        self.phase = phase
        self.groupId = groupId
        self.ownerSetDigest = ownerSetDigest
        self.outputDigest = outputDigest
        self.fileHashes = fileHashes
        self.managementState = managementState
        self.discoveryState = discoveryState
        self.discoverySource = discoverySource
        self.runtimeState = runtimeState
        self.error = error
        self.appliedAt = appliedAt
        self.ownershipBaseline = ownershipBaseline
        self.transactionPreimage = transactionPreimage
        self.localMappingGeneration = ""
    }

    /// Source-compatible with the earlier incomplete body. Prefer the full initializer so receipt identity and evidence are explicit.
    /// Receipt identity is deterministically derived from plan/attempt/operation, so reconstructing a retry does not change the request hash.
    /// This initializer sends empty file hashes plus null error/baseline/preimage fields.
    public init(
        planId: String,
        operationId: String,
        attemptId: String,
        phase: String,
        groupId: String,
        ownerSetDigest: String,
        outputDigest: String?,
        managementState: String,
        discoveryState: String,
        discoverySource: String?,
        runtimeState: String,
        appliedAt: String,
        localMappingGeneration: String
    ) {
        self.init(
            id: Self.legacyReceiptID(planId: planId, attemptId: attemptId, operationId: operationId),
            planId: planId,
            operationId: operationId,
            attemptId: attemptId,
            phase: phase,
            groupId: groupId,
            ownerSetDigest: ownerSetDigest,
            outputDigest: outputDigest,
            fileHashes: [],
            managementState: managementState,
            discoveryState: discoveryState,
            discoverySource: discoverySource,
            runtimeState: runtimeState,
            error: nil,
            appliedAt: appliedAt,
            ownershipBaseline: nil,
            transactionPreimage: nil
        )
        self.localMappingGeneration = localMappingGeneration
    }

    private static func legacyReceiptID(planId: String, attemptId: String, operationId: String) -> String {
        let identity = ["agent-hub.deployment-receipt.v1", planId, attemptId, operationId]
            .map { "\($0.utf8.count):\($0)" }
            .joined()
        var bytes = Array(SHA256.hash(data: Data(identity.utf8)).prefix(16))
        // UUID v8 carries the custom SHA-256-based name derivation while remaining a valid Contract Id.
        bytes[6] = (bytes[6] & 0x0F) | 0x80
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        )).uuidString
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(planId, forKey: .planId)
        try container.encode(operationId, forKey: .operationId)
        try container.encode(attemptId, forKey: .attemptId)
        try container.encode(phase, forKey: .phase)
        try container.encode(groupId, forKey: .groupId)
        try container.encode(ownerSetDigest, forKey: .ownerSetDigest)
        try container.encodeNull(outputDigest, forKey: .outputDigest)
        try container.encode(fileHashes, forKey: .fileHashes)
        try container.encode(managementState, forKey: .managementState)
        try container.encode(discoveryState, forKey: .discoveryState)
        try container.encodeNull(discoverySource, forKey: .discoverySource)
        try container.encode(runtimeState, forKey: .runtimeState)
        try container.encodeNull(error, forKey: .error)
        try container.encode(appliedAt, forKey: .appliedAt)
        try container.encodeNull(ownershipBaseline, forKey: .ownershipBaseline)
        try container.encodeNull(transactionPreimage, forKey: .transactionPreimage)
    }

    enum CodingKeys: String, CodingKey {
        case id, planId, operationId, attemptId, phase, groupId, ownerSetDigest, outputDigest, fileHashes
        case managementState, discoveryState, discoverySource, runtimeState, error, appliedAt
        case ownershipBaseline, transactionPreimage
    }
}
