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
