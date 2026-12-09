import Foundation

public struct ExternalSkillUpdateOutcome: Sendable, Equatable {
    public var outcome: String
    public var errorCode: String?
    public var message: String
    public var slug: String

    public init(outcome: String, errorCode: String? = nil, message: String, slug: String) {
        self.outcome = outcome
        self.errorCode = errorCode
        self.message = message
        self.slug = slug
    }
}

/// Watch sessions verify package content on the first successful check and hourly thereafter.
public actor ExternalContentCheckSchedule {
    private var deadlines: [String: ContinuousClock.Instant] = [:]

    public init() {}

    func isDue(_ key: String) -> Bool {
        deadlines[key].map { $0 <= .now } ?? true
    }

    func verified(_ key: String) {
        deadlines[key] = .now.advanced(by: .seconds(3600))
    }
}

/// Shared external-skill update used by the CLI and the App.
/// A record may be updated only when it is `localOnly` or its service, account and device all match `trusted`.
/// Network cancellation and an account change are checked again after the fetch and before apply, remember or metadata enqueue.
public enum ExternalSkillUpdateService {
    public static func mayUpdate(_ record: ManagedInstallationRecord, trusted: TrustedSessionIdentity?) -> Bool {
        ExternalLifecycle.mayManage(record, serviceURL: trusted?.serviceURL, accountID: trusted?.accountID, deviceID: trusted?.deviceID)
    }

    /// Runs on the caller's actor. App closures stay on the main actor; CLI closures stay off it.
    nonisolated(nonsending)
    public static func update<Package>(
        record: ManagedInstallationRecord,
        trusted: TrustedSessionIdentity?,
        authorization: OperationAuthorization?,
        requireAutomaticUpdates: Bool,
        verifyContent: Bool = false,
        contentChecks: ExternalContentCheckSchedule? = nil,
        intact: nonisolated(nonsending) () async -> Bool,
        registration: nonisolated(nonsending) () async -> PluginRegistration?,
        integrityMessage: String,
        checkUpdates: nonisolated(nonsending) ([ExternalSkillUpdateItem]) async throws -> [ExternalSkillUpdate],
        fetchDigest: nonisolated(nonsending) () async throws -> String,
        fetch: nonisolated(nonsending) () async throws -> Package,
        apply: nonisolated(nonsending) (Package) async throws -> ManagedInstallationRecord,
        remember: (Package) -> Void,
        enqueueMetadata: nonisolated(nonsending) (ManagedInstallationRecord, Package) async -> Void,
        stillAllowed: nonisolated(nonsending) () async -> Bool = { true }
    ) async -> ExternalSkillUpdateOutcome {
        let slug = record.slug
        guard mayUpdate(record, trusted: trusted) else {
            return ExternalSkillUpdateOutcome(outcome: "skipped", message: "安装记录不属于当前服务、账户或这台 Mac。", slug: slug)
        }
        if let refused = await refuse(authorization, stillAllowed: stillAllowed, slug: slug) { return refused }
        if requireAutomaticUpdates, !record.automaticUpdates {
            return ExternalSkillUpdateOutcome(outcome: "skipped", message: "已固定当前版本，未覆盖。", slug: slug)
        }
        guard await intact() else {
            return ExternalSkillUpdateOutcome(outcome: "failed", errorCode: "EXTERNAL_WRITE_CONFLICT", message: integrityMessage, slug: slug)
        }
        let plugin = await registration()
        switch ExternalLifecycle.gate(plugin) {
        case .disabled:
            return ExternalSkillUpdateOutcome(outcome: "skipped", message: ExternalCheckoutSync.disabledMessage, slug: slug)
        case .missing:
            return ExternalSkillUpdateOutcome(outcome: "skipped", message: ExternalCheckoutSync.missingMessage, slug: slug)
        case .ready:
            break
        }
        guard case .externalPlugin(let pluginID, let externalID, let name, _, let version, let digest) = record.origin else {
            return ExternalSkillUpdateOutcome(outcome: "skipped", message: "不是外部来源。", slug: slug)
        }
        _ = pluginID
        if let refused = await refuse(authorization, stillAllowed: stillAllowed, slug: slug) { return refused }
        let key = record.centralEntityKey ?? record.id
        let due = await contentChecks?.isDue(key) ?? false
        let hasUpdate: Bool
        do {
            hasUpdate = try await ExternalLifecycle.remoteHasUpdate(
                externalID: externalID, externalName: name, upstreamVersion: version, installedDigest: digest,
                capabilities: plugin?.manifest.capabilities ?? [], verifyContent: verifyContent || due,
                checkUpdates: checkUpdates,
                fetchDigest: fetchDigest)
        } catch is CancellationError {
            return cancelled(slug)
        } catch {
            let described = ExternalLifecycle.describe(error)
            return ExternalSkillUpdateOutcome(outcome: "failed", errorCode: described.code, message: described.message, slug: slug)
        }
        if let refused = await refuse(authorization, stillAllowed: stillAllowed, slug: slug) { return refused }
        guard hasUpdate else {
            if verifyContent || due { await contentChecks?.verified(key) }
            return ExternalSkillUpdateOutcome(outcome: "skipped", message: "已是当前版本。", slug: slug)
        }
        let package: Package
        do {
            package = try await fetch()
        } catch is CancellationError {
            return cancelled(slug)
        } catch {
            let described = ExternalLifecycle.describe(error)
            return ExternalSkillUpdateOutcome(outcome: "failed", errorCode: described.code, message: described.message, slug: slug)
        }
        if let refused = await refuse(authorization, stillAllowed: stillAllowed, slug: slug) { return refused }
        guard mayUpdate(record, trusted: trusted) else {
            return cancelled(slug)
        }
        if Task.isCancelled { return cancelled(slug) }
        if let authorization, !authorization.writeGate() { return cancelled(slug) }
        let updated: ManagedInstallationRecord
        do {
            updated = try await apply(package)
        } catch is CancellationError {
            return cancelled(slug)
        } catch {
            let described = ExternalLifecycle.describe(error)
            return ExternalSkillUpdateOutcome(outcome: "failed", errorCode: described.code, message: described.message, slug: slug)
        }
        if let refused = await refuse(authorization, stillAllowed: stillAllowed, slug: updated.slug) { return refused }
        remember(package)
        if await allowed(authorization, stillAllowed: stillAllowed) {
            await enqueueMetadata(updated, package)
        }
        await contentChecks?.verified(key)
        return ExternalSkillUpdateOutcome(outcome: "updated", message: "已更新", slug: updated.slug)
    }

    nonisolated(nonsending)
    private static func allowed(_ authorization: OperationAuthorization?, stillAllowed: nonisolated(nonsending) () async -> Bool) async -> Bool {
        if let authorization, await !authorization.allowsWrite() { return false }
        if Task.isCancelled { return false }
        if let authorization, !authorization.writeGate() { return false }
        let allowed = await stillAllowed()
        if Task.isCancelled || !allowed { return false }
        if let authorization, !authorization.writeGate() { return false }
        return true
    }

    nonisolated(nonsending)
    private static func refuse(_ authorization: OperationAuthorization?, stillAllowed: nonisolated(nonsending) () async -> Bool, slug: String) async -> ExternalSkillUpdateOutcome? {
        if await allowed(authorization, stillAllowed: stillAllowed) { return nil }
        return cancelled(slug)
    }

    private static func cancelled(_ slug: String) -> ExternalSkillUpdateOutcome {
        ExternalSkillUpdateOutcome(outcome: "failed", errorCode: "CANCELLED", message: "已取消，未写入。", slug: slug)
    }
}
