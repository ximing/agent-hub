public import AgentHubContract
import Foundation

public struct OidcStatus: Codable, Sendable, Equatable {
    public var enabled: Bool

    public init(enabled: Bool) {
        self.enabled = enabled
    }
}

public struct OidcExchangeRequest: Encodable, Sendable, Equatable {
    public var code: String

    public init(code: String) {
        self.code = code
    }
}

public struct HubAPIClient: Sendable {
    public enum Path {
        public static let login = "/api/v1/auth/login"
        public static let register = "/api/v1/auth/register"
        public static let oidcStatus = "/api/v1/auth/oidc/status"
        public static let oidcExchange = "/api/v1/auth/oidc/exchange"
        public static let accessTokens = "/api/v1/auth/access-tokens"

        public static func accessToken(_ id: String) -> String {
            "/api/v1/auth/access-tokens/\(id)"
        }
        public static let me = "/api/v1/me"
        public static let assets = "/api/v1/assets"
        public static let devices = "/api/v1/devices"
        public static let uploads = "/api/v1/uploads"

        public static func deviceCredential(_ deviceId: String) -> String {
            "/api/v1/devices/\(deviceId)/credential"
        }

        public static func uploadFinalize(_ uploadId: String) -> String {
            "/api/v1/uploads/\(uploadId)/finalize"
        }
        public static let projects = "/api/v1/projects"
        public static let bindings = "/api/v1/bindings"
        public static let installationReadiness = "/api/v1/installation-readiness"
        public static let deploymentPlans = "/api/v1/deployment-plans"
        public static let sync = "/api/v1/sync"

        public static func asset(_ assetId: String) -> String {
            "/api/v1/assets/\(assetId)"
        }

        public static func binding(_ bindingId: String) -> String {
            "/api/v1/bindings/\(bindingId)"
        }

        public static func deviceProject(_ id: String) -> String {
            "/api/v1/device-projects/\(id)"
        }

        public static func agentProfile(deviceId: String, profileId: String) -> String {
            "/api/v1/devices/\(deviceId)/agent-profiles/\(profileId)"
        }

        public static func assetRevisions(_ assetId: String) -> String {
            "/api/v1/assets/\(assetId)/revisions"
        }

        public static func assetRevision(_ assetId: String, _ revisionId: String) -> String {
            "/api/v1/assets/\(assetId)/revisions/\(revisionId)"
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

        public static func compileAsset(_ assetId: String) -> String {
            "/api/v1/assets/\(assetId)/compile"
        }

        public static func compileRevision(_ assetId: String, _ revisionId: String) -> String {
            "/api/v1/assets/\(assetId)/revisions/\(revisionId)/compile"
        }

        public static func artifactDownload(_ artifactId: String) -> String {
            "/api/v1/artifacts/\(artifactId)/download"
        }

        public static func artifact(_ revisionId: String) -> String {
            "/api/v1/revisions/\(revisionId)/artifact"
        }

        public static func job(_ jobId: String) -> String {
            "/api/v1/jobs/\(jobId)"
        }

        public static func subscription(deviceId: String, bindingId: String) -> String {
            "/api/v1/devices/\(deviceId)/subscriptions/\(bindingId)"
        }
    }

    public let baseURL: URL
    /// Device PAT, or the short-lived session token returned by `login` when issuing a PAT.
    /// This client does not write Keychain.
    public let bearerToken: String?
    public let transport: any HTTPTransport
    /// Presigned object PUT. This transport must not send the Hub bearer token.
    public let uploadTransport: any HTTPTransport

    public init(baseURL: URL, bearerToken: String?, transport: any HTTPTransport, uploadTransport: (any HTTPTransport)? = nil) {
        self.baseURL = baseURL
        self.bearerToken = bearerToken
        self.transport = transport
        self.uploadTransport = uploadTransport ?? URLSessionHTTPTransport(
            session: HubAPIClient.ephemeralSession(),
            policy: NetworkSessionPolicy(
                purpose: .artifact,
                allowsInsecureHTTPForTesting: baseURL.scheme?.lowercased() != "https"
            )
        )
    }

    public init(baseURL: URL, bearerToken: String?, session: URLSession) {
        self.init(baseURL: baseURL, bearerToken: bearerToken, transport: URLSessionHTTPTransport(session: session))
    }

    /// Ephemeral session with no disk URL cache. Pass `protocolClasses` to inject `URLProtocol` without listening.
    public static func ephemeralSession(protocolClasses: [AnyClass]? = nil) -> URLSession {
        URLSession(configuration: NetworkSessionFactory.configuration(protocolClasses: protocolClasses))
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

    public func register(_ request: LoginRequest) async throws -> LoginResponse {
        let response = try await perform(
            method: "POST",
            path: Path.register,
            body: try encodeBody(request),
            authorize: false,
            as: LoginResponse.self
        )
        guard !response.token.isEmpty else {
            throw HubClientError.decoding("register token is empty")
        }
        return response
    }

    public func oidcStatus() async throws -> OidcStatus {
        try await perform(method: "GET", path: Path.oidcStatus, authorize: false, as: OidcStatus.self)
    }

    public func exchangeOidc(_ request: OidcExchangeRequest) async throws -> LoginResponse {
        let response = try await perform(
            method: "POST",
            path: Path.oidcExchange,
            body: try encodeBody(request),
            authorize: false,
            as: LoginResponse.self
        )
        guard !response.token.isEmpty else {
            throw HubClientError.decoding("oidc token is empty")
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

    /// Deletes one access token by the id returned when it was issued. This does not read the device's current credential.
    public func revokeAccessToken(id: String) async throws -> RevokeAccessTokenResponse {
        try await perform(
            method: "DELETE",
            path: Path.accessToken(try validateSegment(id)),
            authorize: true,
            as: RevokeAccessTokenResponse.self
        )
    }

    public func revokeDeviceCredential(deviceId: String) async throws -> RevokeAccessTokenResponse {
        try await perform(
            method: "DELETE",
            path: Path.deviceCredential(try validateSegment(deviceId)),
            authorize: true,
            as: RevokeAccessTokenResponse.self
        )
    }

    public func createUpload(
        _ request: CreateUploadRequest,
        idempotencyKey: String? = nil
    ) async throws -> CreateUploadResponse {
        _ = try validateSegment(request.assetId)
        if let base = request.baseRevisionId {
            _ = try validateSegment(base)
        }
        guard Sha256Hex.isValid(request.contentDigest) else {
            throw HubClientError.invalidRequest("contentDigest must be a sha256 hex string")
        }
        guard request.byteLength > 0, (1...200).contains(request.fileCount) else {
            throw HubClientError.invalidRequest("upload size is outside the allowed range")
        }
        return try await perform(
            method: "POST",
            path: Path.uploads,
            body: try encodeBody(request),
            authorize: true,
            idempotencyKey: idempotencyKey,
            as: CreateUploadResponse.self
        )
    }

    public func uploadSession(id: String) async throws -> UploadSession {
        let upload = try await perform(method: "GET", path: Path.uploads + "/" + validateSegment(id), authorize: true, as: UploadSession.self)
        guard upload.id.raw.lowercased() == id.lowercased() else { throw HubClientError.decoding("upload identity does not match request") }
        return upload
    }

    public func finalizeUpload(id: String, idempotencyKey: String? = nil) async throws -> Job {
        try await perform(
            method: "POST",
            path: Path.uploadFinalize(try validateSegment(id)),
            authorize: true,
            idempotencyKey: idempotencyKey,
            as: Job.self
        )
    }

    /// PUT bytes to a presigned URL. The Hub Authorization header is stripped by the artifact network policy.
    public func putUploadBytes(_ body: Data, to urlString: String) async throws {
        guard let url = URL(string: urlString), url.scheme != nil else {
            throw HubClientError.invalidRequest("upload URL is invalid")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.httpBody = body
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer hub-token-must-not-leave", forHTTPHeaderField: "Authorization")
        let policy = NetworkSessionPolicy(
            purpose: .artifact,
            allowsInsecureHTTPForTesting: baseURL.scheme?.lowercased() != "https"
        )
        request = try policy.prepare(request)
        let (_, response) = try await uploadTransport.send(request)
        guard (200..<300).contains(response.statusCode) else {
            throw HubClientError.transport("upload PUT failed with status \(response.statusCode)")
        }
    }

    public func createDevice(
        _ request: CreateDeviceRequest,
        idempotencyKey: String? = nil
    ) async throws -> Device {
        try await perform(
            method: "POST",
            path: Path.devices,
            body: try encodeBody(request),
            authorize: true,
            idempotencyKey: idempotencyKey,
            as: Device.self
        )
    }

    public func listProjects(cursor: String? = nil) async throws -> ProjectPage {
        var items: [URLQueryItem] = []
        if let cursor {
            guard DecimalString.isValid(cursor) else {
                throw HubClientError.invalidRequest("project cursor must be a decimal string")
            }
            items.append(URLQueryItem(name: "cursor", value: cursor))
        }
        return try await perform(
            method: "GET",
            path: Path.projects,
            query: items,
            authorize: true,
            as: ProjectPage.self
        )
    }

    public func createProject(
        _ request: CreateProjectRequest,
        idempotencyKey: String? = nil
    ) async throws -> Project {
        try await perform(
            method: "POST",
            path: Path.projects,
            body: try encodeBody(request),
            authorize: true,
            idempotencyKey: idempotencyKey,
            as: Project.self
        )
    }

    public func putDeviceProject(
        id: String,
        request: PutDeviceProjectRequest,
        idempotencyKey: String? = nil
    ) async throws -> DeviceProject {
        try validateDecimal(request.baseGeneration, name: "baseGeneration")
        return try await perform(
            method: "PUT",
            path: Path.deviceProject(try validateSegment(id)),
            body: try encodeBody(request),
            authorize: true,
            idempotencyKey: idempotencyKey,
            as: DeviceProject.self
        )
    }

    public func listAssets(_ query: AssetListQuery = AssetListQuery()) async throws -> AssetPage {
        var items: [URLQueryItem] = []
        if let mode = query.storageMode {
            items.append(URLQueryItem(name: "storageMode", value: mode.rawValue))
        }
        if let kind = query.kind {
            items.append(URLQueryItem(name: "kind", value: kind))
        }
        if let q = query.q {
            items.append(URLQueryItem(name: "q", value: q))
        }
        if let tag = query.tag {
            items.append(URLQueryItem(name: "tag", value: tag))
        }
        if let favorite = query.favorite {
            items.append(URLQueryItem(name: "favorite", value: favorite ? "true" : "false"))
        }
        if let cursor = query.cursor {
            guard DecimalString.isValid(cursor) else {
                throw HubClientError.invalidRequest("asset cursor must be a decimal string")
            }
            items.append(URLQueryItem(name: "cursor", value: cursor))
        }
        if let limit = query.limit {
            try validateLimit(limit)
            items.append(URLQueryItem(name: "limit", value: String(limit)))
        }
        return try await perform(
            method: "GET",
            path: Path.assets,
            query: items,
            authorize: true,
            as: AssetPage.self
        )
    }

    public func asset(id: String) async throws -> Asset {
        try await perform(
            method: "GET",
            path: Path.asset(try validateSegment(id)),
            authorize: true,
            as: Asset.self
        )
    }

    public func updateAsset(
        id: String,
        request: UpdateAssetRequest,
        idempotencyKey: String? = nil
    ) async throws -> Asset {
        try await perform(
            method: "PATCH",
            path: Path.asset(try validateSegment(id)),
            body: try encodeBody(request),
            authorize: true,
            idempotencyKey: idempotencyKey,
            as: Asset.self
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

    public func listRevisions(
        assetId: String,
        query: PageQuery = PageQuery()
    ) async throws -> RevisionPage {
        var items: [URLQueryItem] = []
        if let cursor = query.cursor {
            guard DecimalString.isValid(cursor) else {
                throw HubClientError.invalidRequest("revision cursor must be a decimal string")
            }
            items.append(URLQueryItem(name: "cursor", value: cursor))
        }
        if let limit = query.limit {
            try validateLimit(limit)
            items.append(URLQueryItem(name: "limit", value: String(limit)))
        }
        return try await perform(
            method: "GET",
            path: Path.assetRevisions(try validateSegment(assetId)),
            query: items,
            authorize: true,
            as: RevisionPage.self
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

    public func listBindings(_ query: BindingListQuery = BindingListQuery()) async throws -> BindingManagementPage {
        if let cursor = query.cursor { try validateDecimal(cursor, name: "cursor") }
        if let snapshotCursor = query.snapshotCursor { try validateDecimal(snapshotCursor, name: "snapshotCursor") }
        return try await perform(method: "GET", path: Path.bindings, query: query.queryItems,
                                 authorize: true, as: BindingManagementPage.self)
    }

    public func binding(id: String) async throws -> Binding {
        try await perform(
            method: "GET",
            path: Path.binding(try validateSegment(id)),
            authorize: true,
            as: Binding.self
        )
    }

    public func patchBinding(
        id: String,
        request: PatchBindingRequest,
        idempotencyKey: String? = nil
    ) async throws -> Binding {
        try validateDecimal(request.baseGeneration, name: "baseGeneration")
        return try await perform(
            method: "PATCH",
            path: Path.binding(try validateSegment(id)),
            body: try encodeBody(request),
            authorize: true,
            idempotencyKey: idempotencyKey,
            as: Binding.self
        )
    }

    /// The server tombstones the binding and returns its updated representation, not HTTP 204.
    public func deleteBinding(id: String, baseGeneration: String? = nil, idempotencyKey: String? = nil) async throws -> Binding {
        if let baseGeneration { try validateDecimal(baseGeneration, name: "baseGeneration") }
        return try await perform(
            method: "DELETE",
            path: Path.binding(try validateSegment(id)),
            authorize: true,
            ifMatch: baseGeneration.map { "\"\($0)\"" },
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
    /// The optional key type preserves source compatibility; a nil key is rejected before any request is sent.
    public func beginDeployment(
        planId: String,
        request: BeginDeploymentBody,
        idempotencyKey: String? = nil
    ) async throws -> BeginDeploymentResponse {
        try validateDecimal(request.localMappingGeneration, name: "localMappingGeneration")
        for generation in request.generations.allGenerations where !DecimalString.isValid(generation) {
            throw HubClientError.invalidRequest("begin generation must be a decimal string")
        }
        let idempotencyKey = try requiredIdempotencyKey(idempotencyKey)
        return try await perform(
            method: "POST",
            path: Path.deploymentPlanBegin(try validateSegment(planId)),
            body: try encodeBody(request),
            authorize: true,
            idempotencyKey: idempotencyKey,
            as: BeginDeploymentResponse.self
        )
    }

    /// `POST /api/v1/deployments/{planId}/receipts`. A retry sends this body only; it does not rewrite files.
    /// Reuse the identical body, including its stable receipt `id`, with the same idempotency key to avoid `IDEMPOTENCY_REPLAY`.
    /// Despite the historical route name, the current server compares the path id with `request.planId`.
    /// The optional key type preserves source compatibility; a nil key is rejected before any request is sent.
    public func submitDeploymentReceipt(
        planId: String,
        request: SubmitDeploymentReceiptBody,
        idempotencyKey: String? = nil
    ) async throws -> DeploymentReceipt {
        if !request.localMappingGeneration.isEmpty {
            try validateDecimal(request.localMappingGeneration, name: "localMappingGeneration")
        }
        let idempotencyKey = try requiredIdempotencyKey(idempotencyKey)
        return try await perform(
            method: "POST",
            path: Path.deploymentReceipts(try validateSegment(planId)),
            body: try encodeBody(request),
            authorize: true,
            idempotencyKey: idempotencyKey,
            as: DeploymentReceipt.self
        )
    }

    /// Compatibility spelling for existing callers. `deploymentId` must contain the plan id expected by the current server.
    public func submitDeploymentReceipt(
        deploymentId: String,
        request: SubmitDeploymentReceiptBody,
        idempotencyKey: String? = nil
    ) async throws -> DeploymentReceipt {
        try await submitDeploymentReceipt(planId: deploymentId, request: request, idempotencyKey: idempotencyKey)
    }

    public func revision(assetId: String, revisionId: String) async throws -> Revision {
        try await perform(
            method: "GET",
            path: Path.assetRevision(try validateSegment(assetId), try validateSegment(revisionId)),
            authorize: true,
            as: Revision.self
        )
    }

    /// Exact identity ticket; never falls back to the revision-latest endpoint.
    public func artifactDownloadTicket(artifactId: String) async throws -> ArtifactDownloadTicket {
        try await perform(method: "GET", path: Path.artifactDownload(try validateSegment(artifactId)),
                          authorize: true, as: ArtifactDownloadTicket.self)
    }

    public func artifactDownload(revisionId: String) async throws -> ArtifactDownload {
        try await perform(
            method: "POST",
            path: Path.artifact(try validateSegment(revisionId)),
            authorize: true,
            as: ArtifactDownload.self
        )
    }

    public func compileAsset(assetId: String, idempotencyKey: String? = nil) async throws -> Job {
        try await perform(
            method: "POST",
            path: Path.compileAsset(try validateSegment(assetId)),
            authorize: true,
            idempotencyKey: idempotencyKey,
            as: Job.self
        )
    }

    public func installationReadiness() async throws -> InstallationReadiness {
        try await perform(method: "GET", path: Path.installationReadiness, authorize: true, as: InstallationReadiness.self)
    }

    public func compileRevision(assetId: String, revisionId: String, idempotencyKey: String? = nil) async throws -> Job {
        try await perform(method: "POST", path: Path.compileRevision(try validateSegment(assetId), try validateSegment(revisionId)),
            authorize: true, idempotencyKey: idempotencyKey, as: Job.self)
    }

    public func job(id: String) async throws -> Job {
        try await perform(
            method: "GET",
            path: Path.job(try validateSegment(id)),
            authorize: true,
            as: Job.self
        )
    }

    public func putSubscription(
        deviceId: String,
        bindingId: String,
        request: SubscriptionBody,
        idempotencyKey: String? = nil
    ) async throws -> DeviceSubscription {
        guard DecimalString.isValid(request.baseGeneration) else {
            throw HubClientError.invalidRequest("subscription generation must be a decimal string")
        }
        return try await perform(
            method: "PUT",
            path: Path.subscription(
                deviceId: try validateSegment(deviceId),
                bindingId: try validateSegment(bindingId)
            ),
            body: try encodeBody(request),
            authorize: true,
            idempotencyKey: idempotencyKey,
            as: DeviceSubscription.self
        )
    }

    public func putAgentProfile(
        deviceId: String,
        profileId: String,
        request: PutAgentProfileRequest,
        idempotencyKey: String? = nil
    ) async throws -> AgentProfile {
        try validateDecimal(request.baseGeneration, name: "baseGeneration")
        return try await perform(
            method: "PUT",
            path: Path.agentProfile(
                deviceId: try validateSegment(deviceId),
                profileId: try validateSegment(profileId)
            ),
            body: try encodeBody(request),
            authorize: true,
            idempotencyKey: idempotencyKey,
            as: AgentProfile.self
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

    /// `GET /api/v1/sync?since=`. `since` is required and stays a decimal cursor string, not an integer.
    /// The optional type preserves source compatibility; nil is rejected before any request is sent.
    public func sync(since cursor: String?) async throws -> SyncPage {
        guard let cursor else {
            throw HubClientError.invalidRequest("sync since cursor is required")
        }
        guard DecimalString.isValid(cursor) else {
            throw HubClientError.invalidRequest("sync cursor must be a decimal string")
        }
        let items = [URLQueryItem(name: "since", value: cursor)]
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

    private func validateLimit(_ value: Int) throws {
        guard (1...100).contains(value) else {
            throw HubClientError.invalidRequest("limit must be from 1 to 100")
        }
    }

    private func requiredIdempotencyKey(_ value: String?) throws -> String {
        guard let value, !value.isEmpty else {
            throw HubClientError.invalidRequest("Idempotency-Key is required")
        }
        try validateHeader(value, name: "idempotency key")
        return value
    }

    private func perform<T: Decodable>(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        body: Data? = nil,
        authorize: Bool,
        ifMatch: String? = nil,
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
        if let ifMatch { urlRequest.setValue(ifMatch, forHTTPHeaderField: "If-Match") }
        if let idempotencyKey {
            try validateHeader(idempotencyKey, name: "idempotency key")
            urlRequest.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key")
        }

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(urlRequest)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw error
        } catch let error as HTTPTransportError {
            throw error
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
