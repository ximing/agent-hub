import Foundation

/// Account identity captured for one sync round or one command.
/// A later login does not replace this value.
public struct TrustedSessionIdentity: Equatable, Sendable {
    public var serviceURL: String
    public var accountID: String
    public var deviceID: String

    public init(serviceURL: String, accountID: String, deviceID: String) {
        self.serviceURL = LocalInstallationStore.normalizeServiceURL(serviceURL)
        self.accountID = accountID
        self.deviceID = deviceID
    }
}

/// Live installation ledger used before checkout prune.
/// `.incomplete` means the caller is busy and prune must wait.
/// `.unavailable` means the read failed and prune must not run.
public enum InstallationLedgerRead: Sendable {
    case ready([ManagedInstallationRecord])
    case incomplete
    case unavailable
}

/// Stays writable only while the captured account is still current, the access
/// handle is active, and neither the task nor the external cancel flag is set.
/// Call `checkpoint()` after every await and before a remote mutation or file transaction.
public final class OperationAuthorization: @unchecked Sendable {
    public let access: LocalInstallationAccess
    private let captured: TrustedSessionIdentity?
    private let current: @Sendable () async -> TrustedSessionIdentity?
    private let isCancelled: @Sendable () -> Bool
    private let lock = NSLock()
    private var locallyCancelled = false

    /// `captured == nil` means no trusted account (logged out or this Mac is not registered).
    /// Writes then depend on cancel flags only. Callers must still refuse records that are not `localOnly`.
    public init(captured: TrustedSessionIdentity?,
                current: @escaping @Sendable () async -> TrustedSessionIdentity?,
                access: LocalInstallationAccess,
                isCancelled: @escaping @Sendable () -> Bool = { false }) {
        self.captured = captured
        self.current = current
        self.access = access
        self.isCancelled = isCancelled
    }

    public func cancel() {
        lock.withLock { locallyCancelled = true }
        access.invalidate()
    }

    public func allowsWrite() async -> Bool {
        if !writeGate() { return false }
        guard let captured else { return true }
        // The identity query can await. Cancel, access, and the account can change during that wait.
        guard let now = await current() else { return false }
        if !writeGate() { return false }
        return now == captured
    }

    /// Task cancellation, the external flag, local invalidation, and the access handle.
    /// Synchronous. Call it immediately after an authorization await. Do not await again to sample the same flag.
    public func writeGate() -> Bool {
        if Task.isCancelled || isCancelled() { return false }
        if lock.withLock({ locallyCancelled }) || !access.isActive { return false }
        return true
    }

    public func checkpoint() async throws {
        if await !allowsWrite() { throw CancellationError() }
    }
}

/// One continue query, then the synchronous gate. A second query only moves the window:
/// a callback can set cancellation and still return true.
enum ImmediateWriteBoundary {
    static func blocked(_ shouldContinue: @Sendable () async -> Bool, writeGate: @Sendable () -> Bool) async -> Bool {
        if Task.isCancelled || !writeGate() { return true }
        let continued = await shouldContinue()
        if Task.isCancelled || !continued || !writeGate() { return true }
        return false
    }
}
