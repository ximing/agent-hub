import AgentHubContract
import AgentHubCore
import Foundation

/// Project and device state returned by real API calls. There is no project-list or local-path discovery route.
@MainActor
@Observable
public final class ProjectModel {
    public private(set) var projects: [Project] = []
    public private(set) var createdDevices: [Device] = []
    public private(set) var deviceProjects: [DeviceProject] = []
    public private(set) var profiles: [AgentProfile] = []
    public private(set) var failure: PresentedFailure?
    public private(set) var pendingMutations = 0

    private let session: SessionModel
    private let activity: ActivityModel?
    private var mutationID = 0

    public init(session: SessionModel, activity: ActivityModel? = nil) {
        self.session = session
        self.activity = activity
    }

    public var isMutating: Bool { pendingMutations > 0 }

    /// `/me` devices plus devices created during this session. No device is inferred from this Mac.
    public var devices: [Device] {
        var result = session.devices
        for device in createdDevices where !result.contains(where: { $0.id == device.id }) {
            result.append(device)
        }
        return result
    }

    @discardableResult
    public func createDevice(name: String) async -> Device? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return reject("设备名称不能为空。", action: "device.create") }
        guard let api = session.api else { return missingCredential(action: "device.create") }
        return await mutate(action: "device.create") {
            try await api.createDevice(
                CreateDeviceRequest(name: name),
                idempotencyKey: SessionModel.idempotencyKey()
            )
        } apply: { device in
            self.createdDevices.removeAll { $0.id == device.id }
            self.createdDevices.append(device)
            self.session.registerCreatedDevice(device)
        }
    }

    @discardableResult
    public func createProject(name: String, repositoryHint: String? = nil) async -> Project? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return reject("项目名称不能为空。", action: "project.create") }
        guard let api = session.api else { return missingCredential(action: "project.create") }
        let hint = repositoryHint?.trimmingCharacters(in: .whitespacesAndNewlines)
        return await mutate(action: "project.create") {
            try await api.createProject(
                CreateProjectRequest(name: name, repositoryHint: hint?.isEmpty == true ? nil : hint),
                idempotencyKey: SessionModel.idempotencyKey()
            )
        } apply: { project in
            self.projects.removeAll { $0.id == project.id }
            self.projects.append(project)
        }
    }

    /// The first mapping uses base generation 0. Later writes use only the last generation returned by the server.
    @discardableResult
    public func putDeviceProject(
        id: String,
        deviceID: String,
        projectID: String,
        localInstanceID: String
    ) async -> DeviceProject? {
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let deviceID = deviceID.trimmingCharacters(in: .whitespacesAndNewlines)
        let projectID = projectID.trimmingCharacters(in: .whitespacesAndNewlines)
        let localInstanceID = localInstanceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !deviceID.isEmpty, !projectID.isEmpty, !localInstanceID.isEmpty else {
            return reject("DeviceProject 需要显式 id、deviceId、projectId 和 localInstanceId。", action: "deviceProject.put")
        }
        guard let api = session.api else { return missingCredential(action: "deviceProject.put", resourceID: id) }
        let baseGeneration = deviceProjects.first(where: { $0.id.raw == id })?.generation.raw ?? "0"
        return await mutate(action: "deviceProject.put", resourceID: id) {
            try await api.putDeviceProject(
                id: id,
                request: PutDeviceProjectRequest(
                    deviceId: deviceID,
                    projectId: projectID,
                    localInstanceId: localInstanceID,
                    baseGeneration: baseGeneration
                ),
                idempotencyKey: SessionModel.idempotencyKey()
            )
        } apply: { mapping in
            self.deviceProjects.removeAll { $0.id == mapping.id }
            self.deviceProjects.append(mapping)
        }
    }

    /// The first profile uses base generation 0. Evidence and runtime verification are sent exactly as supplied.
    @discardableResult
    public func putAgentProfile(
        deviceID: String,
        profileID: String,
        product: String,
        surface: String,
        version: String,
        adapterVersion: String,
        support: String,
        evidence: [ProfileEvidenceBody] = [],
        runtimeVerified: Bool = false,
        capabilitiesDigest: String? = nil
    ) async -> AgentProfile? {
        let deviceID = deviceID.trimmingCharacters(in: .whitespacesAndNewlines)
        let profileID = profileID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !deviceID.isEmpty, !profileID.isEmpty, !product.isEmpty, !surface.isEmpty,
              !version.isEmpty, !adapterVersion.isEmpty, !support.isEmpty
        else {
            return reject("AgentProfile 的标识、产品、版本与支持状态不能为空。", action: "agentProfile.put")
        }
        guard let api = session.api else {
            return missingCredential(action: "agentProfile.put", resourceID: profileID)
        }
        let baseGeneration = profiles.first(where: {
            $0.deviceId.raw == deviceID && $0.id.raw == profileID
        })?.generation.raw ?? "0"
        return await mutate(action: "agentProfile.put", resourceID: profileID) {
            try await api.putAgentProfile(
                deviceId: deviceID,
                profileId: profileID,
                request: PutAgentProfileRequest(
                    baseGeneration: baseGeneration,
                    product: product,
                    surface: surface,
                    version: version,
                    adapterVersion: adapterVersion,
                    support: support,
                    evidence: evidence,
                    runtimeVerified: runtimeVerified,
                    capabilitiesDigest: capabilitiesDigest
                ),
                idempotencyKey: SessionModel.idempotencyKey()
            )
        } apply: { profile in
            self.profiles.removeAll { $0.deviceId == profile.deviceId && $0.id == profile.id }
            self.profiles.append(profile)
        }
    }

    private func mutate<T>(
        action: String,
        resourceID: String? = nil,
        operation: () async throws -> T,
        apply: (T) -> Void
    ) async -> T? {
        mutationID += 1
        let request = mutationID
        pendingMutations += 1
        failure = nil
        defer { pendingMutations -= 1 }
        do {
            let value = try await operation()
            guard mutationID == request else { return nil }
            apply(value)
            activity?.record(action: action, summary: "服务端已确认。", resourceID: resourceID, outcome: .succeeded)
            return value
        } catch {
            guard mutationID == request else { return nil }
            let presented = HubFailureMap.present(error)
            failure = presented
            activity?.record(
                action: action,
                summary: "服务端未确认。",
                resourceID: resourceID,
                outcome: .failed,
                failure: presented
            )
            return nil
        }
    }

    private func reject<T>(_ message: String, action: String) -> T? {
        let presented = PresentedFailure(code: "INVALID_REQUEST", message: message, status: nil)
        failure = presented
        activity?.record(action: action, summary: message, outcome: .failed, failure: presented)
        return nil
    }

    private func missingCredential<T>(action: String, resourceID: String? = nil) -> T? {
        let presented = PresentedFailure(code: "MISSING_CREDENTIAL", message: "未登录。", status: nil)
        failure = presented
        activity?.record(
            action: action,
            summary: "尚未登录。",
            resourceID: resourceID,
            outcome: .failed,
            failure: presented
        )
        return nil
    }
}
