import AgentHubContract
import Foundation

/// Auth routes already implemented by `HubAPIClient`. Callers supply the bearer per call.
@MainActor
public protocol AuthenticationAPI: AnyObject {
    func login(_ request: LoginRequest) async throws -> LoginResponse
    func register(_ request: LoginRequest) async throws -> LoginResponse
    func oidcStatus() async throws -> OidcStatus
    func exchangeOidc(code: String) async throws -> LoginResponse
    func me() async throws -> Me
    func createDevice(_ request: CreateDeviceRequest, idempotencyKey: String) async throws -> Device
    func issueAccessToken(_ request: IssueAccessTokenBody, idempotencyKey: String) async throws -> IssueAccessTokenResponse
    func revokeAccessToken(id: String) async throws -> RevokeAccessTokenResponse
    func revokeDeviceCredential(deviceId: String) async throws -> RevokeAccessTokenResponse
}

/// One `HubAPIClient` seen through `AuthenticationAPI`. The client still does not write Keychain.
@MainActor
public final class HubAuthenticationClient: AuthenticationAPI {
    private let client: HubAPIClient

    public init(client: HubAPIClient) {
        self.client = client
    }

    public func login(_ request: LoginRequest) async throws -> LoginResponse {
        try await client.login(request)
    }

    public func register(_ request: LoginRequest) async throws -> LoginResponse {
        try await client.register(request)
    }

    public func oidcStatus() async throws -> OidcStatus {
        try await client.oidcStatus()
    }

    public func exchangeOidc(code: String) async throws -> LoginResponse {
        try await client.exchangeOidc(OidcExchangeRequest(code: code))
    }

    public func me() async throws -> Me {
        try await client.me()
    }

    public func createDevice(_ request: CreateDeviceRequest, idempotencyKey: String) async throws -> Device {
        try await client.createDevice(request, idempotencyKey: idempotencyKey)
    }

    public func issueAccessToken(_ request: IssueAccessTokenBody, idempotencyKey: String) async throws -> IssueAccessTokenResponse {
        try await client.issueAccessToken(request, idempotencyKey: idempotencyKey)
    }

    public func revokeAccessToken(id: String) async throws -> RevokeAccessTokenResponse {
        try await client.revokeAccessToken(id: id)
    }

    public func revokeDeviceCredential(deviceId: String) async throws -> RevokeAccessTokenResponse {
        try await client.revokeDeviceCredential(deviceId: deviceId)
    }
}

public enum AuthenticationTokenLabel {
    public static let app = "agent-hub-macos"
    public static let cli = "agent-hub-cli"
}

/// Host name shown to the server. It is not the device identity; the ledger id is.
public enum AuthenticationDeviceName {
    public static func current(hostName: String = ProcessInfo.processInfo.hostName) -> String {
        let host = hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = host.isEmpty ? "Mac" : host
        return String(name.prefix(200))
    }
}
