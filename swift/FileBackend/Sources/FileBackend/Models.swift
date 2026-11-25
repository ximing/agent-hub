import Foundation

/// Stable codes shared with the deployment vocabulary, plus the POC gate `disabled`.
public enum FileBackendCode: String, Codable, Sendable, Equatable {
    case externalWriteConflict = "EXTERNAL_WRITE_CONFLICT"
    case rootIdentityChanged = "ROOT_IDENTITY_CHANGED"
    case recoveryRequired = "RECOVERY_REQUIRED"
    case alreadyExists = "ALREADY_EXISTS"
    case automaticReplaceDisabled = "disabled"
    case preconditionFailed = "PRECONDITION_FAILED"
    case notFound = "NOT_FOUND"
    case io = "IO"
}

public struct FileBackendError: Error, Equatable, Sendable, CustomStringConvertible {
    public var code: FileBackendCode
    public var message: String
    public var preservedRelativePath: String?
    public var stagedRelativePath: String?
    public var liveRelativePath: String?
    public var errnoValue: Int32?

    public init(
        code: FileBackendCode,
        message: String,
        preservedRelativePath: String? = nil,
        stagedRelativePath: String? = nil,
        liveRelativePath: String? = nil,
        errnoValue: Int32? = nil
    ) {
        self.code = code
        self.message = message
        self.preservedRelativePath = preservedRelativePath
        self.stagedRelativePath = stagedRelativePath
        self.liveRelativePath = liveRelativePath
        self.errnoValue = errnoValue
    }

    public var description: String {
        var text = "\(code.rawValue): \(message)"
        if let errnoValue {
            text += " errno=\(errnoValue)"
        }
        if let preservedRelativePath {
            text += " preserved=\(preservedRelativePath)"
        }
        if let stagedRelativePath {
            text += " staged=\(stagedRelativePath)"
        }
        return text
    }
}

public enum ObjectKind: String, Codable, Sendable, Equatable {
    case file
    case directory
    case symlink
    case other
}

public struct VolumeIdentity: Equatable, Sendable, Codable {
    public var fsidA: Int32
    public var fsidB: Int32
    public var fstype: String
}

public struct FileIdentity: Equatable, Sendable, Codable {
    public var device: UInt64
    public var inode: UInt64
    public var fsidA: Int32
    public var fsidB: Int32
    public var mode: UInt32
    public var linkCount: Int
    public var kind: ObjectKind

    /// A captured value for conditional operations. Backends independently
    /// validate it against the anchored filesystem before performing a write.
    public init(device: UInt64, inode: UInt64, fsidA: Int32, fsidB: Int32,
                mode: UInt32, linkCount: Int, kind: ObjectKind) {
        self.device = device; self.inode = inode
        self.fsidA = fsidA; self.fsidB = fsidB
        self.mode = mode; self.linkCount = linkCount; self.kind = kind
    }
}

public struct ExpectedFile: Equatable, Sendable {
    public var sha256: String
    public var identity: FileIdentity

    public init(sha256: String, identity: FileIdentity) {
        self.sha256 = sha256
        self.identity = identity
    }
}

public struct ExpectedDirectory: Equatable, Sendable {
    public var identity: FileIdentity
    /// Relative path inside the directory → lowercase SHA-256 of file bytes.
    public var files: [String: String]

    public init(identity: FileIdentity, files: [String: String]) {
        self.identity = identity
        self.files = files
    }
}

/// SDK constants this process actually linked. Tests pin the numeric values.
public struct RuntimeFlags: Equatable, Sendable {
    public var oExcl: Int32
    public var oNofollow: Int32
    public var oDirectory: Int32
    public var oCloexec: Int32
    public var oCreat: Int32
    public var oNofollowAny: Int32
    public var fFullfsync: Int32
    public var fGetpath: Int32
    public var renameExcl: UInt32
    public var renameSwap: UInt32
    public var renameNofollowAny: UInt32
    public var atSymlinkNofollow: Int32
}

public struct FileBackendCapabilities: Equatable, Sendable {
    public var filesystemType: String
    public var volumeSupportsRenameExcl: Bool
    public var volumeSupportsRenameSwap: Bool
    public var exclusiveCreateVerified: Bool
    public var captureRenameVerified: Bool
    public var exclusivePublishVerified: Bool
    public var directoryExclusiveRenameVerified: Bool
    public var nofollowVerified: Bool
    public var journalVerified: Bool
    public var conflictSelfTestVerified: Bool
    /// Probes would allow automatic replace on this volume.
    public var probeWouldEnableAutomaticReplace: Bool
    /// Public replace/delete/directory switch. Never implied by a failed probe.
    public var enableAutomaticReplace: Bool
    public var enableExclusiveCreate: Bool
    public var runtimeFlags: RuntimeFlags
    public var probeNotes: [String]
    /// File publish primitive chosen after the probe. Empty when replace is not verified.
    public var filePublishPrimitive: String
    public var directoryPublishPrimitive: String
    public var capturePrimitive: String
}

public enum JournalPhase: String, Codable, Sendable, Equatable {
    /// Intent recorded. User-visible name not mutated.
    case prepared
    /// New bytes are durable in the managed area. User-visible name not mutated.
    case staged
    /// The inode that was at the user-visible name is in the managed recovery area.
    case preserved
    /// New object is linked or renamed onto the user-visible name. Not yet verified as committed.
    case replaced
    case committed
    case conflict
    case aborted

    var rank: Int {
        switch self {
        case .prepared: return 0
        case .staged: return 1
        case .preserved: return 2
        case .replaced: return 3
        case .committed: return 4
        case .conflict, .aborted: return 50
        }
    }
}

public enum FileOperation: String, Codable, Sendable, Equatable {
    case replaceFile
    case deleteFile
    case switchDirectory
}

public struct Attempt: Equatable, Sendable {
    public var id: String
    public var operation: FileOperation
    public var relativePath: String
    public var phase: JournalPhase

    public init(id: String, operation: FileOperation, relativePath: String, phase: JournalPhase) {
        self.id = id
        self.operation = operation
        self.relativePath = relativePath
        self.phase = phase
    }
}

public struct CapturedObject: Equatable, Sendable {
    public var relativePath: String
    public var sha256: String
    public var identity: FileIdentity
}

public enum MutationResult: Equatable, Sendable {
    case committed(targetSHA256: String, preserved: CapturedObject?)
    case conflict(
        code: FileBackendCode,
        preserved: CapturedObject?,
        staged: CapturedObject?,
        liveSHA256: String?
    )
    case stopped(phase: JournalPhase, preserved: CapturedObject?, staged: CapturedObject?)
    case recoveryRequired(message: String)
    case disabled
}

public struct JournalRecord: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var attemptID: String
    public var operation: FileOperation
    public var phase: JournalPhase
    public var relativePath: String
    public var expectedSHA256: String?
    public var expectedDevice: UInt64?
    public var expectedInode: UInt64?
    public var expectedMode: UInt32?
    public var expectedFiles: [String: String]?
    public var newSHA256: String?
    public var replacementFiles: [String: String]?
    public var stagedRelativePath: String?
    public var publishRelativePath: String?
    public var preservedRelativePath: String?
    public var stagedDevice: UInt64?
    public var stagedInode: UInt64?
    public var publishedDevice: UInt64?
    public var publishedInode: UInt64?
    public var probe: Bool
    public var preimageReaped: Bool
    public var updatedAt: String
}

public struct RecoveryAction: Equatable, Sendable {
    public var attemptID: String
    public var result: MutationResult
}

public struct ReapReport: Equatable, Sendable {
    public var removed: [String]
    public var retained: [String]
}

public enum FileDigest {
    public static func sha256(_ data: Data) -> String {
        CryptoSHA256.hex(data)
    }
}

struct ComponentIdentity: Equatable, Sendable {
    var name: String
    var device: UInt64
    var inode: UInt64
}

struct AttemptPaths: Equatable, Sendable {
    var stagingDir: String
    var recoveryDir: String
    var newBytes: String
    var publishFile: String
    var stagingTree: String
    var preserved: String
}

func attemptPaths(id: String, operation: FileOperation) -> AttemptPaths {
    let stagingDir = ".filebackend/staging/\(id)"
    let recoveryDir = ".filebackend/recovery/\(id)"
    return AttemptPaths(
        stagingDir: stagingDir,
        recoveryDir: recoveryDir,
        newBytes: recoveryDir + "/new-bytes",
        publishFile: stagingDir + "/publish",
        stagingTree: stagingDir + "/tree",
        preserved: recoveryDir + "/preserved"
    )
}
