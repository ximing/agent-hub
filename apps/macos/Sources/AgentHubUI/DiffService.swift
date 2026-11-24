import Foundation

/// Revision IDs and immutable content digests, never account display names or body text.
/// Digests must bind the supplied readable bodies; change the identity whenever those bodies change.
public struct DiffComparisonIdentity: Hashable, Sendable {
    public let oldRevisionID: String?
    public let newRevisionID: String
    public let oldTextDigest: String
    public let newTextDigest: String

    public init(oldRevisionID: String?, newRevisionID: String, oldTextDigest: String, newTextDigest: String) {
        self.oldRevisionID = oldRevisionID
        self.newRevisionID = newRevisionID
        self.oldTextDigest = oldTextDigest
        self.newTextDigest = newTextDigest
    }
}

public struct DiffRequest: Sendable {
    public let cacheScopeID: UUID
    public let identity: DiffComparisonIdentity
    public let old: String
    public let new: String

    public init(cacheScopeID: UUID, identity: DiffComparisonIdentity, old: String, new: String) {
        self.cacheScopeID = cacheScopeID
        self.identity = identity
        self.old = old
        self.new = new
    }
}

public enum DiffSizeLimit: Equatable, Sendable {
    case inputBytes
    case lineCount
    case residualProduct
}

public enum DiffResult: Equatable, Sendable {
    case ready(TextDiff)
    case tooLarge(DiffSizeLimit)
    case canceled
}

public struct DiffCacheStatistics: Equatable, Sendable {
    public let count: Int
    public let estimatedBytes: Int
}

/// A latest-comparison lane for one UI consumer. Identical requests share a running job.
/// One detached calculation and one replaceable pending request bound synchronous work;
/// canceling a calculation never frees its slot until it actually finishes.
public actor DiffService {
    public static let maximumInputUTF8Bytes = 2 * 1_024 * 1_024
    public static let maximumLinesPerSide = 20_000
    public static let maximumResidualProduct = 2_000_000
    public static let maximumCacheCount = 4
    public static let maximumCacheEstimatedBytes = 8 * 1_024 * 1_024

    private struct Key: Hashable, Sendable {
        let scope: UUID
        let identity: DiffComparisonIdentity
    }
    private struct Job {
        let id = UUID()
        let request: DiffRequest
        var waiters: [UUID: CheckedContinuation<DiffResult, Never>]
        var obsolete = false
        var task: Task<Void, Never>?
        var key: Key { Key(scope: request.cacheScopeID, identity: request.identity) }
    }
    private struct CacheEntry {
        let key: Key
        let diff: TextDiff
        let bytes: Int
    }

    private let compute: @Sendable (DiffRequest) async -> DiffResult
    private let didRegister: @Sendable () -> Void
    private var running: Job?
    private var pending: Job?
    // Least recently used first; entries contain output only, no separate input bodies.
    private var cache: [CacheEntry] = []

    public init() {
        compute = { request in Self.calculate(request) }
        didRegister = {}
    }

    // Deterministic suspension seam for cancellation and scheduling tests.
    init(didRegister: @escaping @Sendable () -> Void = {}, compute: @escaping @Sendable (DiffRequest) async -> DiffResult) {
        self.compute = compute
        self.didRegister = didRegister
    }

    public func compare(_ request: DiffRequest) async -> DiffResult {
        let waiter = UUID()
        let result: DiffResult = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: .canceled)
                } else {
                    enqueue(request, waiter: waiter, continuation: continuation)
                }
            }
        } onCancel: {
            Task { await self.cancel(waiter: waiter) }
        }
        // Cancellation can race the completion message; never hand the caller a stale ready result.
        return Task.isCancelled ? .canceled : result
    }

    /// Call on disappearance or session invalidation. A subsequent request can reuse the scope;
    /// an old worker can neither repopulate its cache nor publish into that new lifetime.
    public func clear(cacheScopeID: UUID) {
        cache.removeAll { $0.key.scope == cacheScopeID }
        if running?.key.scope == cacheScopeID { invalidateRunning() }
        if pending?.key.scope == cacheScopeID { discardPending() }
    }

    /// Minimal hook for a future session epoch/account/service change.
    public func clearAll() {
        cache.removeAll()
        invalidateRunning()
        discardPending()
    }

    public func cacheStatistics() -> DiffCacheStatistics {
        DiffCacheStatistics(count: cache.count, estimatedBytes: cache.reduce(0) { $0 + $1.bytes })
    }

    private func enqueue(_ request: DiffRequest, waiter: UUID, continuation: CheckedContinuation<DiffResult, Never>) {
        defer { didRegister() }
        let key = Key(scope: request.cacheScopeID, identity: request.identity)
        if running?.key != key { invalidateRunning() }
        if pending?.key != key { discardPending() }
        if let index = cache.firstIndex(where: { $0.key == key }) {
            let entry = cache.remove(at: index)
            cache.append(entry)
            continuation.resume(returning: .ready(entry.diff))
            return
        }
        if running?.key == key, running?.obsolete == false {
            running?.waiters[waiter] = continuation
        } else if pending?.key == key {
            pending?.waiters[waiter] = continuation
        } else {
            let job = Job(request: request, waiters: [waiter: continuation])
            if running == nil { start(job) } else { pending = job }
        }
    }

    private func start(_ job: Job) {
        running = job
        let compute = self.compute
        let request = job.request
        let id = job.id
        running?.task = Task.detached(priority: .userInitiated) {
            let result = await compute(request)
            await self.finished(id: id, result: result)
        }
    }

    private func finished(id: UUID, result: DiffResult) {
        guard let job = running, job.id == id else { return }
        running = nil
        if !job.obsolete && !job.waiters.isEmpty {
            if case .ready(let diff) = result { store(diff, key: job.key) }
            for waiter in job.waiters.values { waiter.resume(returning: result) }
        }
        if let next = pending {
            pending = nil
            start(next)
        }
    }

    private func cancel(waiter id: UUID) {
        if let waiter = running?.waiters.removeValue(forKey: id) {
            waiter.resume(returning: .canceled)
            if running?.waiters.isEmpty == true { invalidateRunning() }
        }
        if let waiter = pending?.waiters.removeValue(forKey: id) {
            waiter.resume(returning: .canceled)
            if pending?.waiters.isEmpty == true { pending = nil }
        }
    }

    private func invalidateRunning() {
        guard var job = running else { return }
        job.obsolete = true
        job.task?.cancel()
        for waiter in job.waiters.values { waiter.resume(returning: .canceled) }
        job.waiters.removeAll()
        running = job
    }

    private func discardPending() {
        guard let job = pending else { return }
        pending = nil
        for waiter in job.waiters.values { waiter.resume(returning: .canceled) }
    }

    private func store(_ diff: TextDiff, key: Key) {
        // Conservative estimate: line storage + UTF8 storage + per-line allocation allowance + key.
        let bytes = diff.lines.reduce(256) { $0 + MemoryLayout<TextDiff.Line>.stride + 32 + $1.text.utf8.count }
            + (key.identity.oldRevisionID?.utf8.count ?? 0) + key.identity.newRevisionID.utf8.count
            + key.identity.oldTextDigest.utf8.count + key.identity.newTextDigest.utf8.count
        guard bytes <= Self.maximumCacheEstimatedBytes else { return }
        cache.removeAll { $0.key == key }
        cache.append(CacheEntry(key: key, diff: diff, bytes: bytes))
        while cache.count > Self.maximumCacheCount || cacheStatistics().estimatedBytes > Self.maximumCacheEstimatedBytes {
            cache.removeFirst()
        }
    }

    static func exceedsProductLimit(_ oldCount: Int, _ newCount: Int) -> Bool {
        // Division avoids overflow even when tested independently with Int.max.
        newCount > 0 && oldCount > maximumResidualProduct / newCount
    }

    private static func exceedsLineLimit(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        var count = 0
        for byte in text.utf8 where byte == 10 {
            count += 1
            if count > maximumLinesPerSide { return true }
        }
        if text.utf8.last != 10 { count += 1 }
        return count > maximumLinesPerSide
    }

    nonisolated static func calculate(_ request: DiffRequest) -> DiffResult {
        guard !Task.isCancelled else { return .canceled }
        let oldBytes = request.old.utf8.count
        guard oldBytes <= maximumInputUTF8Bytes,
              request.new.utf8.count <= maximumInputUTF8Bytes - oldBytes else { return .tooLarge(.inputBytes) }
        guard !exceedsLineLimit(request.old), !exceedsLineLimit(request.new) else { return .tooLarge(.lineCount) }
        let prepared = TextDiff.Prepared(old: request.old, new: request.new)
        guard !Task.isCancelled else { return .canceled }
        guard !exceedsProductLimit(prepared.oldResidualCount, prepared.newResidualCount) else {
            return .tooLarge(.residualProduct)
        }
        let diff = TextDiff(prepared: prepared)
        return Task.isCancelled ? .canceled : .ready(diff)
    }
}
