import AgentHubCore
import AgentHubContract
import Foundation

/// Methods that already exist on `HubAPIClient`. Missing routes are not reimplemented here.
@MainActor
public protocol HubAPI: AnyObject {
    func login(_ request: LoginRequest) async throws -> LoginResponse
    func issueAccessToken(
        _ request: IssueAccessTokenBody,
        idempotencyKey: String?
    ) async throws -> IssueAccessTokenResponse
    func me() async throws -> Me
    func listAssets(_ query: AssetListQuery) async throws -> AssetPage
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
    func createDeploymentPlan(
        _ request: CreateDeploymentPlanBody,
        idempotencyKey: String?
    ) async throws -> DeploymentPlan
    func beginDeployment(
        planId: String,
        request: BeginDeploymentBody,
        idempotencyKey: String?
    ) async throws -> BeginDeploymentResponse
}

@MainActor
public final class LiveHubAPI: HubAPI {
    private let client: HubAPIClient

    public init(baseURL: URL, bearerToken: String?) {
        client = HubAPIClient(
            baseURL: baseURL,
            bearerToken: bearerToken,
            session: HubAPIClient.ephemeralSession()
        )
    }

    public func login(_ request: LoginRequest) async throws -> LoginResponse {
        try await client.login(request)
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

    public func listAssets(_ query: AssetListQuery) async throws -> AssetPage {
        try await client.listAssets(query)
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

    public func createDeploymentPlan(
        _ request: CreateDeploymentPlanBody,
        idempotencyKey: String?
    ) async throws -> DeploymentPlan {
        try await client.createDeploymentPlan(request, idempotencyKey: idempotencyKey)
    }

    public func beginDeployment(
        planId: String,
        request: BeginDeploymentBody,
        idempotencyKey: String?
    ) async throws -> BeginDeploymentResponse {
        try await client.beginDeployment(planId: planId, request: request, idempotencyKey: idempotencyKey)
    }
}

public enum HubClientGap {
    /// `GET /api/v1/assets/{id}/revisions` and `GET .../revisions/{revisionId}` are not on `HubAPIClient`.
    public static let revisionList =
        "HubAPIClient 没有列出或读取 revision 的方法。打开的列表只含本次会话里 createRevision 成功返回的版本，不是服务端历史列表。"
    public static let revisionCreateBody =
        "createRevision 只发送 baseRevisionId 和 content。"
    public static let deploymentPlanBody =
        "createDeploymentPlan 发送 logicalPath、expectedExistingState 和 discoveredReaders。"
    public static let deploymentExecution =
        "DeploymentCore.apply、applyFixture 和 deployment receipt 都没有接到界面。编译门关闭，不会写本机 Agent 配置。"
    public static let projectsAndDevices =
        "HubAPIClient 没有创建项目、设备或订阅的方法。"
}
