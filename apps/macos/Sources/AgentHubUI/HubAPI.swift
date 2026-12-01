import AgentHubCore
import AgentHubContract
import Foundation

/// Methods that already exist on `HubAPIClient`. Missing routes are not reimplemented here.
@MainActor
public protocol HubAPI: AnyObject {
    func login(_ request: LoginRequest) async throws -> LoginResponse
    func register(_ request: LoginRequest) async throws -> LoginResponse
    func oidcStatus() async throws -> OidcStatus
    func exchangeOidc(code: String) async throws -> LoginResponse
    func issueAccessToken(
        _ request: IssueAccessTokenBody,
        idempotencyKey: String?
    ) async throws -> IssueAccessTokenResponse
    func me() async throws -> Me
    func createDevice(_ request: CreateDeviceRequest, idempotencyKey: String?) async throws -> Device
    func createProject(_ request: CreateProjectRequest, idempotencyKey: String?) async throws -> Project
    func listProjects(cursor: String?) async throws -> ProjectPage
    func putDeviceProject(
        id: String,
        request: PutDeviceProjectRequest,
        idempotencyKey: String?
    ) async throws -> DeviceProject
    func putAgentProfile(
        deviceId: String,
        profileId: String,
        request: PutAgentProfileRequest,
        idempotencyKey: String?
    ) async throws -> AgentProfile
    func listAssets(_ query: AssetListQuery) async throws -> AssetPage
    func asset(id: String) async throws -> Asset
    func updateAsset(id: String, request: UpdateAssetRequest, idempotencyKey: String?) async throws -> Asset
    func listRevisions(assetId: String, query: PageQuery) async throws -> RevisionPage
    func revision(assetId: String, revisionId: String) async throws -> Revision
    func createAsset(
        _ request: CreateAssetRequest,
        idempotencyKey: String?
    ) async throws -> Asset
    func createRevision(
        assetId: String,
        request: CreateRevisionRequest,
        idempotencyKey: String?
    ) async throws -> Revision
    func createBinding(
        _ request: BindingCreateRequest,
        idempotencyKey: String?
    ) async throws -> Binding
    func listBindings(_ query: BindingListQuery) async throws -> BindingManagementPage
    func deleteBinding(id: String, baseGeneration: String) async throws -> Binding
    func binding(id: String) async throws -> Binding
    func patchBinding(id: String, request: PatchBindingRequest, idempotencyKey: String?) async throws -> Binding
    func deleteBinding(id: String, idempotencyKey: String?) async throws -> Binding
    func job(id: String) async throws -> Job
    func installationReadiness() async throws -> InstallationReadiness
    func artifactDownloadTicket(artifactId: String) async throws -> ArtifactDownloadTicket
    func compileRevision(assetId: String, revisionId: String, idempotencyKey: String?) async throws -> Job
    func compileAsset(assetId: String, idempotencyKey: String?) async throws -> Job
    func submitDeploymentReceipt(planId: String, request: SubmitDeploymentReceiptBody, idempotencyKey: String?) async throws -> DeploymentReceipt
    func createDeploymentPlan(
        _ request: CreateDeploymentPlanBody,
        idempotencyKey: String?
    ) async throws -> DeploymentPlan
    func beginDeployment(
        planId: String,
        request: BeginDeploymentBody,
        idempotencyKey: String?
    ) async throws -> BeginDeploymentResponse
    func revokeAccessToken(id: String) async throws -> RevokeAccessTokenResponse
    func revokeDeviceCredential(deviceId: String) async throws -> RevokeAccessTokenResponse
    func sync(since cursor: String) async throws -> SyncPage
    func desiredState(deviceId: String) async throws -> DesiredState
    func createUpload(_ request: CreateUploadRequest, idempotencyKey: String?) async throws -> CreateUploadResponse
    func uploadSession(id: String) async throws -> UploadSession
    func finalizeUpload(id: String, idempotencyKey: String?) async throws -> Job
    func putUploadBytes(_ body: Data, to urlString: String) async throws
    func putSubscription(
        deviceId: String,
        bindingId: String,
        request: SubscriptionBody,
        idempotencyKey: String?
    ) async throws -> DeviceSubscription
}

extension HubAPI {
    public func uploadSession(id: String) async throws -> UploadSession { throw HubClientError.invalidRequest("upload state is unavailable") }
    public func installationReadiness() async throws -> InstallationReadiness {
        throw HubClientError.invalidRequest("服务器尚未支持完整安装，请升级服务端后重试。")
    }

    public func artifactDownloadTicket(artifactId: String) async throws -> ArtifactDownloadTicket {
        throw HubClientError.invalidRequest("服务端需要升级后才能下载已验证的安装包。")
    }
    public func compileRevision(assetId: String, revisionId: String, idempotencyKey: String?) async throws -> Job {
        throw HubClientError.invalidRequest("服务端需要升级后才能准备指定版本的安装包。")
    }
    public func compileAsset(assetId: String, idempotencyKey: String?) async throws -> Job {
        throw HubClientError.invalidRequest("服务端需要升级后才能编译安装包。")
    }
    public func submitDeploymentReceipt(planId: String, request: SubmitDeploymentReceiptBody, idempotencyKey: String?) async throws -> DeploymentReceipt {
        throw HubClientError.invalidRequest("服务端需要升级后才能确认安装结果。")
    }

    public func listBindings(_ query: BindingListQuery) async throws -> BindingManagementPage {
        throw HubClientError.invalidRequest("binding list is not available")
    }
    public func deleteBinding(id: String, baseGeneration: String) async throws -> Binding {
        throw HubClientError.invalidRequest("conditional binding delete is not available")
    }

    public func register(_ request: LoginRequest) async throws -> LoginResponse {
        throw HubClientError.invalidRequest("registration is not available")
    }

    public func oidcStatus() async throws -> OidcStatus {
        throw HubClientError.invalidRequest("unified login is not available")
    }

    public func exchangeOidc(code: String) async throws -> LoginResponse {
        throw HubClientError.invalidRequest("unified login is not available")
    }

    public func revokeAccessToken(id: String) async throws -> RevokeAccessTokenResponse {
        throw HubClientError.invalidRequest("access token revoke is not available")
    }

    public func revokeDeviceCredential(deviceId: String) async throws -> RevokeAccessTokenResponse {
        throw HubClientError.invalidRequest("device credential revoke is not available")
    }

    public func sync(since cursor: String) async throws -> SyncPage {
        throw HubClientError.invalidRequest("sync is not available")
    }

    public func desiredState(deviceId: String) async throws -> DesiredState {
        throw HubClientError.invalidRequest("desired state is not available")
    }

    public func createUpload(_ request: CreateUploadRequest, idempotencyKey: String?) async throws -> CreateUploadResponse {
        throw HubClientError.invalidRequest("upload is not available")
    }

    public func finalizeUpload(id: String, idempotencyKey: String?) async throws -> Job {
        throw HubClientError.invalidRequest("upload finalize is not available")
    }

    public func putUploadBytes(_ body: Data, to urlString: String) async throws {
        throw HubClientError.invalidRequest("upload PUT is not available")
    }

    public func putSubscription(
        deviceId: String,
        bindingId: String,
        request: SubscriptionBody,
        idempotencyKey: String?
    ) async throws -> DeviceSubscription {
        throw HubClientError.invalidRequest("subscription is not available")
    }

    public func listProjects(cursor: String?) async throws -> ProjectPage {
        throw HubClientError.invalidRequest("project list is not available")
    }
}

@MainActor
public final class LiveHubAPI: HubAPI {
    private let client: HubAPIClient

    public init(baseURL: URL, bearerToken: String?) {
        client = HubAPIClient(
            baseURL: baseURL,
            bearerToken: bearerToken,
            transport: NetworkSessionFactory.makeHTTPTransport()
        )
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

    public func issueAccessToken(
        _ request: IssueAccessTokenBody,
        idempotencyKey: String?
    ) async throws -> IssueAccessTokenResponse {
        try await client.issueAccessToken(request, idempotencyKey: idempotencyKey)
    }

    public func me() async throws -> Me {
        try await client.me()
    }

    public func createDevice(_ request: CreateDeviceRequest, idempotencyKey: String? = nil) async throws -> Device {
        try await client.createDevice(request, idempotencyKey: idempotencyKey)
    }

    public func createProject(_ request: CreateProjectRequest, idempotencyKey: String? = nil) async throws -> Project {
        try await client.createProject(request, idempotencyKey: idempotencyKey)
    }

    public func listProjects(cursor: String? = nil) async throws -> ProjectPage {
        try await client.listProjects(cursor: cursor)
    }

    public func putDeviceProject(
        id: String,
        request: PutDeviceProjectRequest,
        idempotencyKey: String? = nil
    ) async throws -> DeviceProject {
        try await client.putDeviceProject(id: id, request: request, idempotencyKey: idempotencyKey)
    }

    public func putAgentProfile(
        deviceId: String,
        profileId: String,
        request: PutAgentProfileRequest,
        idempotencyKey: String? = nil
    ) async throws -> AgentProfile {
        try await client.putAgentProfile(
            deviceId: deviceId,
            profileId: profileId,
            request: request,
            idempotencyKey: idempotencyKey
        )
    }

    public func listAssets(_ query: AssetListQuery) async throws -> AssetPage {
        try await client.listAssets(query)
    }

    public func asset(id: String) async throws -> Asset {
        try await client.asset(id: id)
    }

    public func updateAsset(
        id: String,
        request: UpdateAssetRequest,
        idempotencyKey: String? = nil
    ) async throws -> Asset {
        try await client.updateAsset(id: id, request: request, idempotencyKey: idempotencyKey)
    }

    public func listRevisions(assetId: String, query: PageQuery = PageQuery()) async throws -> RevisionPage {
        try await client.listRevisions(assetId: assetId, query: query)
    }

    public func revision(assetId: String, revisionId: String) async throws -> Revision {
        try await client.revision(assetId: assetId, revisionId: revisionId)
    }

    public func createAsset(
        _ request: CreateAssetRequest,
        idempotencyKey: String?
    ) async throws -> Asset {
        try await client.createAsset(request, idempotencyKey: idempotencyKey)
    }

    public func createRevision(
        assetId: String,
        request: CreateRevisionRequest,
        idempotencyKey: String?
    ) async throws -> Revision {
        try await client.createRevision(assetId: assetId, request: request, idempotencyKey: idempotencyKey)
    }

    public func createBinding(
        _ request: BindingCreateRequest,
        idempotencyKey: String?
    ) async throws -> Binding {
        try await client.createBinding(request, idempotencyKey: idempotencyKey)
    }

    public func listBindings(_ query: BindingListQuery) async throws -> BindingManagementPage {
        try await client.listBindings(query)
    }
    public func deleteBinding(id: String, baseGeneration: String) async throws -> Binding {
        try await client.deleteBinding(id: id, baseGeneration: baseGeneration)
    }
    public func binding(id: String) async throws -> Binding {
        try await client.binding(id: id)
    }

    public func patchBinding(
        id: String,
        request: PatchBindingRequest,
        idempotencyKey: String? = nil
    ) async throws -> Binding {
        try await client.patchBinding(id: id, request: request, idempotencyKey: idempotencyKey)
    }

    public func deleteBinding(id: String, idempotencyKey: String? = nil) async throws -> Binding {
        try await client.deleteBinding(id: id, idempotencyKey: idempotencyKey)
    }

    public func createDeploymentPlan(
        _ request: CreateDeploymentPlanBody,
        idempotencyKey: String?
    ) async throws -> DeploymentPlan {
        try await client.createDeploymentPlan(request, idempotencyKey: idempotencyKey)
    }

    public func submitDeploymentReceipt(planId: String, request: SubmitDeploymentReceiptBody, idempotencyKey: String?) async throws -> DeploymentReceipt {
        try await client.submitDeploymentReceipt(planId: planId, request: request, idempotencyKey: idempotencyKey)
    }

    public func installationReadiness() async throws -> InstallationReadiness {
        try await client.installationReadiness()
    }

    public func artifactDownloadTicket(artifactId: String) async throws -> ArtifactDownloadTicket {
        try await client.artifactDownloadTicket(artifactId: artifactId)
    }

    public func artifactURL(revisionId: String) async throws -> URL {
        let body = try await client.artifactDownload(revisionId: revisionId)
        guard let url = URL(string: body.url) else {
            throw HubClientError.transport("artifact URL is invalid")
        }
        return url
    }

    public func compileRevision(assetId: String, revisionId: String, idempotencyKey: String?) async throws -> Job {
        try await client.compileRevision(assetId: assetId, revisionId: revisionId, idempotencyKey: idempotencyKey)
    }
    public func compileAsset(assetId: String, idempotencyKey: String? = nil) async throws -> Job {
        try await client.compileAsset(assetId: assetId, idempotencyKey: idempotencyKey)
    }

    public func job(id: String) async throws -> Job {
        try await client.job(id: id)
    }

    public func createUpload(
        _ request: CreateUploadRequest,
        idempotencyKey: String? = nil
    ) async throws -> CreateUploadResponse {
        try await client.createUpload(request, idempotencyKey: idempotencyKey)
    }

    public func uploadSession(id: String) async throws -> UploadSession { try await client.uploadSession(id: id) }

    public func finalizeUpload(id: String, idempotencyKey: String? = nil) async throws -> Job {
        try await client.finalizeUpload(id: id, idempotencyKey: idempotencyKey)
    }

    public func putUploadBytes(_ body: Data, to urlString: String) async throws {
        try await client.putUploadBytes(body, to: urlString)
    }

    public func putSubscription(
        deviceId: String,
        bindingId: String,
        request: SubscriptionBody,
        idempotencyKey: String? = nil
    ) async throws -> DeviceSubscription {
        try await client.putSubscription(
            deviceId: deviceId,
            bindingId: bindingId,
            request: request,
            idempotencyKey: idempotencyKey
        )
    }

    public func beginDeployment(
        planId: String,
        request: BeginDeploymentBody,
        idempotencyKey: String?
    ) async throws -> BeginDeploymentResponse {
        try await client.beginDeployment(planId: planId, request: request, idempotencyKey: idempotencyKey)
    }

    public func revokeAccessToken(id: String) async throws -> RevokeAccessTokenResponse {
        try await client.revokeAccessToken(id: id)
    }

    public func revokeDeviceCredential(deviceId: String) async throws -> RevokeAccessTokenResponse {
        try await client.revokeDeviceCredential(deviceId: deviceId)
    }

    public func sync(since cursor: String) async throws -> SyncPage {
        try await client.sync(since: cursor)
    }

    public func desiredState(deviceId: String) async throws -> DesiredState {
        try await client.desiredState(deviceId: deviceId)
    }
}

public enum HubClientGap {
    public static let revisionCreateBody =
        "createRevision 只发送 baseRevisionId 和 content。"
    public static let deploymentPlanBody =
        "createDeploymentPlan 发送 logicalPath、expectedExistingState 和 discoveredReaders。"
    public static let projectsAndDevices =
        "项目、设备、DeviceProject 与 AgentProfile 只来自真实创建或更新响应；没有项目列表与本机路径发现 API。"
}
