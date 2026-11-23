import Foundation

public struct LogicalPath: Equatable, Sendable, Decodable {
    public let root: PreservedValue<LogicalRoot>
    public let relativePath: String

    public init(from decoder: Decoder, strictRoot: Bool) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if strictRoot { try decoder.rejectUnknownKeys(Set(CodingKeys.allCases.map(\.rawValue))) }
        root = try container.decodePreserved(LogicalRoot.self, forKey: .root, strict: strictRoot)
        relativePath = try container.decodeRequired(String.self, forKey: .relativePath)
        if let issue = LogicalPaths.issue(rootRaw: root.raw, relativePath: relativePath) { throw corrupt(issue) }
    }

    public init(from decoder: Decoder) throws { try self.init(from: decoder, strictRoot: false) }

    enum CodingKeys: String, CodingKey, CaseIterable { case root, relativePath }
}

public struct NodeIdentity: Equatable, Sendable, Decodable {
    public let device: DecimalString
    public let inode: DecimalString

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        device = try container.decodeRequired(DecimalString.self, forKey: .device)
        inode = try container.decodeRequired(DecimalString.self, forKey: .inode)
    }

    enum CodingKeys: String, CodingKey { case device, inode }
}

public struct ExpectedExistingState: Equatable, Sendable, Decodable {
    public let kind: PreservedValue<ExistingNodeKind>
    public let digest: Sha256Hex?
    public let identity: NodeIdentity?
    public let mode: String?
    public let linkTarget: String?

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decodePreserved(ExistingNodeKind.self, forKey: .kind, strict: false)
        digest = try container.decodeRequiredNullable(Sha256Hex.self, forKey: .digest)
        identity = try container.decodeRequiredNullable(NodeIdentity.self, forKey: .identity)
        mode = try container.decodeRequiredNullable(String.self, forKey: .mode)
        linkTarget = try container.decodeRequiredNullable(String.self, forKey: .linkTarget)
        if let linkTarget, let issue = LogicalPaths.relativeIssue(linkTarget) {
            throw corrupt(issue)
        }
        guard case let .known(known) = kind else { return }
        switch known {
        case .absent:
            guard digest == nil, identity == nil, mode == nil, linkTarget == nil else {
                throw corrupt("absent state must have null digest, identity, mode, and linkTarget")
            }
        case .file:
            guard digest != nil, identity != nil, isMode(mode), linkTarget == nil else {
                throw corrupt("file state requires digest, identity, mode, and a null linkTarget")
            }
        case .directory:
            guard identity != nil, isMode(mode), linkTarget == nil else {
                throw corrupt("directory state requires identity, mode, and a null linkTarget")
            }
        case .symlink:
            guard identity != nil, isMode(mode), let linkTarget else { throw corrupt("symlink state requires identity, mode, and linkTarget") }
            if let issue = LogicalPaths.relativeIssue(linkTarget) { throw corrupt(issue) }
        }
    }

    enum CodingKeys: String, CodingKey { case kind, digest, identity, mode, linkTarget }
}

private func isMode(_ mode: String?) -> Bool {
    guard let mode else { return false }
    return matches(mode, pattern: #"^0[0-7]{3}$"#)
}

public struct OwnerSetMember: Equatable, Sendable, Decodable {
    public let ownerId: Id
    public let generation: Generation
    public let resolvedRevisionId: Id
    public let digest: Sha256Hex
    public let semantics: String

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ownerId = try container.decodeRequired(Id.self, forKey: .ownerId)
        generation = try container.decodeRequired(Generation.self, forKey: .generation)
        resolvedRevisionId = try container.decodeRequired(Id.self, forKey: .resolvedRevisionId)
        digest = try container.decodeRequired(Sha256Hex.self, forKey: .digest)
        semantics = try container.decodeRequired(String.self, forKey: .semantics)
        guard !semantics.isEmpty else { throw corrupt("owner semantics are empty") }
    }

    enum CodingKeys: String, CodingKey { case ownerId, generation, resolvedRevisionId, digest, semantics }
}

public struct PlanOperation: Equatable, Sendable, Decodable {
    public let id: Id
    public let kind: PreservedValue<LocalOperationKind>
    public let logicalPath: LogicalPath
    public let expectedExistingState: ExpectedExistingState
    public let outputDigest: Sha256Hex?
    public let ownerIds: [Id]
    public let artifactId: Id?
    public let adapterDigest: Sha256Hex?

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeRequired(Id.self, forKey: .id)
        kind = try container.decodePreserved(LocalOperationKind.self, forKey: .kind, strict: false)
        logicalPath = try container.decodeRequired(LogicalPath.self, forKey: .logicalPath)
        expectedExistingState = try container.decodeRequired(ExpectedExistingState.self, forKey: .expectedExistingState)
        outputDigest = try container.decodeRequiredNullable(Sha256Hex.self, forKey: .outputDigest)
        ownerIds = try container.decodeRequired([Id].self, forKey: .ownerIds)
        artifactId = try container.decodeRequiredNullable(Id.self, forKey: .artifactId)
        adapterDigest = try container.decodeRequiredNullable(Sha256Hex.self, forKey: .adapterDigest)
        guard !ownerIds.isEmpty else { throw corrupt("operation requires an owner") }
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, logicalPath, expectedExistingState, outputDigest, ownerIds, artifactId, adapterDigest
    }
}

public struct SemanticGapDiagnostic: Equatable, Sendable, Decodable {
    public let code: String
    public let reader: String
    public let semantic: String
    public let expression: PreservedValue<SemanticExpression>
    public let evidenceKind: PreservedValue<EvidenceKind>?
    public let message: String
    public let requiredSemantics: RequiredSemantics

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        code = try container.decodeRequired(String.self, forKey: .code)
        reader = try container.decodeRequired(String.self, forKey: .reader)
        semantic = try container.decodeRequired(String.self, forKey: .semantic)
        expression = try container.decodePreserved(SemanticExpression.self, forKey: .expression, strict: false)
        evidenceKind = try container.decodeRequiredNullablePreserved(EvidenceKind.self, forKey: .evidenceKind, strict: false)
        message = try container.decodeRequired(String.self, forKey: .message)
        requiredSemantics = try container.decodeRequired(RequiredSemantics.self, forKey: .requiredSemantics)
        guard code == "CROSS_READER_SEMANTIC_GAP", !reader.isEmpty, !semantic.isEmpty, !message.isEmpty else {
            throw corrupt("invalid semantic gap diagnostic")
        }
    }

    enum CodingKeys: String, CodingKey { case code, reader, semantic, expression, evidenceKind, message, requiredSemantics }
}

public struct GenerationRef: Equatable, Sendable, Decodable {
    public let id: Id
    public let generation: Generation

    public init(from decoder: Decoder, strict: Bool) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if strict { try decoder.rejectUnknownKeys(Set(CodingKeys.allCases.map(\.rawValue))) }
        id = try container.decodeRequired(Id.self, forKey: .id)
        generation = try container.decodeRequired(Generation.self, forKey: .generation)
    }

    public init(from decoder: Decoder) throws { try self.init(from: decoder, strict: false) }

    enum CodingKeys: String, CodingKey, CaseIterable { case id, generation }
}

public struct GenerationSnapshot: Equatable, Sendable, Decodable {
    public let bindings: [GenerationRef]
    public let subscriptions: [GenerationRef]
    public let deviceProjects: [GenerationRef]
    public let agentProfiles: [GenerationRef]

    public init(from decoder: Decoder, strict: Bool) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if strict { try decoder.rejectUnknownKeys(Set(CodingKeys.allCases.map(\.rawValue))) }
        bindings = try Self.decodeRefs(container, key: .bindings, strict: strict)
        subscriptions = try Self.decodeRefs(container, key: .subscriptions, strict: strict)
        deviceProjects = try Self.decodeRefs(container, key: .deviceProjects, strict: strict)
        agentProfiles = try Self.decodeRefs(container, key: .agentProfiles, strict: strict)
    }

    public init(from decoder: Decoder) throws { try self.init(from: decoder, strict: false) }

    enum CodingKeys: String, CodingKey, CaseIterable { case bindings, subscriptions, deviceProjects, agentProfiles }

    private static func decodeRefs(_ container: KeyedDecodingContainer<CodingKeys>, key: CodingKeys, strict: Bool) throws -> [GenerationRef] {
        var nested = try container.nestedUnkeyedContainer(forKey: key)
        var values: [GenerationRef] = []
        while !nested.isAtEnd {
            values.append(try GenerationRef(from: nested.superDecoder(), strict: strict))
        }
        return values
    }
}

public struct DeploymentPlan: Equatable, Sendable, Decodable {
    public let id: Id
    public let deviceId: Id
    public let localInstanceId: Id
    public let planDigest: Sha256Hex
    public let expiresAt: IsoDateTime
    public let ownerSetDigest: Sha256Hex
    public let ownerSet: [OwnerSetMember]
    public let targetGroupId: String
    public let localMappingGeneration: Generation
    public let rootIdentityDigest: Sha256Hex
    public let generations: GenerationSnapshot
    public let capabilitySnapshotDigest: Sha256Hex
    public let operations: [PlanOperation]
    public let diagnostics: [SemanticGapDiagnostic]

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeRequired(Id.self, forKey: .id)
        deviceId = try container.decodeRequired(Id.self, forKey: .deviceId)
        localInstanceId = try container.decodeRequired(Id.self, forKey: .localInstanceId)
        planDigest = try container.decodeRequired(Sha256Hex.self, forKey: .planDigest)
        expiresAt = try container.decodeRequired(IsoDateTime.self, forKey: .expiresAt)
        ownerSetDigest = try container.decodeRequired(Sha256Hex.self, forKey: .ownerSetDigest)
        ownerSet = try container.decodeRequired([OwnerSetMember].self, forKey: .ownerSet)
        targetGroupId = try container.decodeRequired(String.self, forKey: .targetGroupId)
        localMappingGeneration = try container.decodeRequired(Generation.self, forKey: .localMappingGeneration)
        rootIdentityDigest = try container.decodeRequired(Sha256Hex.self, forKey: .rootIdentityDigest)
        generations = try container.decodeRequired(GenerationSnapshot.self, forKey: .generations)
        capabilitySnapshotDigest = try container.decodeRequired(Sha256Hex.self, forKey: .capabilitySnapshotDigest)
        operations = try container.decodeRequired([PlanOperation].self, forKey: .operations)
        diagnostics = try container.decodeRequired([SemanticGapDiagnostic].self, forKey: .diagnostics)
        if let issue = LogicalPaths.targetGroupIssue(targetGroupId) { throw corrupt(issue) }
        guard !ownerSet.isEmpty, !operations.isEmpty else { throw corrupt("deployment plan is empty") }
        let digest = OwnerSetDigest.hex(ownerSet)
        guard digest == ownerSetDigest.raw else { throw corrupt("ownerSetDigest does not match ownerSet") }
    }

    enum CodingKeys: String, CodingKey {
        case id, deviceId, localInstanceId, planDigest, expiresAt, ownerSetDigest, ownerSet, targetGroupId
        case localMappingGeneration, rootIdentityDigest, generations, capabilitySnapshotDigest, operations, diagnostics
    }
}

public struct OwnershipBaselineSummary: Equatable, Sendable, Decodable {
    public let baselineId: Id
    public let digest: Sha256Hex
    public let originallyPresent: Bool
    public let logicalPath: LogicalPath
    public let ownerIds: [Id]

    public init(from decoder: Decoder, strict: Bool) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if strict { try decoder.rejectUnknownKeys(Set(CodingKeys.allCases.map(\.rawValue))) }
        baselineId = try container.decodeRequired(Id.self, forKey: .baselineId)
        digest = try container.decodeRequired(Sha256Hex.self, forKey: .digest)
        originallyPresent = try container.decodeRequired(Bool.self, forKey: .originallyPresent)
        logicalPath = try LogicalPath(from: container.superDecoder(forKey: .logicalPath), strictRoot: strict)
        ownerIds = try container.decodeRequired([Id].self, forKey: .ownerIds)
        guard !ownerIds.isEmpty else { throw corrupt("baseline requires an owner") }
    }

    public init(from decoder: Decoder) throws { try self.init(from: decoder, strict: false) }

    enum CodingKeys: String, CodingKey, CaseIterable { case baselineId, digest, originallyPresent, logicalPath, ownerIds }
}

public struct TransactionPreimageSummary: Equatable, Sendable, Decodable {
    public let preimageId: Id
    public let digest: Sha256Hex
    public let phase: PreservedValue<DeploymentPhase>
    public let logicalPath: LogicalPath
    public let capturedAt: IsoDateTime

    public init(from decoder: Decoder, strict: Bool) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if strict { try decoder.rejectUnknownKeys(Set(CodingKeys.allCases.map(\.rawValue))) }
        preimageId = try container.decodeRequired(Id.self, forKey: .preimageId)
        digest = try container.decodeRequired(Sha256Hex.self, forKey: .digest)
        phase = try container.decodePreserved(DeploymentPhase.self, forKey: .phase, strict: strict)
        logicalPath = try LogicalPath(from: container.superDecoder(forKey: .logicalPath), strictRoot: strict)
        capturedAt = try container.decodeRequired(IsoDateTime.self, forKey: .capturedAt)
    }

    public init(from decoder: Decoder) throws { try self.init(from: decoder, strict: false) }

    enum CodingKeys: String, CodingKey, CaseIterable { case preimageId, digest, phase, logicalPath, capturedAt }
}

public struct BeginDeploymentRequest: Equatable, Sendable, Decodable {
    public let planDigest: Sha256Hex
    public let ownerSetDigest: Sha256Hex
    public let generations: GenerationSnapshot
    public let localMappingGeneration: Generation
    public let rootIdentityDigest: Sha256Hex
    public let ownershipBaseline: OwnershipBaselineSummary?
    public let transactionPreimage: TransactionPreimageSummary?

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try decoder.rejectUnknownKeys(Set(CodingKeys.allCases.map(\.rawValue)))
        planDigest = try container.decodeRequired(Sha256Hex.self, forKey: .planDigest)
        ownerSetDigest = try container.decodeRequired(Sha256Hex.self, forKey: .ownerSetDigest)
        generations = try GenerationSnapshot(from: container.superDecoder(forKey: .generations), strict: true)
        localMappingGeneration = try container.decodeRequired(Generation.self, forKey: .localMappingGeneration)
        rootIdentityDigest = try container.decodeRequired(Sha256Hex.self, forKey: .rootIdentityDigest)
        if try container.decodeNil(forKey: .ownershipBaseline) {
            ownershipBaseline = nil
        } else {
            ownershipBaseline = try OwnershipBaselineSummary(from: container.superDecoder(forKey: .ownershipBaseline), strict: true)
        }
        if try container.decodeNil(forKey: .transactionPreimage) {
            transactionPreimage = nil
        } else {
            transactionPreimage = try TransactionPreimageSummary(from: container.superDecoder(forKey: .transactionPreimage), strict: true)
        }
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case planDigest, ownerSetDigest, generations, localMappingGeneration, rootIdentityDigest, ownershipBaseline, transactionPreimage
    }
}

public struct BeginDeploymentResponse: Equatable, Sendable, Decodable {
    public let attemptId: Id
    public let planId: Id
    public let acceptedGenerationSnapshot: GenerationSnapshot
    public let startBefore: IsoDateTime
    public let phase: PreservedValue<DeploymentPhase>

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        attemptId = try container.decodeRequired(Id.self, forKey: .attemptId)
        planId = try container.decodeRequired(Id.self, forKey: .planId)
        acceptedGenerationSnapshot = try container.decodeRequired(GenerationSnapshot.self, forKey: .acceptedGenerationSnapshot)
        startBefore = try container.decodeRequired(IsoDateTime.self, forKey: .startBefore)
        phase = try container.decodePreserved(DeploymentPhase.self, forKey: .phase, strict: false)
    }

    enum CodingKeys: String, CodingKey { case attemptId, planId, acceptedGenerationSnapshot, startBefore, phase }
}

public struct ReceiptFileHash: Equatable, Sendable, Decodable {
    public let logicalPath: LogicalPath
    public let digest: Sha256Hex

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        logicalPath = try container.decodeRequired(LogicalPath.self, forKey: .logicalPath)
        digest = try container.decodeRequired(Sha256Hex.self, forKey: .digest)
    }

    enum CodingKeys: String, CodingKey { case logicalPath, digest }
}

public struct ReceiptError: Equatable, Sendable, Decodable {
    public let code: PreservedValue<ErrorCode>
    public let message: String
    public let details: JSONValue

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        code = try container.decodePreserved(ErrorCode.self, forKey: .code, strict: false)
        message = try container.decodeRequired(String.self, forKey: .message)
        details = try container.decodeRequired(JSONValue.self, forKey: .details)
        guard !message.isEmpty else { throw corrupt("error message is empty") }
    }

    enum CodingKeys: String, CodingKey { case code, message, details }
}

public struct DeploymentReceipt: Equatable, Sendable, Decodable {
    public let id: Id
    public let planId: Id
    public let operationId: Id
    public let attemptId: Id
    public let phase: PreservedValue<DeploymentPhase>
    public let groupId: String
    public let ownerSetDigest: Sha256Hex
    public let outputDigest: Sha256Hex?
    public let fileHashes: [ReceiptFileHash]
    public let managementState: PreservedValue<ManagementState>
    public let discoveryState: PreservedValue<DiscoveryState>
    public let discoverySource: String?
    public let runtimeState: PreservedValue<RuntimeState>
    public let error: ReceiptError?
    public let appliedAt: IsoDateTime
    public let ownershipBaseline: OwnershipBaselineSummary?
    public let transactionPreimage: TransactionPreimageSummary?

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeRequired(Id.self, forKey: .id)
        planId = try container.decodeRequired(Id.self, forKey: .planId)
        operationId = try container.decodeRequired(Id.self, forKey: .operationId)
        attemptId = try container.decodeRequired(Id.self, forKey: .attemptId)
        phase = try container.decodePreserved(DeploymentPhase.self, forKey: .phase, strict: false)
        groupId = try container.decodeRequired(String.self, forKey: .groupId)
        ownerSetDigest = try container.decodeRequired(Sha256Hex.self, forKey: .ownerSetDigest)
        outputDigest = try container.decodeRequiredNullable(Sha256Hex.self, forKey: .outputDigest)
        fileHashes = try container.decodeRequired([ReceiptFileHash].self, forKey: .fileHashes)
        managementState = try container.decodePreserved(ManagementState.self, forKey: .managementState, strict: false)
        discoveryState = try container.decodePreserved(DiscoveryState.self, forKey: .discoveryState, strict: false)
        discoverySource = try container.decodeRequiredNullable(String.self, forKey: .discoverySource)
        runtimeState = try container.decodePreserved(RuntimeState.self, forKey: .runtimeState, strict: false)
        error = try container.decodeRequiredNullable(ReceiptError.self, forKey: .error)
        appliedAt = try container.decodeRequired(IsoDateTime.self, forKey: .appliedAt)
        ownershipBaseline = try container.decodeRequiredNullable(OwnershipBaselineSummary.self, forKey: .ownershipBaseline)
        transactionPreimage = try container.decodeRequiredNullable(TransactionPreimageSummary.self, forKey: .transactionPreimage)
        if let issue = LogicalPaths.targetGroupIssue(groupId) { throw corrupt(issue) }
    }

    enum CodingKeys: String, CodingKey {
        case id, planId, operationId, attemptId, phase, groupId, ownerSetDigest, outputDigest, fileHashes
        case managementState, discoveryState, discoverySource, runtimeState, error, appliedAt, ownershipBaseline, transactionPreimage
    }
}

public struct DesiredState: Equatable, Sendable, Decodable {
    public let deviceId: Id
    public let cursor: Cursor
    public let generatedAt: IsoDateTime
    public let bindings: [Binding]
    public let subscriptions: [DeviceSubscription]
    public let deviceProjects: [DeviceProject]
    public let agentProfiles: [AgentProfile]
    public let artifacts: [Artifact]

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        deviceId = try container.decodeRequired(Id.self, forKey: .deviceId)
        cursor = try container.decodeRequired(Cursor.self, forKey: .cursor)
        generatedAt = try container.decodeRequired(IsoDateTime.self, forKey: .generatedAt)
        bindings = try container.decodeRequired([Binding].self, forKey: .bindings)
        subscriptions = try container.decodeRequired([DeviceSubscription].self, forKey: .subscriptions)
        deviceProjects = try container.decodeRequired([DeviceProject].self, forKey: .deviceProjects)
        agentProfiles = try container.decodeRequired([AgentProfile].self, forKey: .agentProfiles)
        artifacts = try container.decodeRequired([Artifact].self, forKey: .artifacts)
    }

    enum CodingKeys: String, CodingKey {
        case deviceId, cursor, generatedAt, bindings, subscriptions, deviceProjects, agentProfiles, artifacts
    }
}

public struct SyncChange: Equatable, Sendable, Decodable {
    public let sequence: Cursor
    public let resource: PreservedValue<SyncResource>
    public let resourceId: Id?
    public let revisionId: Id?
    public let op: PreservedValue<SyncOp>
    public let occurredAt: IsoDateTime

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sequence = try container.decodeRequired(Cursor.self, forKey: .sequence)
        resource = try container.decodePreserved(SyncResource.self, forKey: .resource, strict: false)
        resourceId = try container.decodeRequiredNullable(Id.self, forKey: .resourceId)
        revisionId = try container.decodeRequiredNullable(Id.self, forKey: .revisionId)
        op = try container.decodePreserved(SyncOp.self, forKey: .op, strict: false)
        occurredAt = try container.decodeRequired(IsoDateTime.self, forKey: .occurredAt)
    }

    enum CodingKeys: String, CodingKey { case sequence, resource, resourceId, revisionId, op, occurredAt }
}

public struct SyncPage: Equatable, Sendable, Decodable {
    public let cursor: Cursor
    public let resetRequired: Bool
    public let more: Bool
    public let changes: [SyncChange]

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        cursor = try container.decodeRequired(Cursor.self, forKey: .cursor)
        resetRequired = try container.decodeRequired(Bool.self, forKey: .resetRequired)
        more = try container.decodeRequired(Bool.self, forKey: .more)
        changes = try container.decodeRequired([SyncChange].self, forKey: .changes)
    }

    enum CodingKeys: String, CodingKey { case cursor, resetRequired, more, changes }
}

public struct HttpErrorBody: Equatable, Sendable, Decodable {
    public let error: ReceiptError

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        error = try container.decodeRequired(ReceiptError.self, forKey: .error)
    }

    enum CodingKeys: String, CodingKey { case error }
}

public struct CliEnvelope: Equatable, Sendable, Decodable {
    public let ok: Bool
    public let data: JSONValue
    public let error: ReceiptError?
    public let requestId: String

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = try container.decodeRequired(Bool.self, forKey: .ok)
        data = try container.decodeRequired(JSONValue.self, forKey: .data)
        error = try container.decodeRequiredNullable(ReceiptError.self, forKey: .error)
        requestId = try container.decodeRequired(String.self, forKey: .requestId)
        guard !requestId.isEmpty else { throw corrupt("requestId is empty") }
        if ok && error != nil { throw corrupt("successful CLI envelope must have null error") }
        if !ok && error == nil { throw corrupt("failed CLI envelope requires error") }
        if !ok && data != .null { throw corrupt("failed CLI envelope must have null data") }
    }

    enum CodingKeys: String, CodingKey { case ok, data, error, requestId }
}
