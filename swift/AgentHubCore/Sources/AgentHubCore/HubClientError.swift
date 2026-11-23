public import AgentHubContract
import Foundation

public struct HubServerError: Equatable, Sendable {
    public var status: Int
    public var code: String
    public var message: String
    /// Present JSON, including null. Nil when the server omitted `details`.
    public var details: JSONValue?

    public init(status: Int, code: String, message: String, details: JSONValue?) {
        self.status = status
        self.code = code
        self.message = message
        self.details = details
    }

    /// Server `code` kept verbatim. Known values stay classified; unknown strings are not remapped.
    public var codePreserved: PreservedValue<ErrorCode> {
        if let known = ErrorCode(rawValue: code) {
            return .known(known)
        }
        return .unknown(code)
    }
}

public enum HubClientError: Error, Equatable, Sendable {
    /// Network or transport failure. This is not a completed deployment or a successful mutation.
    case transport(String)
    case missingCredential
    case invalidRequest(String)
    /// 2xx body did not decode as the documented resource.
    case decoding(String)
    /// Non-409 HTTP error. `code` is the server value when the error envelope parsed.
    case http(HubServerError)
    /// HTTP 409. `code` stays the server value (`CONFLICT`, `STALE_PLAN`, or an unknown string).
    case conflict(HubServerError)
    /// Non-2xx body was not `{error:{code,message,details?}}`.
    case malformedHTTP(status: Int)
}
