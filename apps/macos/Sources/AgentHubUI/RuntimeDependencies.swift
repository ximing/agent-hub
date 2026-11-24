import Foundation

/// Wall time is for business dates; sleep uses a monotonic clock and cooperates with cancellation.
public struct RuntimeDependencies: Sendable {
    public var now: @Sendable () -> Date
    public var makeUUID: @Sendable () -> UUID
    public var sleep: @Sendable (Duration) async throws -> Void

    public init(
        now: @escaping @Sendable () -> Date = { Date() },
        makeUUID: @escaping @Sendable () -> UUID = { UUID() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { duration in
            try await ContinuousClock().sleep(for: duration)
        }
    ) {
        self.now = now
        self.makeUUID = makeUUID
        self.sleep = sleep
    }

    public static let live = RuntimeDependencies()

    public func idempotencyKey() -> String { makeUUID().uuidString }
}
