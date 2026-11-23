public import FileBackend
import Foundation

public enum BeginAdmission: Equatable, Sendable {
    case accepted(attemptId: String, startBefore: Date)
    case stalePlan(String)
    case preconditionFailed(String)
}

public struct FixturePayload: Equatable, Sendable {
    public var operationId: String
    public var files: [String: Data]
    public var presetInput: String?
    public var presetLabel: String?
    public var manifestSlug: String?

    public init(
        operationId: String,
        files: [String: Data] = [:],
        presetInput: String? = nil,
        presetLabel: String? = nil,
        manifestSlug: String? = nil
    ) {
        self.operationId = operationId
        self.files = files
        self.presetInput = presetInput
        self.presetLabel = presetLabel
        self.manifestSlug = manifestSlug
    }
}

public struct DeploymentContext: Sendable {
    public var layout: DiscoveryLayout
    public var begin: BeginAdmission
    public var now: Date
    /// Explicit adoption of an existing preset or manifest entry. Same bytes do not grant delete rights.
    public var adoptExisting: Bool
    public var requireStrictIsolation: Bool
    public var forceDisableAutomaticReplace: Bool
    public var pendingCompilation: Bool
    public var blockedCapabilityDelta: String?
    public var currentOwnerSetDigest: String?
    public var currentLocalMappingGeneration: String?
    public var stopAfter: JournalPhase?

    public init(
        layout: DiscoveryLayout,
        begin: BeginAdmission,
        now: Date,
        adoptExisting: Bool = false,
        requireStrictIsolation: Bool = false,
        forceDisableAutomaticReplace: Bool = false,
        pendingCompilation: Bool = false,
        blockedCapabilityDelta: String? = nil,
        currentOwnerSetDigest: String? = nil,
        currentLocalMappingGeneration: String? = nil,
        stopAfter: JournalPhase? = nil
    ) {
        self.layout = layout
        self.begin = begin
        self.now = now
        self.adoptExisting = adoptExisting
        self.requireStrictIsolation = requireStrictIsolation
        self.forceDisableAutomaticReplace = forceDisableAutomaticReplace
        self.pendingCompilation = pendingCompilation
        self.blockedCapabilityDelta = blockedCapabilityDelta
        self.currentOwnerSetDigest = currentOwnerSetDigest
        self.currentLocalMappingGeneration = currentLocalMappingGeneration
        self.stopAfter = stopAfter
    }
}

public struct DeploymentOutcome: Equatable, Sendable {
    public var status: String
    public var code: String?
    public var message: String
    public var filesWritten: [String]
    public var ownerIdsAdvanced: [String]
    public var managementState: String?
    public var discoveryState: String?
    public var discoverySource: String?
    public var runtimeState: String?
    /// Always false until a profile's compiler gate is open. A fixture write is not a deployment.
    public var profileDeployable: Bool
    public var preservedRelativePaths: [String]
    public var stagedRelativePaths: [String]

    public init(
        status: String,
        code: String?,
        message: String,
        filesWritten: [String] = [],
        ownerIdsAdvanced: [String] = [],
        managementState: String? = nil,
        discoveryState: String? = nil,
        discoverySource: String? = nil,
        runtimeState: String? = nil,
        profileDeployable: Bool = false,
        preservedRelativePaths: [String] = [],
        stagedRelativePaths: [String] = []
    ) {
        self.status = status
        self.code = code
        self.message = message
        self.filesWritten = filesWritten
        self.ownerIdsAdvanced = ownerIdsAdvanced
        self.managementState = managementState
        self.discoveryState = discoveryState
        self.discoverySource = discoverySource
        self.runtimeState = runtimeState
        self.profileDeployable = profileDeployable
        self.preservedRelativePaths = preservedRelativePaths
        self.stagedRelativePaths = stagedRelativePaths
    }
}
