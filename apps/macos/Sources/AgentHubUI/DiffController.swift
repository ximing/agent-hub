import Foundation
import Observation

/// Local read-only presentation state; the token guards publication independently of cancellation.
@MainActor
@Observable
public final class DiffController {
    public let cacheScopeID: UUID
    public private(set) var identity: DiffComparisonIdentity?
    public private(set) var result: DiffResult?
    public private(set) var isLoading = false
    private let service: DiffService
    private var token = UUID()
    private var cleanup: Task<Void, Never>?

    public init(service: DiffService = DiffService(), cacheScopeID: UUID = UUID()) {
        self.service = service
        self.cacheScopeID = cacheScopeID
    }

    public func load(_ request: DiffRequest?) async {
        guard let request, request.cacheScopeID == cacheScopeID else {
            clear()
            return
        }
        let current = UUID()
        token = current
        identity = request.identity
        result = nil
        isLoading = true
        // A reappearance cannot outrun the previous disappearance's scope cleanup.
        await cleanup?.value
        guard token == current else { return }
        guard !Task.isCancelled else {
            result = .canceled
            isLoading = false
            return
        }
        let value = await service.compare(request)
        guard token == current else { return }
        result = Task.isCancelled ? .canceled : value
        isLoading = false
    }

    public func clear() {
        token = UUID()
        identity = nil
        result = nil
        isLoading = false
        let service = service
        let scope = cacheScopeID
        let previous = cleanup
        cleanup = Task {
            await previous?.value
            await service.clear(cacheScopeID: scope)
        }
    }

    deinit {
        let service = service
        let scope = cacheScopeID
        Task {
            await service.clear(cacheScopeID: scope)
        }
    }
}
