import AgentHubContract
import FileBackend
import Foundation
import os

public enum DiagnosticCategory: String, CaseIterable, Sendable {
    case api, `import`, deploy, recovery, ui, cli
}

public enum DiagnosticAction: String, Sendable {
    case httpRequest, boundedRead, apply, fixtureApply, recover, command
    // Available to artifact/model owners without coupling diagnostics to their state machines.
    case artifactValidation, modelRead, modelWrite, poll
}

public enum DiagnosticPhase: String, Sendable {
    case started, succeeded, failed, canceled, refused, applying, filesApplied
    case partiallyApplied, recoveryRequired, conflict, interrupted, unknown
}

/// No associated free text. Contract codes are closed enums; unknown wire codes stay unknown here.
public enum DiagnosticErrorCode: Equatable, Sendable {
    case server(ErrorCode)
    case unknown, canceled, network, timedOut, invalidBudget, nonHTTPResponse
    case declaredBodyTooLarge, bodyTooLarge, deadlineExceeded, disallowedURL
    case redirectRejected, tooManyRedirects, decoding, io, interrupted, disabled, httpStatus

    public var rawValue: String {
        switch self {
        case .server(let code): code.rawValue
        case .unknown: "unknown"
        case .canceled: "canceled"
        case .network: "network"
        case .timedOut: "timedOut"
        case .invalidBudget: "invalidBudget"
        case .nonHTTPResponse: "nonHTTPResponse"
        case .declaredBodyTooLarge: "declaredBodyTooLarge"
        case .bodyTooLarge: "bodyTooLarge"
        case .deadlineExceeded: "deadlineExceeded"
        case .disallowedURL: "disallowedURL"
        case .redirectRejected: "redirectRejected"
        case .tooManyRedirects: "tooManyRedirects"
        case .decoding: "decoding"
        case .io: "io"
        case .interrupted: "interrupted"
        case .disabled: "disabled"
        case .httpStatus: "httpStatus"
        }
    }

    public static func serverCode(_ raw: String) -> Self {
        ErrorCode(rawValue: raw).map(Self.server) ?? .unknown
    }

    public static func localOrServerCode(_ raw: String) -> Self {
        switch raw {
        case "NETWORK": .network
        case "IO": .io
        case "INTERRUPTED": .interrupted
        case "disabled": .disabled
        default: serverCode(raw)
        }
    }

    /// Reads only typed discriminants, never description, localizedDescription or NSError.userInfo.
    public static func classify(_ error: any Error) -> Self {
        if error is CancellationError { return .canceled }
        if let error = error as? URLError {
            switch error.code {
            case .cancelled: return .canceled
            case .timedOut: return .timedOut
            default: return .network
            }
        }
        if let error = error as? HTTPTransportError {
            switch error {
            case .invalidBudget: return .invalidBudget
            case .nonHTTPResponse: return .nonHTTPResponse
            case .declaredBodyTooLarge: return .declaredBodyTooLarge
            case .bodyTooLarge: return .bodyTooLarge
            case .deadlineExceeded: return .deadlineExceeded
            case .disallowedURL: return .disallowedURL
            case .redirectRejected: return .redirectRejected
            case .tooManyRedirects: return .tooManyRedirects
            case .network(let code): return classify(URLError(code))
            }
        }
        if let error = error as? HubClientError {
            switch error {
            case .http(let server), .conflict(let server): return serverCode(server.code)
            case .missingCredential: return .server(.UNAUTHENTICATED)
            case .invalidRequest: return .server(.VALIDATION)
            case .decoding: return .decoding
            case .transport: return .network
            case .malformedHTTP: return .httpStatus
            }
        }
        if let error = error as? FileBackendError { return localOrServerCode(error.code.rawValue) }
        if let error = error as? DeploymentPathError {
            switch error {
            case .refusingRealHome, .refusingRealAgentDirectory: return .server(.PRECONDITION_FAILED)
            case .symlinkRoot: return .server(.ROOT_IDENTITY_CHANGED)
            case .io: return .io
            }
        }
        return .unknown
    }
}

/// Only UUIDs or namespaced IDs (req-/req_/request-/request_/attempt-/attempt_) are retained.
/// Invalid input is discarded, not truncated, hashed, escaped or partially redacted.
public struct DiagnosticCorrelationID: Equatable, Sendable {
    public enum Disposition: String, Sendable { case absent, accepted, rejected }
    public let disposition: Disposition
    public let rawValue: String

    public init(_ raw: String?) {
        guard let raw else { disposition = .absent; rawValue = "absent"; return }
        let bytes = raw.utf8
        let allowed = !bytes.isEmpty && bytes.count <= 64 && bytes.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
        guard allowed else { disposition = .rejected; rawValue = "rejected"; return }
        let lower = raw.lowercased()
        let namespace = ["req-", "req_", "request-", "request_", "attempt-", "attempt_"].contains {
            lower.hasPrefix($0) && lower.count > $0.count
        }
        let credentialMarker = ["ghp_", "github_pat_", "pat", "sk-", "sk_", "token", "bearer", "password", "secret"].contains {
            lower.contains($0)
        }
        guard !credentialMarker, UUID(uuidString: raw) != nil || namespace else {
            disposition = .rejected; rawValue = "rejected"; return
        }
        disposition = .accepted
        rawValue = raw
    }
}

/// The entire sink input is immutable and allowlisted. There is deliberately no message/context bag.
public struct DiagnosticEvent: Equatable, Sendable {
    public let category: DiagnosticCategory
    public let action: DiagnosticAction
    public let phase: DiagnosticPhase
    public let errorCode: DiagnosticErrorCode?
    public let httpStatus: Int?
    public let elapsedMilliseconds: Double?
    public let byteCount: Int?
    public let requestId: DiagnosticCorrelationID
    public let attemptId: DiagnosticCorrelationID

    public init(
        category: DiagnosticCategory, action: DiagnosticAction, phase: DiagnosticPhase,
        errorCode: DiagnosticErrorCode? = nil, httpStatus: Int? = nil,
        elapsedMilliseconds: Double? = nil, byteCount: Int? = nil,
        requestId: String? = nil, attemptId: String? = nil
    ) {
        self.category = category
        self.action = action
        self.phase = phase
        self.errorCode = errorCode
        self.httpStatus = httpStatus.flatMap { (100...599).contains($0) ? $0 : nil }
        self.elapsedMilliseconds = elapsedMilliseconds.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        self.byteCount = byteCount.flatMap { $0 >= 0 ? $0 : nil }
        self.requestId = DiagnosticCorrelationID(requestId)
        self.attemptId = DiagnosticCorrelationID(attemptId)
    }

    public static func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Double {
        let duration = start.duration(to: .now).components
        return max(0, Double(duration.seconds) * 1_000 + Double(duration.attoseconds) / 1e15)
    }
}

public protocol DiagnosticSink: Sendable {
    /// Implementations must be thread safe and must not perform business actions.
    func record(_ event: DiagnosticEvent)
}

/// Instance-owned, immutable loggers. OSLog is separate from Activity, journal and diagnostic export.
public struct OSLogDiagnosticSink: DiagnosticSink {
    private let loggers: [DiagnosticCategory: Logger]

    public init() {
        loggers = Dictionary(uniqueKeysWithValues: DiagnosticCategory.allCases.map {
            ($0, Logger(subsystem: "com.agenthub.diagnostics", category: $0.rawValue))
        })
    }

    public func record(_ event: DiagnosticEvent) {
        guard let logger = loggers[event.category] else { return }
        // Only already-constrained values reach interpolation; privacy is not the filter.
        logger.log("action=\(event.action.rawValue, privacy: .public) phase=\(event.phase.rawValue, privacy: .public) code=\(event.errorCode?.rawValue ?? "none", privacy: .public) status=\(event.httpStatus ?? -1) elapsed_ms=\(event.elapsedMilliseconds ?? -1) bytes=\(event.byteCount ?? -1) requestId=\(event.requestId.rawValue, privacy: .public) attemptId=\(event.attemptId.rawValue, privacy: .public)")
    }
}

extension NetworkPurpose {
    var diagnosticCategory: DiagnosticCategory {
        switch self {
        case .hubAPI, .artifact: .api
        case .gitHubAPI, .gitHubAuthenticatedAPI, .gitHubRaw: .import
        }
    }
}
