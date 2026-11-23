public import AgentHubContract
import Foundation

public struct HubAPIClient: Sendable {
    public enum Path {
        public static let login = "/api/v1/auth/login"
        public static let accessTokens = "/api/v1/auth/access-tokens"
        public static let me = "/api/v1/me"
        public static let assets = "/api/v1/assets"
        public static let bindings = "/api/v1/bindings"
        public static let deploymentPlans = "/api/v1/deployment-plans"
        public static let sync = "/api/v1/sync"

        public static func assetRevisions(_ assetId: String) -> String {
            "/api/v1/assets/\(assetId)/revisions"
        }

        public static func deploymentPlanBegin(_ planId: String) -> String {
            "/api/v1/deployment-plans/\(planId)/begin"
        }

        public static func deploymentReceipts(_ deploymentId: String) -> String {
            "/api/v1/deployments/\(deploymentId)/receipts"
        }

        public static func desiredState(_ deviceId: String) -> String {
            "/api/v1/devices/\(deviceId)/desired-state"
        }
    }

    public let baseURL: URL
    /// Device PAT, or the short-lived session token returned by `login` when issuing a PAT.
    /// This client does not write Keychain.
    public let bearerToken: String?
    public let transport: any HTTPTransport

    public init(baseURL: URL, bearerToken: String?, transport: any HTTPTransport) {
        self.baseURL = baseURL
        self.bearerToken = bearerToken
        self.transport = transport
    }

    public init(baseURL: URL, bearerToken: String?, session: URLSession) {
        self.init(baseURL: baseURL, bearerToken: bearerToken, transport: URLSessionHTTPTransport(session: session))
    }

    /// Ephemeral session with no disk URL cache. Pass `protocolClasses` to inject `URLProtocol` without listening.
    public static func ephemeralSession(protocolClasses: [AnyClass]? = nil) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 30
        if let protocolClasses {
            configuration.protocolClasses = protocolClasses
        }
        return URLSession(configuration: configuration)
    }

    public func login(_ request: LoginRequest) async throws -> LoginResponse {
        let response = try await perform(
            method: "POST",
            path: Path.login,
            body: try encodeBody(request),
            authorize: false,
            as: LoginResponse.self
        )
        guard !response.token.isEmpty else {
            throw HubClientError.decoding("login token is empty")
        }
        return response
    }

    public func issueAccessToken(
        _ request: IssueAccessTokenBody,
        idempotencyKey: String? = nil
    ) async throws -> IssueAccessTokenResponse {
        try await perform(
            method: "POST",
            path: Path.accessTokens,
            body: try encodeBody(request),
            authorize: true,
            idempotencyKey: idempotencyKey,
            as: IssueAccessTokenResponse.self
        )
    }

    public func me() async throws -> Me {
        try await perform(method: "GET", path: Path.me, authorize: true, as: Me.self)
    }

    public func listAssets(_ query: AssetListQuery = AssetListQuery()) async throws -> AssetPage {
        var items: [URLQueryItem] = []
        if let kind = query.kind {
            items.append(URLQueryItem(name: "kind", value: kind))
        }
        if let q = query.q {
            items.append(URLQueryItem(name: "q", value: q))
        }
        if let cursor = query.cursor {
            guard DecimalString.isValid(cursor) else {
                throw HubClientError.invalidRequest("asset cursor must be a decimal string")
            }
            items.append(URLQueryItem(name: "cursor", value: cursor))
        }
        return try await perform(
            method: "GET",
            path: Path.assets,
            query: items,
            authorize: true,
            as: AssetPage.self
        )
    }

    public func createAsset(
        _ request: CreateAssetRequest,
        idempotencyKey: String? = nil
    ) async throws -> Asset {
        try await perform(
            method: "POST",
            path: Path.assets,
            body: try encodeBody(request),
            authorize: true,
            idempotencyKey: idempotencyKey,
            as: Asset.self
        )
    }

    public func createRevision(
        assetId: String,
        request: CreateRevisionRequest,
        idempotencyKey: String? = nil
    ) async throws -> Revision {
        if let base = request.baseRevisionId {
            _ = try validateSegment(base)
        }
        return try await perform(
            method: "POST",
            path: Path.assetRevisions(try validateSegment(assetId)),
            body: try encodeBody(request),
            authorize: true,
            idempotencyKey: idempotencyKey,
            as: Revision.self
        )
    }

    public func createBinding(
        _ request: BindingCreateRequest,
        idempotencyKey: String? = nil
    ) async throws -> Binding {
        guard DecimalString.isValid(request.generation) else {
            throw HubClientError.invalidRequest("binding generation must be a decimal string")
        }
        return try await perform(
            method: "POST",
            path: Path.bindings,
            body: try encodeBody(request),
            authorize: true,
            idempotencyKey: idempotencyKey,
            as: Binding.self
        )
    }

    /// `POST /api/v1/deployment-plans`. The body has no absolute path.
    public func createDeploymentPlan(
        _ request: CreateDeploymentPlanBody,
        idempotencyKey: String? = nil
    ) async throws -> DeploymentPlan {
        try validateDecimal(request.localMappingGeneration, name: "localMappingGeneration")
        return try await perform(
            method: "POST",
            path: Path.deploymentPlans,
            body: try encodeBody(request),
            authorize: true,
            idempotencyKey: idempotencyKey,
            as: DeploymentPlan.self
        )
    }

    /// `POST /api/v1/deployment-plans/{id}/begin`. Generations stay decimal strings.
    public func beginDeployment(
        planId: String,
        request: BeginDeploymentBody,
        idempotencyKey: String? = nil
    ) async throws -> BeginDeploymentResponse {
        try validateDecimal(request.localMappingGeneration, name: "localMappingGeneration")
        for generation in request.generations.allGenerations where !DecimalString.isValid(generation) {
            throw HubClientError.invalidRequest("begin generation must be a decimal string")
        }
        return try await perform(
            method: "POST",
            path: Path.deploymentPlanBegin(try validateSegment(planId)),
            body: try encodeBody(request),
            authorize: true,
            idempotencyKey: idempotencyKey,
            as: BeginDeploymentResponse.self
        )
    }

    /// `POST /api/v1/deployments/{id}/receipts`. A retry sends this body only; it does not rewrite files.
    public func submitDeploymentReceipt(
        deploymentId: String,
        request: SubmitDeploymentReceiptBody,
        idempotencyKey: String? = nil
    ) async throws -> DeploymentReceipt {
        try validateDecimal(request.localMappingGeneration, name: "localMappingGeneration")
        return try await perform(
            method: "POST",
            path: Path.deploymentReceipts(try validateSegment(deploymentId)),
            body: try encodeBody(request),
            authorize: true,
            idempotencyKey: idempotencyKey,
            as: DeploymentReceipt.self
        )
    }

    public func desiredState(deviceId: String) async throws -> DesiredState {
        try await perform(
            method: "GET",
            path: Path.desiredState(try validateSegment(deviceId)),
            authorize: true,
            as: DesiredState.self
        )
    }

    /// `GET /api/v1/sync?since=`. `since` is the cursor string, not an integer.
    public func sync(since cursor: String?) async throws -> SyncPage {
        var items: [URLQueryItem] = []
        if let cursor {
            guard DecimalString.isValid(cursor) else {
                throw HubClientError.invalidRequest("sync cursor must be a decimal string")
            }
            items.append(URLQueryItem(name: "since", value: cursor))
        }
        return try await perform(
            method: "GET",
            path: Path.sync,
            query: items,
            authorize: true,
            as: SyncPage.self
        )
    }

    private func validateDecimal(_ value: String, name: String) throws {
        guard DecimalString.isValid(value) else {
            throw HubClientError.invalidRequest("\(name) must be a decimal string")
        }
    }

    private func perform<T: Decodable>(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        body: Data? = nil,
        authorize: Bool,
        idempotencyKey: String? = nil,
        as type: T.Type
    ) async throws -> T {
        var urlRequest = URLRequest(url: try makeURL(path: path, query: query))
        urlRequest.httpMethod = method
        urlRequest.cachePolicy = .reloadIgnoringLocalCacheData
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            urlRequest.httpBody = body
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if authorize {
            urlRequest.setValue(try authorizationValue(), forHTTPHeaderField: "Authorization")
        }
        if let idempotencyKey {
            try validateHeader(idempotencyKey, name: "idempotency key")
            urlRequest.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key")
        }

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(urlRequest)
        } catch let error as HubClientError {
            throw error
        } catch {
            throw HubClientError.transport(error.localizedDescription)
        }

        let status = response.statusCode
        if !(200..<300).contains(status) {
            if let server = decodeServerError(status: status, data: data) {
                if status == 409 {
                    throw HubClientError.conflict(server)
                }
                throw HubClientError.http(server)
            }
            throw HubClientError.malformedHTTP(status: status)
        }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw HubClientError.decoding(String(describing: error))
        }
    }

    private func makeURL(path: String, query: [URLQueryItem]) throws -> URL {
        guard path.hasPrefix("/") else {
            throw HubClientError.invalidRequest("path must start with /")
        }
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw HubClientError.invalidRequest("invalid base URL")
        }
        let prefix = components.path
        let trimmed = prefix.hasSuffix("/") ? String(prefix.dropLast()) : prefix
        components.path = trimmed + path
        components.query = nil
        components.queryItems = query.isEmpty ? nil : query
        guard let url = components.url else {
            throw HubClientError.invalidRequest("cannot build URL for \(path)")
        }
        return url
    }

    private func authorizationValue() throws -> String {
        guard let bearerToken, !bearerToken.isEmpty else {
            throw HubClientError.missingCredential
        }
        try validateHeader(bearerToken, name: "bearer token")
        return "Bearer \(bearerToken)"
    }

    private func validateHeader(_ value: String, name: String) throws {
        if value.isEmpty || value.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\0" }) {
            throw HubClientError.invalidRequest("\(name) contains a forbidden character")
        }
    }

    private func validateSegment(_ value: String) throws -> String {
        let forbidden = CharacterSet(charactersIn: "/\\?#%\n\r\0")
        if value.isEmpty || value == "." || value == ".." || value.unicodeScalars.contains(where: { forbidden.contains($0) }) {
            throw HubClientError.invalidRequest("invalid resource id")
        }
        return value
    }

    private func encodeBody<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do {
            return try encoder.encode(value)
        } catch {
            throw HubClientError.invalidRequest("could not encode request body")
        }
    }

    private func decodeServerError(status: Int, data: Data) -> HubServerError? {
        guard let envelope = try? JSONDecoder().decode(ServerErrorEnvelope.self, from: data) else {
            return nil
        }
        return HubServerError(
            status: status,
            code: envelope.error.code,
            message: envelope.error.message,
            details: envelope.error.details
        )
    }
}

private struct ServerErrorEnvelope: Decodable {
    struct Object: Decodable {
        var code: String
        var message: String
        var details: JSONValue?

        enum CodingKeys: String, CodingKey { case code, message, details }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            code = try container.decode(String.self, forKey: .code)
            message = try container.decode(String.self, forKey: .message)
            if !container.contains(.details) {
                details = nil
            } else if try container.decodeNil(forKey: .details) {
                details = .null
            } else {
                details = try container.decode(JSONValue.self, forKey: .details)
            }
            if code.isEmpty || message.isEmpty {
                throw DecodingError.dataCorrupted(
                    .init(codingPath: decoder.codingPath, debugDescription: "error code or message is empty")
                )
            }
        }
    }

    var error: Object
}
