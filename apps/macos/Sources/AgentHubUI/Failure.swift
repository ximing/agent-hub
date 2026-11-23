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
    /// Keeps the server `code` string. Known and unknown codes are not renamed.
    public static func present(_ error: Error) -> PresentedFailure {
        switch error {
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
