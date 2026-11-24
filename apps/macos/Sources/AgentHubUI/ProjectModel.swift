import AgentHubContract
import AgentHubCore
import Foundation

/// Project list comes from GET /api/v1/projects. Checkout folders stay on this Mac.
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
    private let checkouts: LocalCheckoutStore

    public init(session: SessionModel, activity: ActivityModel? = nil, checkouts: LocalCheckoutStore? = nil) {
        self.session = session
        self.activity = activity
        self.checkouts = checkouts ?? .applicationSupport()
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
                idempotencyKey: session.runtime.idempotencyKey()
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
                idempotencyKey: session.runtime.idempotencyKey()
            )
        } apply: { project in
            self.projects.removeAll { $0.id == project.id }
            self.projects.append(project)
        }
    }

    /// Replaces the session project list with pages from GET /api/v1/projects. Signed-out calls do nothing.
    public func refreshProjects() async {
        guard session.authenticated, let api = session.api else { return }
        let epoch = session.sessionEpoch
        pendingMutations += 1
        failure = nil
        defer { pendingMutations -= 1 }
        do {
            var collected: [Project] = []
            var cursor: String?
            var seen: Set<String> = []
            for _ in 0..<40 {
                let page = try await api.listProjects(cursor: cursor)
                guard session.sessionEpoch == epoch else { return }
                collected.append(contentsOf: page.items)
                guard let next = page.nextCursor?.raw, !next.isEmpty, seen.insert(next).inserted else { break }
                cursor = next
            }
            guard session.sessionEpoch == epoch else { return }
            projects = collected
            activity?.record(action: "project.list", summary: "已读取项目列表。", outcome: .succeeded)
        } catch {
            guard session.sessionEpoch == epoch else { return }
            let presented = HubFailureMap.present(error)
            failure = presented
            activity?.record(action: "project.list", summary: "项目列表读取失败。", outcome: .failed, failure: presented)
        }
    }

    /// The folder this Mac remembered for the project. Missing or unreadable storage yields nil.
    public func rememberedDirectory(projectID: String) -> String? {
        try? checkouts.checkout(projectID: projectID)?.directoryPath
    }

    /// Registers this Mac's folder for a project. The absolute path is stored locally and is not sent.
    @discardableResult
    public func mapCheckout(projectID: String, directory: URL) async -> DeviceProject? {
        guard let deviceID = session.thisDeviceID else {
            return reject("先登录，让这台 Mac 记下设备。", action: "deviceProject.put")
        }
        let projectID = projectID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !projectID.isEmpty else {
            return reject("先选择或创建一个项目。", action: "deviceProject.put")
        }
        let existing: LocalCheckout?
        do {
            existing = try checkouts.checkout(projectID: projectID)
        } catch {
            return reject("本机目录记录无法读取。", action: "deviceProject.put")
        }
        let deviceProjectID = existing?.deviceProjectID ?? UUID().uuidString
        let localInstanceID = existing?.localInstanceID ?? UUID().uuidString
        guard let mapping = await putDeviceProject(
            id: deviceProjectID,
            deviceID: deviceID,
            projectID: projectID,
            localInstanceID: localInstanceID
        ) else { return nil }
        let path = directory.standardizedFileURL.path
        do {
            try checkouts.remember(LocalCheckout(
                deviceProjectID: mapping.id.raw,
                projectID: mapping.projectId.raw,
                localInstanceID: mapping.localInstanceId.raw,
                directoryPath: path
            ))
        } catch {
            let presented = PresentedFailure(code: "LOCAL_STORE", message: "映射已保存，但这台 Mac 没有记下目录。", status: nil)
            failure = presented
            activity?.record(action: "deviceProject.put", summary: presented.message, resourceID: mapping.id.raw, outcome: .failed, failure: presented)
        }
        return mapping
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
                idempotencyKey: session.runtime.idempotencyKey()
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
                idempotencyKey: session.runtime.idempotencyKey()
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
        let epoch = session.sessionEpoch
        pendingMutations += 1
        failure = nil
        defer { pendingMutations -= 1 }
        do {
            let value = try await operation()
            guard session.sessionEpoch == epoch else { return nil }
            apply(value)
            activity?.record(action: action, summary: "服务端已确认。", resourceID: resourceID, outcome: .succeeded)
            return value
        } catch {
            guard session.sessionEpoch == epoch else { return nil }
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
