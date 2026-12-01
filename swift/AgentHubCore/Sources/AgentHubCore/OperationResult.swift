import Foundation

/// Process exit codes shared by the CLI. Names match `swift/AgentHubCLI` help.
public enum ProcessExitCode {
    public static let success: Int32 = 0
    public static let validation: Int32 = 2
    public static let unauthenticated: Int32 = 3
    public static let conflict: Int32 = 4
    public static let localConflict: Int32 = 5
    public static let network: Int32 = 6
    public static let unsupported: Int32 = 7
    public static let forbidden: Int32 = 8

    public static func forServerCode(_ code: String, fallback: Int32) -> Int32 {
        switch code {
        case "VALIDATION", "NOT_FOUND":
            return validation
        case "UNAUTHENTICATED":
            return unauthenticated
        case "CONFLICT", "IDEMPOTENCY_REPLAY":
            return conflict
        case "STALE_PLAN", "TARGET_PATH_CONFLICT", "EXTERNAL_WRITE_CONFLICT", "ROOT_IDENTITY_CHANGED", "RECOVERY_REQUIRED":
            return localConflict
        case "UNSUPPORTED", "TARGET_ISOLATION_UNSUPPORTED", "UNSUPPORTED_RULE_TRIGGER", "CROSS_READER_SEMANTIC_GAP",
             "PRECONDITION_FAILED", "PENDING_COMPILATION":
            return unsupported
        case "FORBIDDEN":
            return forbidden
        default:
            return fallback
        }
    }
}

public enum OperationItemStatus: String, Codable, Sendable, Equatable {
    case completed
    case skipped
    case failed
    case pending
}

public struct OperationItemResult: Codable, Sendable, Equatable {
    public var target: String
    public var status: OperationItemStatus
    public var exitCode: Int32
    public var errorCode: String?
    public var message: String?

    public init(target: String, status: OperationItemStatus, exitCode: Int32, errorCode: String? = nil, message: String? = nil) {
        self.target = target
        self.status = status
        self.exitCode = exitCode
        self.errorCode = errorCode
        self.message = message
    }
}

/// One batch. Pending and failed items make `succeeded` false. An empty batch is not success.
public struct OperationBatchResult: Codable, Sendable, Equatable {
    public var completed: Int
    public var skipped: Int
    public var failed: Int
    public var pending: Int
    public var succeeded: Bool
    public var exitCode: Int32
    public var items: [OperationItemResult]

    public init(items: [OperationItemResult]) {
        self.items = items
        completed = items.filter { $0.status == .completed }.count
        skipped = items.filter { $0.status == .skipped }.count
        failed = items.filter { $0.status == .failed }.count
        pending = items.filter { $0.status == .pending }.count
        succeeded = !items.isEmpty && failed == 0 && pending == 0
        if succeeded {
            exitCode = ProcessExitCode.success
        } else {
            let blocking = items.filter { $0.status == .failed || $0.status == .pending }
            let codes = blocking.map { $0.exitCode == 0 ? ProcessExitCode.validation : $0.exitCode }
            exitCode = codes.max() ?? ProcessExitCode.validation
        }
    }
}

public enum FollowUpState: String, Codable, Sendable, Equatable {
    case notApplicable
    case recorded
    case pending
}

/// Local install can be true while receipt or metadata is still pending. `installed == false` is not success.
public struct PartialCompletion: Codable, Sendable, Equatable {
    public var installed: Bool
    public var receipt: FollowUpState
    public var metadata: FollowUpState

    public init(installed: Bool, receipt: FollowUpState, metadata: FollowUpState) {
        self.installed = installed
        self.receipt = receipt
        self.metadata = metadata
    }

    public var recordsLocalSuccess: Bool { installed }
}

public struct OperationProgress: Sendable, Equatable {
    public var phase: String
    public var message: String

    public init(phase: String, message: String) {
        self.phase = phase
        self.message = message
    }
}

public protocol OperationProgressSink: Sendable {
    func emit(_ event: OperationProgress)
}

public struct DiscardingProgressSink: OperationProgressSink {
    public init() {}
    public func emit(_ event: OperationProgress) {}
}

public final class CollectingProgressSink: OperationProgressSink, @unchecked Sendable {
    private let lock = NSLock()
    private var events: [OperationProgress] = []

    public init() {}

    public func emit(_ event: OperationProgress) {
        lock.lock()
        events.append(event)
        lock.unlock()
    }

    public func snapshot() -> [OperationProgress] {
        lock.lock()
        defer { lock.unlock() }
        return events
    }
}
