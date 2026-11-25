import Foundation

/// Verified Hub content and locally authorized plugin content share one journaled
/// commit engine. Only this entry point accepts a server deployment plan.
public actor ManagedAssetInstaller {
    public nonisolated let stateDirectory: URL
    private let engine: ManagedDirectoryCommitEngine
    public init(stateDirectory: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.stateDirectory = stateDirectory
        engine = ManagedDirectoryCommitEngine(stateDirectory: stateDirectory, now: now)
    }
    init(stateDirectory: URL, now: @escaping @Sendable () -> Date = { Date() }, hooks: ManagedInstallerHooks) {
        self.stateDirectory = stateDirectory
        engine = ManagedDirectoryCommitEngine(stateDirectory: stateDirectory, now: now, hooks: hooks)
    }
    public func preflight(authorization: ManagedInstallationAuthorization, slug: String,
                          identity: ManagedInstallationIdentity, existingInstallationID: String? = nil,
                          access: LocalInstallationAccess? = nil) async throws -> ManagedInstallationPreflight {
        try await engine.preflight(authorization: authorization, slug: slug, identity: identity,
                                   existingInstallationID: existingInstallationID, access: access)
    }
    public func apply(_ request: ManagedInstallationRequest) async throws -> ManagedInstallationRecord { try await engine.apply(request) }
    public func status(record: ManagedInstallationRecord) async -> ManagedInstallationStatus { await engine.status(record: record) }
    public func recover(identity: ManagedInstallationIdentity, authorization: ManagedInstallationAuthorization,
                        access: LocalInstallationAccess? = nil) async throws -> [ManagedInstallationRecord] {
        try await engine.recover(identity: identity, authorization: authorization, access: access)
    }
}
extension DeploymentCore {
    /// Production typed entry. A loose plan without verified bytes remains refused.
    public func apply(request: ManagedInstallationRequest) async throws -> ManagedInstallationRecord {
        try await ManagedAssetInstaller(stateDirectory: stateDirectory).apply(request)
    }
}
