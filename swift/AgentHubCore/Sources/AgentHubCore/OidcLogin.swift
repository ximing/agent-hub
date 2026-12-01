import Foundation

public enum OidcCallback: Equatable, Sendable {
    case code(String)
    case failure(String)
    case invalid

    public static func parse(_ url: URL) -> OidcCallback {
        guard url.scheme?.lowercased() == "agenthub" else { return .invalid }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let error = items.first(where: { $0.name == "error" })?.value, !error.isEmpty {
            return .failure(error)
        }
        if let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty {
            return .code(code)
        }
        return .invalid
    }
}

public enum OidcStart {
    public static let callbackScheme = "agenthub"
    public static let callbackURL = "agenthub://oidc/callback"

    public static func url(base: URL) -> URL? {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        let basePath = components.path
        if basePath.isEmpty || basePath == "/" {
            components.path = "/api/v1/auth/oidc/start"
        } else {
            let trimmed = basePath.hasSuffix("/") ? String(basePath.dropLast()) : basePath
            components.path = trimmed + "/api/v1/auth/oidc/start"
        }
        components.query = nil
        components.fragment = nil
        return components.url
    }
}

public enum OidcLoginMessage {
    public static func text(for code: String) -> String {
        switch code {
        case "OIDC_DENIED":
            return "统一账号登录被拒绝。若账号已停用，请联系管理员。"
        case "OIDC_UNAVAILABLE":
            return "暂时无法连接统一账号服务，请稍后再试。"
        case "OIDC_STATE":
            return "统一登录状态已失效，请再试一次。"
        case "OIDC_SUBJECT":
            return "统一账号没有返回用户标识。请联系管理员检查 scope。"
        case "OIDC_AUDIENCE":
            return "统一账号令牌不能用于本系统。请联系管理员检查受众。"
        case "OIDC_CANCELLED":
            return "已取消统一登录。"
        default:
            return "统一账号登录没有完成。"
        }
    }
}

public enum OidcBrowserError: Error, Equatable, Sendable {
    case cancelled
    case failed(String)
}

public protocol OidcBrowserLaunching: Sendable {
    func start(url: URL) async throws -> URL
}

/// Test and isolated-runtime default. It never opens a window.
public struct RejectingOidcBrowser: OidcBrowserLaunching {
    public init() {}

    public func start(url: URL) async throws -> URL {
        throw OidcBrowserError.failed("oidc browser is not configured")
    }
}

public enum OidcSecretText {
    public static func redact(_ text: String) -> String {
        var result = text
        for key in ["code", "token", "access_token", "id_token"] {
            result = result.replacingOccurrences(
                of: "(?i)\(key)=[^&\\s]+",
                with: "\(key)=redacted",
                options: .regularExpression
            )
        }
        return result
    }
}

/// Remembers a one-time code for this process. The code is not written to disk or argv.
public final class OidcCodeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var used: Set<String> = []

    public init() {}

    public func consume(_ code: String) throws {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw OidcBrowserError.failed(OidcLoginMessage.text(for: "OIDC_STATE"))
        }
        lock.lock()
        let inserted = used.insert(trimmed).inserted
        lock.unlock()
        if !inserted { throw OidcBrowserError.failed(OidcLoginMessage.text(for: "OIDC_STATE")) }
    }
}

public enum OidcFlowResult: Sendable {
    case disabled
    case unavailable
    case cancelled
    case failed(AuthenticationFailure)
    case completed
}

/// Status, platform callback, deadline, and a single exchange. Opening a URL is not completion.
@MainActor
public final class OidcLoginFlow {
    public let browser: any OidcBrowserLaunching
    public let baseURL: URL
    public var now: @Sendable () -> Date
    public var deadline: Date
    private let codes = OidcCodeGate()

    public init(
        browser: any OidcBrowserLaunching,
        baseURL: URL,
        now: @escaping @Sendable () -> Date = { Date() },
        deadline: Date
    ) {
        self.browser = browser
        self.baseURL = baseURL
        self.now = now
        self.deadline = deadline
    }

    public func start(
        api: any AuthenticationAPI,
        complete: (String) async -> OidcFlowResult
    ) async -> OidcFlowResult {
        do {
            let status = try await api.oidcStatus()
            guard status.enabled else { return .disabled }
        } catch {
            if Self.isMissingRoute(error) { return .unavailable }
            return .failed(AuthenticationFailureMapper.transport(error))
        }
        if now() >= deadline {
            return .failed(AuthenticationFailure(code: "OIDC_STATE", message: OidcLoginMessage.text(for: "OIDC_STATE"), status: nil))
        }
        guard let startURL = OidcStart.url(base: baseURL) else {
            return .failed(AuthenticationFailure(code: "INVALID_REQUEST", message: "统一登录地址无效。", status: nil))
        }
        let callback: URL
        do {
            callback = try await browser.start(url: startURL)
        } catch OidcBrowserError.cancelled {
            return .cancelled
        } catch let OidcBrowserError.failed(message) {
            return .failed(AuthenticationFailure(code: "OIDC_UNAVAILABLE", message: OidcSecretText.redact(message), status: nil))
        } catch {
            return .failed(AuthenticationFailure(code: "OIDC_UNAVAILABLE", message: OidcSecretText.redact(error.localizedDescription), status: nil))
        }
        if now() >= deadline {
            return .failed(AuthenticationFailure(code: "OIDC_STATE", message: OidcLoginMessage.text(for: "OIDC_STATE"), status: nil))
        }
        switch OidcCallback.parse(callback) {
        case let .failure(code):
            return .failed(AuthenticationFailure(code: code, message: OidcLoginMessage.text(for: code), status: nil))
        case .invalid:
            return .failed(AuthenticationFailure(code: "INVALID_REQUEST", message: "统一登录没有返回授权码。", status: nil))
        case let .code(code):
            do {
                try codes.consume(code)
            } catch {
                return .failed(AuthenticationFailure(code: "OIDC_STATE", message: OidcLoginMessage.text(for: "OIDC_STATE"), status: nil))
            }
            return await complete(code)
        }
    }

    private static func isMissingRoute(_ error: Error) -> Bool {
        if case let HubClientError.http(server) = error, server.status == 404 { return true }
        if case let HubClientError.malformedHTTP(status) = error, status == 404 { return true }
        return false
    }
}
