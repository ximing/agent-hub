import AgentHubCore
import Foundation

public struct PresentedFailure: Equatable, Sendable {
    public var code: String
    public var message: String
    public var status: Int?

    public init(code: String, message: String, status: Int?) {
        self.code = code
        self.message = message
        self.status = status
    }
}

public enum HubFailureMap {
    public static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    /// Read paths use nil to suppress cancellation UI; mutation paths keep an explicit outcome.
    public static func presentRead(_ error: Error) -> PresentedFailure? {
        isCancellation(error) ? nil : present(error)
    }

    /// Keeps the server `code` string. Known and unknown codes are not renamed.
    public static func present(_ error: Error) -> PresentedFailure {
        switch error {
        case is CancellationError:
            return PresentedFailure(code: "CANCELLED", message: "请求已取消，写入结果需另行确认。", status: nil)
        case let error as URLError where error.code == .cancelled:
            return PresentedFailure(code: "CANCELLED", message: "请求已取消，写入结果需另行确认。", status: nil)
        case let error as URLError:
            return PresentedFailure(code: "TRANSPORT", message: error.localizedDescription, status: nil)
        case let error as HTTPTransportError:
            return PresentedFailure(code: "TRANSPORT", message: error.localizedDescription, status: nil)
        case let error as GitHubHTTPError:
            return PresentedFailure(code: "GITHUB_HTTP", message: error.message, status: error.status)
        case let HubClientError.http(server):
            return PresentedFailure(code: server.code, message: server.message, status: server.status)
        case let HubClientError.conflict(server):
            return PresentedFailure(code: server.code, message: server.message, status: server.status)
        case let HubClientError.transport(message):
            return PresentedFailure(code: "TRANSPORT", message: message, status: nil)
        case HubClientError.missingCredential:
            return PresentedFailure(code: "MISSING_CREDENTIAL", message: "未登录。", status: nil)
        case let HubClientError.invalidRequest(message):
            return PresentedFailure(code: "INVALID_REQUEST", message: message, status: nil)
        case let HubClientError.decoding(message):
            return PresentedFailure(code: "DECODING", message: message, status: nil)
        case let HubClientError.malformedHTTP(status):
            return PresentedFailure(
                code: "MALFORMED_HTTP",
                message: "HTTP \(status) 的响应不是可解析的错误对象。",
                status: status
            )
        default:
            return PresentedFailure(code: "UNKNOWN", message: String(describing: error), status: nil)
        }
    }
}
