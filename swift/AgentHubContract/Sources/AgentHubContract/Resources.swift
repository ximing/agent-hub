import Foundation

public struct Account: Equatable, Sendable, Decodable {
    public let id: Id
    public let displayName: String?
    public let createdAt: IsoDateTime

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeRequired(Id.self, forKey: .id)
        displayName = try container.decodeRequiredNullable(String.self, forKey: .displayName)
        createdAt = try container.decodeRequired(IsoDateTime.self, forKey: .createdAt)
    }

    enum CodingKeys: String, CodingKey { case id, displayName, createdAt }
}

public struct Device: Equatable, Sendable, Decodable {
    public let id: Id
    public let userId: Id
    public let name: String
    public let credentialId: Id?
    public let lastSeenAt: IsoDateTime?
    public let createdAt: IsoDateTime

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeRequired(Id.self, forKey: .id)
        userId = try container.decodeRequired(Id.self, forKey: .userId)
        name = try container.decodeRequired(String.self, forKey: .name)
        credentialId = try container.decodeRequiredNullable(Id.self, forKey: .credentialId)
        lastSeenAt = try container.decodeRequiredNullable(IsoDateTime.self, forKey: .lastSeenAt)
        createdAt = try container.decodeRequired(IsoDateTime.self, forKey: .createdAt)
        guard !name.isEmpty else { throw corrupt("device name is empty") }
    }

    enum CodingKeys: String, CodingKey { case id, userId, name, credentialId, lastSeenAt, createdAt }
}

public struct Me: Equatable, Sendable, Decodable {
    public let account: Account
    public let devices: [Device]

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        account = try container.decodeRequired(Account.self, forKey: .account)
        devices = try container.decodeRequired([Device].self, forKey: .devices)
    }

    enum CodingKeys: String, CodingKey { case account, devices }
}

public struct AccessToken: Equatable, Sendable, Decodable {
    public let id: Id
    public let userId: Id
    public let deviceId: Id?
    public let preview: String
    public let createdAt: IsoDateTime
    public let revokedAt: IsoDateTime?

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeRequired(Id.self, forKey: .id)
        userId = try container.decodeRequired(Id.self, forKey: .userId)
        deviceId = try container.decodeRequiredNullable(Id.self, forKey: .deviceId)
        preview = try container.decodeRequired(String.self, forKey: .preview)
        createdAt = try container.decodeRequired(IsoDateTime.self, forKey: .createdAt)
        revokedAt = try container.decodeRequiredNullable(IsoDateTime.self, forKey: .revokedAt)
        guard preview.count >= 4 else { throw corrupt("token preview is too short") }
    }

    enum CodingKeys: String, CodingKey { case id, userId, deviceId, preview, createdAt, revokedAt }
}

public struct IssueAccessTokenRequest: Equatable, Sendable, Decodable {
    public let deviceId: Id?
    public let label: String

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try decoder.rejectUnknownKeys(Set(CodingKeys.allCases.map(\.rawValue)))
        deviceId = try container.decodeRequiredNullable(Id.self, forKey: .deviceId)
        label = try container.decodeRequired(String.self, forKey: .label)
        guard !label.isEmpty, label.count <= 200 else { throw corrupt("invalid token label") }
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case deviceId, label }
}

public struct IssueAccessTokenResponse: Equatable, Sendable, Decodable {
    public let accessToken: AccessToken
    public let token: String

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        accessToken = try container.decodeRequired(AccessToken.self, forKey: .accessToken)
        token = try container.decodeRequired(String.self, forKey: .token)
        guard token.count >= 16 else { throw corrupt("issued token is too short") }
    }

    enum CodingKeys: String, CodingKey { case accessToken, token }
}

public struct RevokeAccessTokenResponse: Equatable, Sendable, Decodable {
    public let id: Id
    public let revokedAt: IsoDateTime

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeRequired(Id.self, forKey: .id)
        revokedAt = try container.decodeRequired(IsoDateTime.self, forKey: .revokedAt)
    }

    enum CodingKeys: String, CodingKey { case id, revokedAt }
}

public struct AssetSource: Equatable, Sendable, Decodable {
    public let name: String
    public let externalId: String?

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeRequired(String.self, forKey: .name)
        externalId = try container.decodeRequiredNullable(String.self, forKey: .externalId)
        guard !name.isEmpty else { throw corrupt("asset source name is empty") }
    }

    enum CodingKeys: String, CodingKey { case name, externalId }
}

public struct ExternalReference: Equatable, Sendable, Codable {
    public let pluginId: String
    public let externalId: String
    public let externalName: String
    public let upstreamVersion: String?
    public let expectedDigest: Sha256Hex?
    public let locatorHints: [String: String]

    public init(pluginId: String, externalId: String, externalName: String, upstreamVersion: String?, expectedDigest: Sha256Hex?, locatorHints: [String: String]) throws {
        guard matches(pluginId, pattern: #"^[a-z0-9]+(?:-[a-z0-9]+)*$"#), pluginId.utf16.count <= 100,
              !externalId.isEmpty, externalId.utf16.count <= 256,
              !externalName.isEmpty, externalName.utf16.count <= 256,
              upstreamVersion.map({ !$0.isEmpty && $0.utf16.count <= 128 }) ?? true,
              locatorHints.allSatisfy({ !$0.key.isEmpty && $0.key.utf16.count <= 64 && $0.value.utf16.count <= 256 })
        else { throw corrupt("invalid external reference") }
        self.pluginId = pluginId
        self.externalId = externalId
        self.externalName = externalName
        self.upstreamVersion = upstreamVersion
        self.expectedDigest = expectedDigest
        self.locatorHints = locatorHints
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            pluginId: container.decodeRequired(String.self, forKey: .pluginId),
            externalId: container.decodeRequired(String.self, forKey: .externalId),
            externalName: container.decodeRequired(String.self, forKey: .externalName),
            upstreamVersion: container.decodeRequiredNullable(String.self, forKey: .upstreamVersion),
            expectedDigest: container.decodeRequiredNullable(Sha256Hex.self, forKey: .expectedDigest),
            locatorHints: container.decodeRequired([String: String].self, forKey: .locatorHints)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(pluginId, forKey: .pluginId)
        try container.encode(externalId, forKey: .externalId)
        try container.encode(externalName, forKey: .externalName)
        try container.encodeNullable(upstreamVersion, forKey: .upstreamVersion)
        try container.encodeNullable(expectedDigest, forKey: .expectedDigest)
        try container.encode(locatorHints, forKey: .locatorHints)
    }

    enum CodingKeys: String, CodingKey { case pluginId, externalId, externalName, upstreamVersion, expectedDigest, locatorHints }
}

public struct Asset: Equatable, Sendable, Decodable {
    public let id: Id
    public let kind: PreservedValue<AssetKind>
    public let storageMode: PreservedValue<AssetStorageMode>
    public let externalReference: ExternalReference?
    public let slug: String
    public let title: String
    public let description: String?
    public let tags: [String]
    public let favorite: Bool
    public let headRevisionId: Id?
    public let source: AssetSource?
    public let createdAt: IsoDateTime
    public let updatedAt: IsoDateTime

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeRequired(Id.self, forKey: .id)
        kind = try container.decodePreserved(AssetKind.self, forKey: .kind, strict: false)
        storageMode = container.contains(.storageMode)
            ? try container.decodePreserved(AssetStorageMode.self, forKey: .storageMode, strict: false)
            : .known(.hosted)
        externalReference = container.contains(.externalReference)
            ? try container.decodeRequiredNullable(ExternalReference.self, forKey: .externalReference)
            : nil
        guard !storageMode.raw.isEmpty else { throw corrupt("empty asset storage mode") }
        slug = try container.decodeRequired(String.self, forKey: .slug)
        title = try container.decodeRequired(String.self, forKey: .title)
        description = try container.decodeRequiredNullable(String.self, forKey: .description)
        tags = try container.decodeRequired([String].self, forKey: .tags)
        favorite = try container.decodeRequired(Bool.self, forKey: .favorite)
        headRevisionId = try container.decodeRequiredNullable(Id.self, forKey: .headRevisionId)
        source = try container.decodeRequiredNullable(AssetSource.self, forKey: .source)
        createdAt = try container.decodeRequired(IsoDateTime.self, forKey: .createdAt)
        updatedAt = try container.decodeRequired(IsoDateTime.self, forKey: .updatedAt)
        guard matches(slug, pattern: #"^[a-z0-9]+(?:-[a-z0-9]+)*$"#), !title.isEmpty else { throw corrupt("invalid asset") }
        guard tags.allSatisfy({ !$0.isEmpty }) else { throw corrupt("empty tag") }
        if storageMode == .known(.hosted), externalReference != nil {
            throw corrupt("hosted assets cannot have an external reference")
        }
        if storageMode == .known(.externalReference) {
            guard externalReference != nil, kind == .known(.skill), headRevisionId == nil else {
                throw corrupt("external references require a skill, reference metadata and no revision")
            }
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, storageMode, externalReference, slug, title, description, tags, favorite, headRevisionId, source, createdAt, updatedAt
    }
}

public struct AssetPage: Equatable, Sendable, Decodable {
    public let items: [Asset]
    public let nextCursor: Cursor?

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        items = try container.decodeRequired([Asset].self, forKey: .items)
        nextCursor = try container.decodeRequiredNullable(Cursor.self, forKey: .nextCursor)
    }

    enum CodingKeys: String, CodingKey { case items, nextCursor }
}

public struct ManifestEntry: Equatable, Sendable, Decodable {
    public let relativePath: String
    public let byteLength: Int
    public let digest: Sha256Hex
    public let mediaType: String
    public let executable: Bool

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        relativePath = try container.decodeRequired(String.self, forKey: .relativePath)
        byteLength = try container.decodeRequired(Int.self, forKey: .byteLength)
        digest = try container.decodeRequired(Sha256Hex.self, forKey: .digest)
        mediaType = try container.decodeRequired(String.self, forKey: .mediaType)
        executable = try container.decodeRequired(Bool.self, forKey: .executable)
        if let issue = LogicalPaths.relativeIssue(relativePath) { throw corrupt(issue) }
        guard byteLength >= 0, !mediaType.isEmpty else { throw corrupt("invalid manifest entry") }
    }

    enum CodingKeys: String, CodingKey { case relativePath, byteLength, digest, mediaType, executable }
}

public struct Revision: Equatable, Sendable, Decodable {
    public let id: Id
    public let assetId: Id
    public let kind: PreservedValue<AssetKind>
    public let baseRevisionId: Id?
    public let contentDigest: Sha256Hex
    public let sourceObjectKey: String?
    public let manifest: [ManifestEntry]
    public let content: AssetContent
    public let createdAt: IsoDateTime

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeRequired(Id.self, forKey: .id)
        assetId = try container.decodeRequired(Id.self, forKey: .assetId)
        kind = try container.decodePreserved(AssetKind.self, forKey: .kind, strict: false)
        baseRevisionId = try container.decodeRequiredNullable(Id.self, forKey: .baseRevisionId)
        contentDigest = try container.decodeRequired(Sha256Hex.self, forKey: .contentDigest)
        sourceObjectKey = try container.decodeRequiredNullable(String.self, forKey: .sourceObjectKey)
        manifest = try container.decodeRequired([ManifestEntry].self, forKey: .manifest)
        content = try AssetContent(from: container.superDecoder(forKey: .content))
        createdAt = try container.decodeRequired(IsoDateTime.self, forKey: .createdAt)
        guard kind.raw == content.kindRaw else { throw corrupt("revision kind does not match content kind") }
    }

    enum CodingKeys: String, CodingKey {
        case id, assetId, kind, baseRevisionId, contentDigest, sourceObjectKey, manifest, content, createdAt
    }
}

public struct UploadSession: Equatable, Sendable, Decodable {
    public let id: Id
    public let userId: Id
    public let state: PreservedValue<UploadSessionState>
    public let baseRevisionId: Id?
    public let contentDigest: Sha256Hex
    public let byteLength: Int
    public let fileCount: Int
    public let expiresAt: IsoDateTime
    public let createdAt: IsoDateTime

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeRequired(Id.self, forKey: .id)
        userId = try container.decodeRequired(Id.self, forKey: .userId)
        state = try container.decodePreserved(UploadSessionState.self, forKey: .state, strict: false)
        baseRevisionId = try container.decodeRequiredNullable(Id.self, forKey: .baseRevisionId)
        contentDigest = try container.decodeRequired(Sha256Hex.self, forKey: .contentDigest)
        byteLength = try container.decodeRequired(Int.self, forKey: .byteLength)
        fileCount = try container.decodeRequired(Int.self, forKey: .fileCount)
        expiresAt = try container.decodeRequired(IsoDateTime.self, forKey: .expiresAt)
        createdAt = try container.decodeRequired(IsoDateTime.self, forKey: .createdAt)
        guard byteLength >= 0, fileCount >= 0 else { throw corrupt("invalid upload session size") }
    }

    enum CodingKeys: String, CodingKey {
        case id, userId, state, baseRevisionId, contentDigest, byteLength, fileCount, expiresAt, createdAt
    }
}

public struct Project: Equatable, Sendable, Decodable {
    public let id: Id
    public let name: String
    public let repositoryHint: String?
    public let createdAt: IsoDateTime
    public let updatedAt: IsoDateTime

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeRequired(Id.self, forKey: .id)
        name = try container.decodeRequired(String.self, forKey: .name)
        repositoryHint = try container.decodeRequiredNullable(String.self, forKey: .repositoryHint)
        createdAt = try container.decodeRequired(IsoDateTime.self, forKey: .createdAt)
        updatedAt = try container.decodeRequired(IsoDateTime.self, forKey: .updatedAt)
        guard !name.isEmpty else { throw corrupt("project name is empty") }
    }

    enum CodingKeys: String, CodingKey { case id, name, repositoryHint, createdAt, updatedAt }
}

public struct ProjectPage: Equatable, Sendable, Decodable {
    public let items: [Project]
    public let nextCursor: Cursor?

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        items = try container.decodeRequired([Project].self, forKey: .items)
        nextCursor = try container.decodeRequiredNullable(Cursor.self, forKey: .nextCursor)
    }

    enum CodingKeys: String, CodingKey { case items, nextCursor }
}

public struct DeviceProject: Equatable, Sendable, Decodable {
    public let id: Id
    public let deviceId: Id
    public let projectId: Id
    public let localInstanceId: Id
    public let generation: Generation
    public let createdAt: IsoDateTime
    public let updatedAt: IsoDateTime

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeRequired(Id.self, forKey: .id)
        deviceId = try container.decodeRequired(Id.self, forKey: .deviceId)
        projectId = try container.decodeRequired(Id.self, forKey: .projectId)
        localInstanceId = try container.decodeRequired(Id.self, forKey: .localInstanceId)
        generation = try container.decodeRequired(Generation.self, forKey: .generation)
        createdAt = try container.decodeRequired(IsoDateTime.self, forKey: .createdAt)
        updatedAt = try container.decodeRequired(IsoDateTime.self, forKey: .updatedAt)
    }

    enum CodingKeys: String, CodingKey {
        case id, deviceId, projectId, localInstanceId, generation, createdAt, updatedAt
    }
}

public struct BindingTarget: Equatable, Sendable, Decodable {
    public let product: PreservedValue<AgentProduct>
    public let surface: PreservedValue<BindingScope>
    public let nativeEntry: String

    public init(from decoder: Decoder, strict: Bool) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if strict { try decoder.rejectUnknownKeys(Set(CodingKeys.allCases.map(\.rawValue))) }
        product = try container.decodePreserved(AgentProduct.self, forKey: .product, strict: strict)
        surface = try container.decodePreserved(BindingScope.self, forKey: .surface, strict: strict)
        nativeEntry = try container.decodeRequired(String.self, forKey: .nativeEntry)
        guard !nativeEntry.isEmpty else { throw corrupt("nativeEntry is empty") }
    }

    public init(from decoder: Decoder) throws { try self.init(from: decoder, strict: false) }

    enum CodingKeys: String, CodingKey, CaseIterable { case product, surface, nativeEntry }
}

public struct RevisionSelector: Equatable, Sendable, Decodable {
    public let kind: PreservedValue<RevisionSelectorKind>
    public let revisionId: Id?

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decodePreserved(RevisionSelectorKind.self, forKey: .kind, strict: false)
        revisionId = try container.decodeRequiredNullable(Id.self, forKey: .revisionId)
        if case let .known(known) = kind {
            if known == .pinned && revisionId == nil { throw corrupt("pinned selector requires revisionId") }
            if known == .followLatest && revisionId != nil { throw corrupt("followLatest selector requires a null revisionId") }
        }
    }

    enum CodingKeys: String, CodingKey { case kind, revisionId }
}

public struct RevisionSelectorRequest: Equatable, Sendable, Decodable {
    public let kind: RevisionSelectorKind
    public let revisionId: Id?

    public init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(["kind", "revisionId"])
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try container.decodeRequired(String.self, forKey: .kind)
        guard let kind = RevisionSelectorKind(rawValue: raw) else { throw corrupt("unknown revision selector") }
        self.kind = kind
        revisionId = try container.decodeRequiredNullable(Id.self, forKey: .revisionId)
        switch kind {
        case .pinned:
            guard revisionId != nil else { throw corrupt("pinned selector requires revisionId") }
        case .followLatest:
            guard revisionId == nil else { throw corrupt("followLatest selector requires a null revisionId") }
        }
    }

    enum CodingKeys: String, CodingKey { case kind, revisionId }
}

public struct Binding: Equatable, Sendable, Decodable {
    public let id: Id
    public let assetId: Id
    public let scope: PreservedValue<BindingScope>
    public let projectId: Id?
    public let targets: [BindingTarget]
    public let revisionSelector: RevisionSelector
    public let enabled: Bool
    public let generation: Generation
    public let requiredSemantics: RequiredSemantics?
    public let createdAt: IsoDateTime
    public let updatedAt: IsoDateTime

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeRequired(Id.self, forKey: .id)
        assetId = try container.decodeRequired(Id.self, forKey: .assetId)
        scope = try container.decodePreserved(BindingScope.self, forKey: .scope, strict: false)
        projectId = try container.decodeRequiredNullable(Id.self, forKey: .projectId)
        targets = try container.decodeRequired([BindingTarget].self, forKey: .targets)
        revisionSelector = try container.decodeRequired(RevisionSelector.self, forKey: .revisionSelector)
        enabled = try container.decodeRequired(Bool.self, forKey: .enabled)
        generation = try container.decodeRequired(Generation.self, forKey: .generation)
        requiredSemantics = try container.decodeRequiredNullable(RequiredSemantics.self, forKey: .requiredSemantics)
        createdAt = try container.decodeRequired(IsoDateTime.self, forKey: .createdAt)
        updatedAt = try container.decodeRequired(IsoDateTime.self, forKey: .updatedAt)
        try validateBindingScope(scope, projectId: projectId)
        guard !targets.isEmpty else { throw corrupt("binding requires a target") }
    }

    enum CodingKeys: String, CodingKey {
        case id, assetId, scope, projectId, targets, revisionSelector, enabled, generation, requiredSemantics, createdAt, updatedAt
    }
}

public struct BindingRequest: Equatable, Sendable, Decodable {
    public let assetId: Id
    public let scope: PreservedValue<BindingScope>
    public let projectId: Id?
    public let targets: [BindingTarget]
    public let revisionSelector: RevisionSelectorRequest
    public let enabled: Bool
    public let generation: Generation
    public let requiredSemantics: RequiredSemantics?

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try decoder.rejectUnknownKeys(Set(CodingKeys.allCases.map(\.rawValue)))
        assetId = try container.decodeRequired(Id.self, forKey: .assetId)
        scope = try container.decodePreserved(BindingScope.self, forKey: .scope, strict: true)
        projectId = try container.decodeRequiredNullable(Id.self, forKey: .projectId)
        var targetContainer = try container.nestedUnkeyedContainer(forKey: .targets)
        var targets: [BindingTarget] = []
        while !targetContainer.isAtEnd {
            targets.append(try BindingTarget(from: targetContainer.superDecoder(), strict: true))
        }
        self.targets = targets
        revisionSelector = try RevisionSelectorRequest(from: container.superDecoder(forKey: .revisionSelector))
        enabled = try container.decodeRequired(Bool.self, forKey: .enabled)
        generation = try container.decodeRequired(Generation.self, forKey: .generation)
        if try container.decodeNil(forKey: .requiredSemantics) {
            requiredSemantics = nil
        } else {
            requiredSemantics = try RequiredSemantics(from: container.superDecoder(forKey: .requiredSemantics), strict: true)
        }
        try validateBindingScope(scope, projectId: projectId)
        guard !targets.isEmpty else { throw corrupt("binding requires a target") }
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case assetId, scope, projectId, targets, revisionSelector, enabled, generation, requiredSemantics
    }
}

func validateBindingScope(_ scope: PreservedValue<BindingScope>, projectId: Id?) throws {
    guard case let .known(known) = scope else { return }
    if known == .project && projectId == nil { throw corrupt("project scope requires projectId") }
    if known == .user && projectId != nil { throw corrupt("user scope requires a null projectId") }
}

public struct DeviceSubscription: Equatable, Sendable, Decodable {
    public let id: Id
    public let deviceId: Id
    public let bindingId: Id
    public let localInstanceIds: [Id]
    public let enabled: Bool
    public let generation: Generation
    public let tombstonedAt: IsoDateTime?
    public let updatedAt: IsoDateTime

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeRequired(Id.self, forKey: .id)
        deviceId = try container.decodeRequired(Id.self, forKey: .deviceId)
        bindingId = try container.decodeRequired(Id.self, forKey: .bindingId)
        localInstanceIds = try container.decodeRequired([Id].self, forKey: .localInstanceIds)
        enabled = try container.decodeRequired(Bool.self, forKey: .enabled)
        generation = try container.decodeRequired(Generation.self, forKey: .generation)
        tombstonedAt = try container.decodeRequiredNullable(IsoDateTime.self, forKey: .tombstonedAt)
        updatedAt = try container.decodeRequired(IsoDateTime.self, forKey: .updatedAt)
        if tombstonedAt != nil && enabled { throw corrupt("tombstoned subscription cannot stay enabled") }
    }

    enum CodingKeys: String, CodingKey {
        case id, deviceId, bindingId, localInstanceIds, enabled, generation, tombstonedAt, updatedAt
    }
}

public struct ProfileEvidence: Equatable, Sendable, Decodable {
    public let kind: PreservedValue<EvidenceKind>
    public let ref: String?
    public let note: String?

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decodePreserved(EvidenceKind.self, forKey: .kind, strict: false)
        ref = try container.decodeRequiredNullable(String.self, forKey: .ref)
        note = try container.decodeRequiredNullable(String.self, forKey: .note)
    }

    enum CodingKeys: String, CodingKey { case kind, ref, note }
}

public struct AgentProfile: Equatable, Sendable, Decodable {
    public let id: Id
    public let deviceId: Id
    public let product: PreservedValue<AgentProduct>
    public let surface: String
    public let version: String
    public let adapterVersion: String
    public let generation: Generation
    public let support: PreservedValue<SupportStatus>
    public let evidence: [ProfileEvidence]
    public let runtimeVerified: Bool
    public let capabilitiesDigest: Sha256Hex?
    public let createdAt: IsoDateTime
    public let updatedAt: IsoDateTime

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeRequired(Id.self, forKey: .id)
        deviceId = try container.decodeRequired(Id.self, forKey: .deviceId)
        product = try container.decodePreserved(AgentProduct.self, forKey: .product, strict: false)
        surface = try container.decodeRequired(String.self, forKey: .surface)
        version = try container.decodeRequired(String.self, forKey: .version)
        adapterVersion = try container.decodeRequired(String.self, forKey: .adapterVersion)
        generation = try container.decodeRequired(Generation.self, forKey: .generation)
        support = try container.decodePreserved(SupportStatus.self, forKey: .support, strict: false)
        evidence = try container.decodeRequired([ProfileEvidence].self, forKey: .evidence)
        runtimeVerified = try container.decodeRequired(Bool.self, forKey: .runtimeVerified)
        capabilitiesDigest = try container.decodeRequiredNullable(Sha256Hex.self, forKey: .capabilitiesDigest)
        createdAt = try container.decodeRequired(IsoDateTime.self, forKey: .createdAt)
        updatedAt = try container.decodeRequired(IsoDateTime.self, forKey: .updatedAt)
        guard !surface.isEmpty, !version.isEmpty, !adapterVersion.isEmpty else { throw corrupt("invalid agent profile") }
    }

    enum CodingKeys: String, CodingKey {
        case id, deviceId, product, surface, version, adapterVersion, generation, support, evidence, runtimeVerified, capabilitiesDigest, createdAt, updatedAt
    }
}

public struct Artifact: Equatable, Sendable, Decodable {
    public let id: Id
    public let revisionId: Id
    public let adapterVersion: String
    public let profileKey: String
    public let digest: Sha256Hex
    public let objectKey: String
    public let createdAt: IsoDateTime

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeRequired(Id.self, forKey: .id)
        revisionId = try container.decodeRequired(Id.self, forKey: .revisionId)
        adapterVersion = try container.decodeRequired(String.self, forKey: .adapterVersion)
        profileKey = try container.decodeRequired(String.self, forKey: .profileKey)
        digest = try container.decodeRequired(Sha256Hex.self, forKey: .digest)
        objectKey = try container.decodeRequired(String.self, forKey: .objectKey)
        createdAt = try container.decodeRequired(IsoDateTime.self, forKey: .createdAt)
        guard !adapterVersion.isEmpty, !profileKey.isEmpty, !objectKey.isEmpty else { throw corrupt("invalid artifact") }
    }

    enum CodingKeys: String, CodingKey { case id, revisionId, adapterVersion, profileKey, digest, objectKey, createdAt }
}

public struct Job: Equatable, Sendable, Decodable {
    public let id: Id
    public let userId: Id
    public let type: PreservedValue<JobType>
    public let status: PreservedValue<JobStatus>
    public let payload: [String: JSONValue]
    public let attempts: Int
    public let runAt: IsoDateTime
    public let leaseId: Id?
    public let lastError: String?
    public let createdAt: IsoDateTime
    public let updatedAt: IsoDateTime

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeRequired(Id.self, forKey: .id)
        userId = try container.decodeRequired(Id.self, forKey: .userId)
        type = try container.decodePreserved(JobType.self, forKey: .type, strict: false)
        status = try container.decodePreserved(JobStatus.self, forKey: .status, strict: false)
        payload = try container.decodeRequired([String: JSONValue].self, forKey: .payload)
        attempts = try container.decodeRequired(Int.self, forKey: .attempts)
        runAt = try container.decodeRequired(IsoDateTime.self, forKey: .runAt)
        leaseId = try container.decodeRequiredNullable(Id.self, forKey: .leaseId)
        lastError = try container.decodeRequiredNullable(String.self, forKey: .lastError)
        createdAt = try container.decodeRequired(IsoDateTime.self, forKey: .createdAt)
        updatedAt = try container.decodeRequired(IsoDateTime.self, forKey: .updatedAt)
        guard attempts >= 0 else { throw corrupt("invalid job attempts") }
    }

    enum CodingKeys: String, CodingKey {
        case id, userId, type, status, payload, attempts, runAt, leaseId, lastError, createdAt, updatedAt
    }
}
