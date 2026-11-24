import Foundation

/// One replaceable read family. Models still check their request and resource identities before publishing.
/// Pagination deliberately shares its family's slot: refresh replaces a page read and vice versa.
@MainActor
final class ReadTaskSlot {
    private var cancelTask: (() -> Void)?
    private var requestID = 0

    var isActive: Bool { cancelTask != nil }

    func start<Value: Sendable>(
        _ operation: @escaping @MainActor () async throws -> Value
    ) -> ReadTask<Value> {
        cancel()
        let task = Task {
            try Task.checkCancellation()
            do {
                let value = try await operation()
                // A non-cooperative transport may return after cancellation. Never publish that value.
                try Task.checkCancellation()
                return value
            } catch {
                try Task.checkCancellation()
                throw error
            }
        }
        cancelTask = { task.cancel() }
        return ReadTask(id: requestID, task: task)
    }

    func isCurrent(_ id: Int) -> Bool { requestID == id }

    func finish(_ id: Int) {
        if isCurrent(id) { cancelTask = nil }
    }

    func cancel() {
        requestID += 1
        cancelTask?()
        cancelTask = nil
    }
}

struct ReadTask<Value: Sendable>: Sendable {
    let id: Int
    let task: Task<Value, Error>

    func value(onCancel: @escaping @MainActor @Sendable () -> Void = {}) async throws -> Value {
        // Capture this request's handle. An old caller must never cancel a newer request in the slot.
        try await withTaskCancellationHandler {
            let value = try await task.value
            try Task.checkCancellation()
            return value
        } onCancel: {
            task.cancel()
            Task { @MainActor in onCancel() }
        }
    }
}
