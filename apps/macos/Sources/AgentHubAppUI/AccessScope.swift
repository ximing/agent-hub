import Foundation

/// Each invocation owns its own start/stop pairs, including overlapping reads.
/// A false start can mean an ordinary URL needs no scope; the actual read still
/// determines whether access succeeds. Never stop an access that did not start.
@MainActor
struct AccessScope {
    private let start: (URL) -> Bool
    private let stop: (URL) -> Void

    init(
        start: @escaping (URL) -> Bool = { $0.startAccessingSecurityScopedResource() },
        stop: @escaping (URL) -> Void = { $0.stopAccessingSecurityScopedResource() }
    ) {
        self.start = start
        self.stop = stop
    }

    func withAccess<Value>(to urls: [URL], operation: () throws -> Value) rethrows -> Value {
        let started = urls.filter { start($0) }
        defer { started.reversed().forEach { stop($0) } }
        return try operation()
    }

    /// Scope remains live until the async operation actually exits, including
    /// cancellation cleanup. Unstructured work must be awaited inside the body.
    func withAccess<Value>(
        to urls: [URL],
        operation: @MainActor () async throws -> Value
    ) async rethrows -> Value {
        let started = urls.filter { start($0) }
        defer { started.reversed().forEach { stop($0) } }
        return try await operation()
    }
}
