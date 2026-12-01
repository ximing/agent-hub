import AgentHubContract
import Foundation

/// Narrow hub surface for the shared hosted install workflow. Calls stay on the main actor
/// so the App's session client and the CLI's `HubAPIClient` follow the same order.
@MainActor
public protocol HostedInstallationClient: Sendable {
    func asset(id: String) async throws -> Asset
    func revision(assetId: String, revisionId: String) async throws -> Revision
    func job(id: String) async throws -> Job
    func listProjects(cursor: String?) async throws -> ProjectPage
    func createProject(_ request: CreateProjectRequest, idempotencyKey: String?) async throws -> Project
    func putDeviceProject(id: String, request: PutDeviceProjectRequest, idempotencyKey: String?) async throws -> DeviceProject
    func putAgentProfile(deviceId: String, profileId: String, request: PutAgentProfileRequest, idempotencyKey: String?) async throws -> AgentProfile
    func createBinding(_ request: BindingCreateRequest, idempotencyKey: String?) async throws -> Binding
    func binding(id: String) async throws -> Binding
    func patchBinding(id: String, request: PatchBindingRequest, idempotencyKey: String?) async throws -> Binding
    func putSubscription(deviceId: String, bindingId: String, request: SubscriptionBody, idempotencyKey: String?) async throws -> DeviceSubscription
    func listRevisions(assetId: String, query: PageQuery) async throws -> RevisionPage
    func createUpload(_ request: CreateUploadRequest, idempotencyKey: String?) async throws -> CreateUploadResponse
    func uploadSession(id: String) async throws -> UploadSession
    func finalizeUpload(id: String, idempotencyKey: String?) async throws -> Job
    func putUploadBytes(_ body: Data, to urlString: String) async throws
    func compileRevision(assetId: String, revisionId: String, idempotencyKey: String?) async throws -> Job
    func createDeploymentPlan(_ request: CreateDeploymentPlanBody, idempotencyKey: String?) async throws -> DeploymentPlan
    func beginDeployment(planId: String, request: BeginDeploymentBody, idempotencyKey: String?) async throws -> BeginDeploymentResponse
    func artifactDownloadTicket(artifactId: String) async throws -> ArtifactDownloadTicket
    func installationReadiness() async throws -> InstallationReadiness
    func submitDeploymentReceipt(planId: String, request: SubmitDeploymentReceiptBody, idempotencyKey: String?) async throws -> DeploymentReceipt
    func desiredState(deviceId: String) async throws -> DesiredState
}

/// Adapts the CLI's already-constructed client. It does not read Keychain or create a device.
@MainActor
public final class HubClientInstallationAPI: HostedInstallationClient {
    private let client: HubAPIClient

    public init(_ client: HubAPIClient) { self.client = client }

    public func asset(id: String) async throws -> Asset { try await client.asset(id: id) }
    public func revision(assetId: String, revisionId: String) async throws -> Revision { try await client.revision(assetId: assetId, revisionId: revisionId) }
    public func job(id: String) async throws -> Job { try await client.job(id: id) }
    public func listProjects(cursor: String?) async throws -> ProjectPage { try await client.listProjects(cursor: cursor) }
    public func createProject(_ request: CreateProjectRequest, idempotencyKey: String?) async throws -> Project {
        try await client.createProject(request, idempotencyKey: idempotencyKey)
    }
    public func putDeviceProject(id: String, request: PutDeviceProjectRequest, idempotencyKey: String?) async throws -> DeviceProject {
        try await client.putDeviceProject(id: id, request: request, idempotencyKey: idempotencyKey)
    }
    public func putAgentProfile(deviceId: String, profileId: String, request: PutAgentProfileRequest, idempotencyKey: String?) async throws -> AgentProfile {
        try await client.putAgentProfile(deviceId: deviceId, profileId: profileId, request: request, idempotencyKey: idempotencyKey)
    }
    public func createBinding(_ request: BindingCreateRequest, idempotencyKey: String?) async throws -> Binding {
        try await client.createBinding(request, idempotencyKey: idempotencyKey)
    }
    public func binding(id: String) async throws -> Binding { try await client.binding(id: id) }
    public func patchBinding(id: String, request: PatchBindingRequest, idempotencyKey: String?) async throws -> Binding {
        try await client.patchBinding(id: id, request: request, idempotencyKey: idempotencyKey)
    }
    public func putSubscription(deviceId: String, bindingId: String, request: SubscriptionBody, idempotencyKey: String?) async throws -> DeviceSubscription {
        try await client.putSubscription(deviceId: deviceId, bindingId: bindingId, request: request, idempotencyKey: idempotencyKey)
    }
    public func listRevisions(assetId: String, query: PageQuery) async throws -> RevisionPage {
        try await client.listRevisions(assetId: assetId, query: query)
    }
    public func createUpload(_ request: CreateUploadRequest, idempotencyKey: String?) async throws -> CreateUploadResponse {
        try await client.createUpload(request, idempotencyKey: idempotencyKey)
    }
    public func uploadSession(id: String) async throws -> UploadSession { try await client.uploadSession(id: id) }
    public func finalizeUpload(id: String, idempotencyKey: String?) async throws -> Job {
        try await client.finalizeUpload(id: id, idempotencyKey: idempotencyKey)
    }
    public func putUploadBytes(_ body: Data, to urlString: String) async throws { try await client.putUploadBytes(body, to: urlString) }
    public func compileRevision(assetId: String, revisionId: String, idempotencyKey: String?) async throws -> Job {
        try await client.compileRevision(assetId: assetId, revisionId: revisionId, idempotencyKey: idempotencyKey)
    }
    public func createDeploymentPlan(_ request: CreateDeploymentPlanBody, idempotencyKey: String?) async throws -> DeploymentPlan {
        try await client.createDeploymentPlan(request, idempotencyKey: idempotencyKey)
    }
    public func beginDeployment(planId: String, request: BeginDeploymentBody, idempotencyKey: String?) async throws -> BeginDeploymentResponse {
        try await client.beginDeployment(planId: planId, request: request, idempotencyKey: idempotencyKey)
    }
    public func artifactDownloadTicket(artifactId: String) async throws -> ArtifactDownloadTicket {
        try await client.artifactDownloadTicket(artifactId: artifactId)
    }
    public func installationReadiness() async throws -> InstallationReadiness { try await client.installationReadiness() }
    public func submitDeploymentReceipt(planId: String, request: SubmitDeploymentReceiptBody, idempotencyKey: String?) async throws -> DeploymentReceipt {
        try await client.submitDeploymentReceipt(planId: planId, request: request, idempotencyKey: idempotencyKey)
    }
    public func desiredState(deviceId: String) async throws -> DesiredState { try await client.desiredState(deviceId: deviceId) }
}
