public import AgentHubContract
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
        source: AssetSourceBody?
    ) {
        self.kind = kind
        self.slug = slug
        self.title = title
        self.description = description
        self.tags = tags
        self.favorite = favorite
        self.source = source
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encode(slug, forKey: .slug)
        try container.encode(title, forKey: .title)
        try container.encodeNull(description, forKey: .description)
        try container.encode(tags, forKey: .tags)
        try container.encode(favorite, forKey: .favorite)
        try container.encodeNull(source, forKey: .source)
    }

    enum CodingKeys: String, CodingKey {
        case kind, slug, title, description, tags, favorite, source
    }
}

public struct AssetListQuery: Equatable, Sendable {
    public var kind: String?
    public var q: String?
    /// Decimal cursor string. Callers pass `AssetPage.nextCursor?.raw` unchanged.
    public var cursor: String?

    public init(kind: String? = nil, q: String? = nil, cursor: String? = nil) {
        self.kind = kind
        self.q = q
        self.cursor = cursor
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

extension KeyedEncodingContainer {
    mutating func encodeNull<T: Encodable>(_ value: T?, forKey key: Key) throws {
        if let value {
            try encode(value, forKey: key)
        } else {
            try encodeNil(forKey: key)
        }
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

/// Device receipt body. File bytes are not included. `localMappingGeneration` stays a decimal string.
public struct SubmitDeploymentReceiptBody: Encodable, Equatable, Sendable {
    public var planId: String
    public var operationId: String
    public var attemptId: String
    public var phase: String
    public var groupId: String
    public var ownerSetDigest: String
    public var outputDigest: String?
    public var managementState: String
    public var discoveryState: String
    public var discoverySource: String?
    public var runtimeState: String
    public var appliedAt: String
    public var localMappingGeneration: String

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
        self.planId = planId
        self.operationId = operationId
        self.attemptId = attemptId
        self.phase = phase
        self.groupId = groupId
        self.ownerSetDigest = ownerSetDigest
        self.outputDigest = outputDigest
        self.managementState = managementState
        self.discoveryState = discoveryState
        self.discoverySource = discoverySource
        self.runtimeState = runtimeState
        self.appliedAt = appliedAt
        self.localMappingGeneration = localMappingGeneration
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(planId, forKey: .planId)
        try container.encode(operationId, forKey: .operationId)
        try container.encode(attemptId, forKey: .attemptId)
        try container.encode(phase, forKey: .phase)
        try container.encode(groupId, forKey: .groupId)
        try container.encode(ownerSetDigest, forKey: .ownerSetDigest)
        try container.encodeNull(outputDigest, forKey: .outputDigest)
        try container.encode(managementState, forKey: .managementState)
        try container.encode(discoveryState, forKey: .discoveryState)
        try container.encodeNull(discoverySource, forKey: .discoverySource)
        try container.encode(runtimeState, forKey: .runtimeState)
        try container.encode(appliedAt, forKey: .appliedAt)
        try container.encode(localMappingGeneration, forKey: .localMappingGeneration)
    }

    enum CodingKeys: String, CodingKey {
        case planId, operationId, attemptId, phase, groupId, ownerSetDigest, outputDigest
        case managementState, discoveryState, discoverySource, runtimeState, appliedAt, localMappingGeneration
    }
}
