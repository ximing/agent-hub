import AgentHubContract
import Foundation

/// Server identity for a project folder. The absolute path is never a field of the request.
public enum ProjectMapping {
    public struct Identity: Equatable, Sendable {
        public var deviceProjectID: String
        public var localInstanceID: String
        /// Last server generation, or `"0"` for the first write.
        public var baseGeneration: String

        public init(deviceProjectID: String, localInstanceID: String, baseGeneration: String) {
            self.deviceProjectID = deviceProjectID
            self.localInstanceID = localInstanceID
            self.baseGeneration = baseGeneration
        }
    }

    /// Reuses the local device-project and instance ids. Generation comes only from the server value the caller already read.
    public static func identity(existing: LocalCheckout?, serverGeneration: String?, newID: () -> String = { UUID().uuidString }) -> Identity {
        let generation = serverGeneration?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Identity(
            deviceProjectID: existing?.deviceProjectID ?? newID(),
            localInstanceID: existing?.localInstanceID ?? newID(),
            baseGeneration: (generation?.isEmpty == false) ? generation! : "0"
        )
    }

    public static func request(deviceID: String, projectID: String, identity: Identity) -> PutDeviceProjectRequest {
        PutDeviceProjectRequest(
            deviceId: deviceID,
            projectId: projectID,
            localInstanceId: identity.localInstanceID,
            baseGeneration: identity.baseGeneration
        )
    }

    public static func checkout(from mapping: DeviceProject, directoryPath: String) -> LocalCheckout {
        LocalCheckout(
            deviceProjectID: mapping.id.raw,
            projectID: mapping.projectId.raw,
            localInstanceID: mapping.localInstanceId.raw,
            directoryPath: directoryPath
        )
    }

    /// The generation to send on the next update of a device project the server already returned.
    public static func generation(forDeviceProject id: String, in projects: [DeviceProject]) -> String? {
        projects.first { $0.id.raw == id }?.generation.raw
    }
}

/// Profile writes copy `runtimeVerified` exactly. A omitted flag is false; this type does not infer it.
public enum AgentProfileWrite {
    public static func baseGeneration(existing: String?) -> String {
        let trimmed = existing?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "0" : trimmed
    }

    public static func request(
        baseGeneration: String,
        product: String,
        surface: String,
        version: String,
        adapterVersion: String,
        support: String,
        evidence: [ProfileEvidenceBody],
        runtimeVerified: Bool,
        capabilitiesDigest: String?
    ) -> PutAgentProfileRequest {
        PutAgentProfileRequest(
            baseGeneration: baseGeneration,
            product: product,
            surface: surface,
            version: version,
            adapterVersion: adapterVersion,
            support: support,
            evidence: evidence,
            runtimeVerified: runtimeVerified,
            capabilitiesDigest: capabilitiesDigest
        )
    }
}
