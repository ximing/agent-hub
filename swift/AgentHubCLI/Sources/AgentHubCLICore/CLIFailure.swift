import AgentHubContract
import AgentHubCore
import Foundation

struct CLIFailure: Error {
    var exitCode: Int32
    var errorCode: String
    var message: String
    var details: JSONValue

    static func usage(_ message: String) -> CLIFailure {
        CLIFailure(exitCode: 2, errorCode: "VALIDATION", message: message, details: .null)
    }

    static func unauthenticated(_ message: String) -> CLIFailure {
        CLIFailure(exitCode: 3, errorCode: "UNAUTHENTICATED", message: message, details: .null)
    }

    static func network(_ message: String) -> CLIFailure {
        CLIFailure(exitCode: 6, errorCode: "NETWORK", message: message, details: .null)
    }

    static func localPermission(_ message: String) -> CLIFailure {
        CLIFailure(exitCode: 8, errorCode: "FORBIDDEN", message: message, details: .null)
    }

    static func server(_ server: HubServerError, fallback: Int32) -> CLIFailure {
        CLIFailure(
            exitCode: processExitCode(forServerCode: server.code, fallback: fallback),
            errorCode: server.code,
            message: server.message,
            details: server.details ?? .null
        )
    }
}

func processExitCode(forServerCode code: String, fallback: Int32) -> Int32 {
    switch code {
    case "VALIDATION", "NOT_FOUND":
        return 2
    case "UNAUTHENTICATED":
        return 3
    case "CONFLICT", "IDEMPOTENCY_REPLAY":
        return 4
    case "STALE_PLAN", "TARGET_PATH_CONFLICT", "EXTERNAL_WRITE_CONFLICT", "ROOT_IDENTITY_CHANGED", "RECOVERY_REQUIRED":
        return 5
    case "UNSUPPORTED", "TARGET_ISOLATION_UNSUPPORTED", "UNSUPPORTED_RULE_TRIGGER", "CROSS_READER_SEMANTIC_GAP",
         "PRECONDITION_FAILED", "PENDING_COMPILATION":
        return 7
    case "FORBIDDEN":
        return 8
    default:
        return fallback
    }
}

func mapClientError(_ error: HubClientError, deploy: Bool) -> CLIFailure {
    switch error {
    case let .transport(message):
        return .network(message)
    case .missingCredential:
        return .unauthenticated("authentication is required")
    case let .invalidRequest(message):
        return .usage(message)
    case let .decoding(message):
        return .usage("response did not match the contract: \(message)")
    case let .http(server):
        let fallback: Int32
        if server.status == 401 {
            fallback = 3
        } else if server.status == 403 {
            fallback = 8
        } else if server.status >= 500 {
            fallback = 6
        } else {
            fallback = 2
        }
        return .server(server, fallback: fallback)
    case let .conflict(server):
        return .server(server, fallback: deploy ? 5 : 4)
    case let .malformedHTTP(status):
        if status == 401 {
            return .unauthenticated("HTTP 401")
        }
        if status == 403 {
            return .localPermission("HTTP 403")
        }
        if status >= 500 {
            return .network("HTTP \(status)")
        }
        return .usage("HTTP \(status) was not a JSON error")
    }
}

/// Typed transport failures cross the CLI boundary once, without retrying a possible mutation.
/// Fixed messages never include NSError userInfo, URLs, credentials or underlying descriptions.
func mapTransportFailure(_ error: any Error) -> CLIFailure? {
    if error is CancellationError {
        return .network("Request was canceled; the server outcome is unknown.")
    }
    if let error = error as? URLError {
        return error.code == .cancelled
            ? .network("Request was canceled; the server outcome is unknown.")
            : .network("Network request failed; the server outcome is unknown.")
    }
    guard let error = error as? HTTPTransportError else { return nil }
    switch error {
    case .network(let code):
        return mapTransportFailure(URLError(code))
    case .deadlineExceeded:
        return .network("HTTP read deadline exceeded; the server outcome is unknown.")
    case .nonHTTPResponse:
        return .network("HTTP response was not readable; the server outcome is unknown.")
    case .redirectRejected, .tooManyRedirects:
        return .network("HTTP redirect was refused; the server outcome is unknown.")
    case .invalidBudget:
        return .usage("HTTP read budget is invalid.")
    case .declaredBodyTooLarge, .bodyTooLarge:
        return .usage("HTTP response exceeds the configured read budget; the server outcome is unknown.")
    case .disallowedURL:
        return .usage("HTTP destination is not allowed.")
    }
}
