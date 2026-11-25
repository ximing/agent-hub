import Foundation

public enum NetworkPurpose: Sendable {
    case hubAPI, gitHubAPI, gitHubAuthenticatedAPI, gitHubRaw, artifact
}

/// Scheme, host and effective port form an origin; paths never grant redirect permission.
public struct HTTPOrigin: Hashable, Sendable {
    public let scheme: String
    public let host: String
    public let port: Int

    public init?(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        self.scheme = scheme
        self.host = host
        self.port = url.port ?? (scheme == "https" ? 443 : 80)
    }
}

public struct NetworkSessionPolicy: Sendable {
    public let purpose: NetworkPurpose
    public let allowedRedirectOrigins: Set<HTTPOrigin>
    public let allowsInsecureHTTPForTesting: Bool

    public init(
        purpose: NetworkPurpose,
        allowedRedirectOrigins: Set<HTTPOrigin> = [],
        allowsInsecureHTTPForTesting: Bool = false
    ) {
        self.purpose = purpose
        self.allowedRedirectOrigins = allowedRedirectOrigins
        self.allowsInsecureHTTPForTesting = allowsInsecureHTTPForTesting
    }

    func prepare(_ request: URLRequest) throws -> URLRequest {
        guard let url = request.url, let origin = HTTPOrigin(url),
              url.user == nil, url.password == nil,
              origin.scheme == "https" || purpose == .hubAPI || allowsInsecureHTTPForTesting
        else { throw HTTPTransportError.disallowedURL }
        // GitHub API and raw have distinct sessions and fixed initial destinations.
        switch purpose {
        case .gitHubAPI where origin.host != "api.github.com" || origin.port != 443:
            throw HTTPTransportError.disallowedURL
        case .gitHubAuthenticatedAPI where origin.scheme != "https" || origin.host != "api.github.com" || origin.port != 443:
            throw HTTPTransportError.disallowedURL
        case .gitHubRaw where origin.host != "raw.githubusercontent.com" || origin.port != 443:
            throw HTTPTransportError.disallowedURL
        default: break
        }
        return sanitized(
            request,
            stripsAuthorization: purpose != .hubAPI && purpose != .gitHubAuthenticatedAPI,
            stripsIdempotencyKey: purpose != .hubAPI
        )
    }

    func redirect(_ request: URLRequest, from: URL, count: Int) throws -> URLRequest {
        guard count <= 3 else { throw HTTPTransportError.tooManyRedirects }
        guard let url = request.url, let source = HTTPOrigin(from), let target = HTTPOrigin(url),
              url.user == nil, url.password == nil,
              !(source.scheme == "https" && target.scheme != "https"),
              target.scheme == "https" || purpose == .hubAPI || allowsInsecureHTTPForTesting,
              source == target || allowedRedirectOrigins.contains(target)
        else { throw HTTPTransportError.redirectRejected }
        let allowsAuth = (purpose == .hubAPI || purpose == .gitHubAuthenticatedAPI) && source == target
        return sanitized(
            request,
            stripsAuthorization: !allowsAuth,
            stripsIdempotencyKey: purpose != .hubAPI || source != target
        )
    }

    private func sanitized(
        _ request: URLRequest,
        stripsAuthorization: Bool,
        stripsIdempotencyKey: Bool
    ) -> URLRequest {
        var result = request
        // These sessions never use cookies or ambient credentials, including caller-supplied cookies.
        for header in ["Cookie", "Cookie2", "Proxy-Authorization"] {
            result.setValue(nil, forHTTPHeaderField: header)
        }
        if stripsAuthorization {
            result.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        if stripsIdempotencyKey {
            result.setValue(nil, forHTTPHeaderField: "Idempotency-Key")
        }
        return result
    }
}

/// URLSession may omit Authorization from its proposed redirect request, even on the same origin.
/// Restore only the explicitly supplied header while the chain stays on its initial origin.
struct HTTPRedirectChain: Sendable {
    private let policy: NetworkSessionPolicy
    private let initialOrigin: HTTPOrigin?
    private var hubAuthorization: String?
    private var count = 0

    init(policy: NetworkSessionPolicy, request: URLRequest) {
        self.policy = policy
        self.initialOrigin = request.url.flatMap(HTTPOrigin.init)
        let retainsAuth = policy.purpose == .hubAPI || policy.purpose == .gitHubAuthenticatedAPI
        self.hubAuthorization = retainsAuth ? request.value(forHTTPHeaderField: "Authorization") : nil
    }

    mutating func follow(_ request: URLRequest, from sourceURL: URL) throws -> URLRequest {
        count += 1
        var result = try policy.redirect(request, from: sourceURL, count: count)
        let source = HTTPOrigin(sourceURL)
        let target = request.url.flatMap(HTTPOrigin.init)
        if source == initialOrigin, target == initialOrigin {
            if let hubAuthorization { result.setValue(hubAuthorization, forHTTPHeaderField: "Authorization") }
        } else {
            hubAuthorization = nil
            result.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        return result
    }
}

public enum NetworkSessionFactory {
    /// Every call creates a separate ephemeral configuration/session. No global shared session.
    public static func configuration(bounded: Bool = false, protocolClasses: [AnyClass]? = nil) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        configuration.httpAdditionalHeaders = nil
        configuration.timeoutIntervalForRequest = 30
        if bounded { configuration.timeoutIntervalForResource = 120 }
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        return configuration
    }

    public static func makeHTTPTransport(
        policy: NetworkSessionPolicy = .init(purpose: .hubAPI),
        protocolClasses: [AnyClass]? = nil
    ) -> URLSessionHTTPTransport {
        URLSessionHTTPTransport(
            session: URLSession(configuration: configuration(protocolClasses: protocolClasses)),
            policy: policy
        )
    }

    public static func makeBoundedTransport(
        purpose: NetworkPurpose,
        allowedRedirectOrigins: Set<HTTPOrigin> = [],
        allowsInsecureHTTPForTesting: Bool = false,
        protocolClasses: [AnyClass]? = nil
    ) -> URLSessionBoundedHTTPTransport {
        URLSessionBoundedHTTPTransport(
            policy: .init(
                purpose: purpose,
                allowedRedirectOrigins: allowedRedirectOrigins,
                allowsInsecureHTTPForTesting: allowsInsecureHTTPForTesting
            ),
            protocolClasses: protocolClasses
        )
    }
}

/// Per-request delegate also protects callers using the legacy, unbounded Data interface.
final class HTTPRequestDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var redirects: HTTPRedirectChain
    private var rejection: HTTPTransportError?

    init(policy: NetworkSessionPolicy, request: URLRequest) {
        self.redirects = HTTPRedirectChain(policy: policy, request: request)
    }

    var redirectError: HTTPTransportError? { lock.withLock { rejection } }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        let result: URLRequest? = lock.withLock {
            do {
                guard let source = response.url else { throw HTTPTransportError.redirectRejected }
                return try redirects.follow(request, from: source)
            } catch {
                rejection = (error as? HTTPTransportError) ?? .redirectRejected
                return nil
            }
        }
        if result == nil { task.cancel() }
        completionHandler(result)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
            ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}
