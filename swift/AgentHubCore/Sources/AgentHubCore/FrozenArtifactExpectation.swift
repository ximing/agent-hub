import AgentHubContract
import Foundation

public enum ArtifactPayloadKind: Equatable, Sendable { case file, tree }

public enum ArtifactLimitReason: Equatable, Sendable {
    case envelopeBytes(limit: Int)
    case fileBytes(limit: Int)
    case totalBytes(limit: Int)
    case fileCount(limit: Int)
    case invalidLimits
}

public enum ArtifactValidationError: Error, Equatable, Sendable {
    case invalidFrozenPlan
    case unsupportedOperation
    case unsupported(ArtifactLimitReason)
    case expiredPlan
    case expiredTicket
    case ticketArtifactMismatch
    case ticketRevisionMismatch
    case digestMismatch
    case layoutMismatch
    case invalidEnvelope
    case invalidPath
    case httpStatus(Int)

    public var code: String {
        switch self {
        case .unsupported, .unsupportedOperation: "UNSUPPORTED"
        case .expiredPlan, .expiredTicket: "STALE_PLAN"
        default: "PRECONDITION_FAILED"
        }
    }
}

/// Derived only from a complete, decoded Contract plan, never from browser state or a loose operation.
/// Contract decoding validates the owner-set digest; the server retains planDigest authority at begin.
public struct FrozenArtifactExpectation: Equatable, Sendable {
    public let planID: Id
    public let planDigest: Sha256Hex
    public let operationID: Id
    public let artifactID: Id
    public let resolvedRevisionIDs: Set<Id>
    public let outputDigest: Sha256Hex
    public let adapterDigest: Sha256Hex
    public let expectedPayloadKind: ArtifactPayloadKind
    public let planExpiry: Date

    public init(plan: DeploymentPlan, operationID: String) throws {
        var owners: [Id: OwnerSetMember] = [:]
        for member in plan.ownerSet {
            guard owners.updateValue(member, forKey: member.ownerId) == nil else {
                throw ArtifactValidationError.invalidFrozenPlan
            }
        }
        var operationIDs = Set<Id>()
        // Validate all frozen references, including operations other than the selected one.
        for operation in plan.operations {
            guard operationIDs.insert(operation.id).inserted,
                  Set(operation.ownerIds).count == operation.ownerIds.count,
                  !operation.ownerIds.isEmpty else { throw ArtifactValidationError.invalidFrozenPlan }
            for ownerID in operation.ownerIds {
                guard owners[ownerID] != nil else { throw ArtifactValidationError.invalidFrozenPlan }
            }
        }
        guard let operation = plan.operations.first(where: { $0.id.raw == operationID }),
              let artifact = operation.artifactId, let output = operation.outputDigest,
              let adapter = operation.adapterDigest, let expiry = artifactDate(plan.expiresAt.raw) else {
            throw ArtifactValidationError.invalidFrozenPlan
        }
        switch operation.kind {
        case .known(.upsertManagedFile): expectedPayloadKind = .file
        case .known(.replaceManagedDirectory): expectedPayloadKind = .tree
        default: throw ArtifactValidationError.unsupportedOperation
        }
        var revisions = Set<Id>()
        for ownerID in operation.ownerIds {
            guard let member = owners[ownerID] else { throw ArtifactValidationError.invalidFrozenPlan }
            revisions.insert(member.resolvedRevisionId)
        }
        planID = plan.id
        planDigest = plan.planDigest
        self.operationID = operation.id
        artifactID = artifact
        resolvedRevisionIDs = revisions
        outputDigest = output
        adapterDigest = adapter
        planExpiry = expiry
    }
}

func artifactDate(_ raw: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = formatter.date(from: raw) { return date }
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: raw)
}
