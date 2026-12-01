import Foundation

/// A short-lived admission token. Invalidating it never waits for filesystem IO.
/// Operations already writing may finish for their captured account; queued operations stop.
public final class LocalInstallationAccess: Sendable {
    private let lock = NSLock()
    private nonisolated(unsafe) var active = true
    private nonisolated(unsafe) var cancelled: (@Sendable () -> Bool)?
    public init() {}
    public func invalidate() { lock.withLock { active = false } }
    /// While `probe` returns true, `isActive` is false. Installers already consult `isActive` before a file transaction.
    public func observeCancellation(_ probe: @escaping @Sendable () -> Bool) {
        lock.withLock { cancelled = probe }
    }
    public var isActive: Bool {
        let probe = lock.withLock { cancelled }
        if probe?() == true { return false }
        return lock.withLock { active }
    }
}

/// GUI device identity and cursor IO share one serial executor. The synchronous store
/// remains available to CLI callers; this actor never performs disk work on MainActor.
public actor LocalInstallationRepository {
    private let store: LocalInstallationStore
    private let beforeAccess: @Sendable () -> Void

    public init(store: LocalInstallationStore) {
        self.store = store; beforeAccess = {}
    }

    init(store: LocalInstallationStore, beforeAccess: @escaping @Sendable () -> Void) {
        self.store = store; self.beforeAccess = beforeAccess
    }

    public func deviceID(serviceURL: String, accountID: String, access: LocalInstallationAccess? = nil) throws -> String? {
        try begin(access)
        return try store.deviceID(serviceURL: serviceURL, accountID: accountID)
    }

    public func record(serviceURL: String, accountID: String, deviceID: String, access: LocalInstallationAccess? = nil) throws {
        try begin(access)
        if try store.deviceID(serviceURL: serviceURL, accountID: accountID) == deviceID { return }
        try check(access)
        try store.record(serviceURL: serviceURL, accountID: accountID, deviceID: deviceID)
    }

    public func syncCursor(serviceURL: String, accountID: String, access: LocalInstallationAccess? = nil) throws -> String {
        try begin(access)
        return try store.syncCursor(serviceURL: serviceURL, accountID: accountID)
    }

    /// Returns false without writing for an unchanged cursor. Load/compare/save has no suspension point.
    @discardableResult
    public func setSyncCursorIfChanged(_ cursor: String, serviceURL: String, accountID: String,
                                       access: LocalInstallationAccess? = nil) throws -> Bool {
        try begin(access)
        guard try store.syncCursor(serviceURL: serviceURL, accountID: accountID) != cursor else { return false }
        try check(access)
        try store.setSyncCursor(cursor, serviceURL: serviceURL, accountID: accountID)
        return true
    }

    private func begin(_ access: LocalInstallationAccess?) throws {
        try check(access); beforeAccess(); try check(access)
    }
    private func check(_ access: LocalInstallationAccess?) throws {
        try Task.checkCancellation()
        if access?.isActive == false { throw CancellationError() }
    }
}
