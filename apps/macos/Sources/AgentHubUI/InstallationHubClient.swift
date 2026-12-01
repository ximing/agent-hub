import AgentHubContract
import AgentHubCore
import Foundation

/// Forwards the App session client into the shared hosted workflow. Fake counters stay on this instance.
@MainActor
final class InstallationHubClient: HostedInstallationClient {
    let api: any HubAPI
    init(_ api: any HubAPI) { self.api = api }

    func asset(id: String) async throws -> Asset { try await api.asset(id: id) }
    func revision(assetId: String, revisionId: String) async throws -> Revision { try await api.revision(assetId: assetId, revisionId: revisionId) }
    func job(id: String) async throws -> Job { try await api.job(id: id) }
    func listProjects(cursor: String?) async throws -> ProjectPage { try await api.listProjects(cursor: cursor) }
    func createProject(_ request: CreateProjectRequest, idempotencyKey: String?) async throws -> Project {
        try await api.createProject(request, idempotencyKey: idempotencyKey)
    }
    func putDeviceProject(id: String, request: PutDeviceProjectRequest, idempotencyKey: String?) async throws -> DeviceProject {
        try await api.putDeviceProject(id: id, request: request, idempotencyKey: idempotencyKey)
    }
    func putAgentProfile(deviceId: String, profileId: String, request: PutAgentProfileRequest, idempotencyKey: String?) async throws -> AgentProfile {
        try await api.putAgentProfile(deviceId: deviceId, profileId: profileId, request: request, idempotencyKey: idempotencyKey)
    }
    func createBinding(_ request: BindingCreateRequest, idempotencyKey: String?) async throws -> Binding {
        try await api.createBinding(request, idempotencyKey: idempotencyKey)
    }
    func binding(id: String) async throws -> Binding { try await api.binding(id: id) }
    func patchBinding(id: String, request: PatchBindingRequest, idempotencyKey: String?) async throws -> Binding {
        try await api.patchBinding(id: id, request: request, idempotencyKey: idempotencyKey)
    }
    func putSubscription(deviceId: String, bindingId: String, request: SubscriptionBody, idempotencyKey: String?) async throws -> DeviceSubscription {
        try await api.putSubscription(deviceId: deviceId, bindingId: bindingId, request: request, idempotencyKey: idempotencyKey)
    }
    func listRevisions(assetId: String, query: PageQuery) async throws -> RevisionPage { try await api.listRevisions(assetId: assetId, query: query) }
    func createUpload(_ request: CreateUploadRequest, idempotencyKey: String?) async throws -> CreateUploadResponse {
        try await api.createUpload(request, idempotencyKey: idempotencyKey)
    }
    func uploadSession(id: String) async throws -> UploadSession { try await api.uploadSession(id: id) }
    func finalizeUpload(id: String, idempotencyKey: String?) async throws -> Job {
        try await api.finalizeUpload(id: id, idempotencyKey: idempotencyKey)
    }
    func putUploadBytes(_ body: Data, to urlString: String) async throws { try await api.putUploadBytes(body, to: urlString) }
    func compileRevision(assetId: String, revisionId: String, idempotencyKey: String?) async throws -> Job {
        try await api.compileRevision(assetId: assetId, revisionId: revisionId, idempotencyKey: idempotencyKey)
    }
    func createDeploymentPlan(_ request: CreateDeploymentPlanBody, idempotencyKey: String?) async throws -> DeploymentPlan {
        try await api.createDeploymentPlan(request, idempotencyKey: idempotencyKey)
    }
    func beginDeployment(planId: String, request: BeginDeploymentBody, idempotencyKey: String?) async throws -> BeginDeploymentResponse {
        try await api.beginDeployment(planId: planId, request: request, idempotencyKey: idempotencyKey)
    }
    func artifactDownloadTicket(artifactId: String) async throws -> ArtifactDownloadTicket {
        try await api.artifactDownloadTicket(artifactId: artifactId)
    }
    func installationReadiness() async throws -> InstallationReadiness { try await api.installationReadiness() }
    func submitDeploymentReceipt(planId: String, request: SubmitDeploymentReceiptBody, idempotencyKey: String?) async throws -> DeploymentReceipt {
        try await api.submitDeploymentReceipt(planId: planId, request: request, idempotencyKey: idempotencyKey)
    }
    func desiredState(deviceId: String) async throws -> DesiredState { try await api.desiredState(deviceId: deviceId) }
}
