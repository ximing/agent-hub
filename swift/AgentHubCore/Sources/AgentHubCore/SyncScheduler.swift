import Foundation

/// Wall clock for production. `sleep` returns within about a second after cancellation.
public struct SystemSyncClock: SyncClock {
    private let cancellation: SyncCancellation?

    public init(cancellation: SyncCancellation? = nil) {
        self.cancellation = cancellation
    }

    public func now() -> Date { Date() }

    public func sleep(seconds: TimeInterval) async throws {
        var remaining = max(0, seconds)
        while remaining > 0 {
            if Task.isCancelled || cancellation?.isCancelled() == true { throw CancellationError() }
            let slice = min(1, remaining)
            try await Task.sleep(nanoseconds: UInt64(slice * 1_000_000_000))
            remaining -= slice
        }
        if Task.isCancelled || cancellation?.isCancelled() == true { throw CancellationError() }
    }
}

public protocol SyncClock: Sendable {
    func now() -> Date
    func sleep(seconds: TimeInterval) async throws
}

/// Test clock. `sleep` records the requested delay and waits until `resume`.
public final class ManualSyncClock: SyncClock, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    private var recorded: [TimeInterval] = []
    private var waiters: [CheckedContinuation<Void, Error>] = []
    private var permits = 0

    public init(now: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        current = now
    }

    public func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    public func sleeps() -> [TimeInterval] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    public func sleep(seconds: TimeInterval) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lock.lock()
            recorded.append(seconds)
            if permits > 0 {
                permits -= 1
                lock.unlock()
                continuation.resume()
                return
            }
            waiters.append(continuation)
            lock.unlock()
        }
    }

    /// Unblocks one waiter. Time moves only by `advancing`.
    public func resume(advancing seconds: TimeInterval = 0) {
        lock.lock()
        current = current.addingTimeInterval(seconds)
        if waiters.isEmpty {
            permits += 1
            lock.unlock()
            return
        }
        let waiter = waiters.removeFirst()
        lock.unlock()
        waiter.resume()
    }

    public func cancelWaiters() {
        lock.lock()
        let pending = waiters
        waiters = []
        lock.unlock()
        for waiter in pending {
            waiter.resume(throwing: CancellationError())
        }
    }
}

public final class SyncCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    public init() {}

    public func cancel() {
        lock.lock()
        flag = true
        lock.unlock()
    }

    public func isCancelled() -> Bool {
        if Task.isCancelled { return true }
        lock.lock()
        defer { lock.unlock() }
        return flag
    }
}

public struct SyncAccount: Equatable, Sendable {
    public var serviceURL: String
    public var accountID: String

    public init(serviceURL: String, accountID: String) {
        self.serviceURL = serviceURL
        self.accountID = accountID
    }
}

public enum SyncAccountRead: Equatable, Sendable {
    case ready(SyncAccount)
    case absent
    case unavailable(exitCode: Int32, message: String)
}

/// Shared central-entity claim for one round. A skipped origin must not claim the key.
public final class SyncClaimSet: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: Set<String> = []

    public init() {}

    /// Returns true when this caller is the first to claim `key`.
    public func claim(_ key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return seen.insert(key).inserted
    }
}

public struct SyncLaneItem: Codable, Equatable, Sendable {
    public var lane: String
    public var target: String
    public var status: OperationItemStatus
    public var exitCode: Int32
    public var message: String
    public var wrote: Bool
    public var followUp: String?
    public var stopsLaterLanes: Bool
    public var errorCode: String?

    public init(lane: String, target: String, status: OperationItemStatus, exitCode: Int32, message: String, wrote: Bool,
                followUp: String? = nil, stopsLaterLanes: Bool = false, errorCode: String? = nil) {
        self.lane = lane
        self.target = target
        self.status = status
        self.exitCode = exitCode
        self.message = message
        self.wrote = wrote
        self.followUp = followUp
        self.stopsLaterLanes = stopsLaterLanes
        self.errorCode = errorCode
    }
}

public struct SyncRoundContext: Sendable {
    public var round: Int
    public var accountRead: SyncAccountRead
    public var progress: any OperationProgressSink
    public var claim: SyncClaimSet
    public var isCancelled: @Sendable () -> Bool
    public var stillCurrent: @Sendable () async -> Bool

    public init(round: Int, accountRead: SyncAccountRead, progress: any OperationProgressSink, claim: SyncClaimSet,
                isCancelled: @escaping @Sendable () -> Bool, stillCurrent: @escaping @Sendable () async -> Bool) {
        self.round = round
        self.accountRead = accountRead
        self.progress = progress
        self.claim = claim
        self.isCancelled = isCancelled
        self.stillCurrent = stillCurrent
    }
}

public struct SyncLane: Sendable {
    public var id: String
    /// Hub writes stay idle when the account is missing. External checkout may ignore the account.
    public var requiresAccount: Bool
    public var enabled: @Sendable () async -> Bool
    public var interval: @Sendable () async -> TimeInterval
    public var run: @Sendable (SyncRoundContext) async -> [SyncLaneItem]

    public init(id: String, requiresAccount: Bool, enabled: @escaping @Sendable () async -> Bool,
                interval: @escaping @Sendable () async -> TimeInterval,
                run: @escaping @Sendable (SyncRoundContext) async -> [SyncLaneItem]) {
        self.id = id
        self.requiresAccount = requiresAccount
        self.enabled = enabled
        self.interval = interval
        self.run = run
    }
}

public enum SyncRunMode: String, Codable, Sendable {
    case once
    case watch
}

public struct SyncScheduleReport: Codable, Equatable, Sendable {
    public var mode: String
    public var rounds: Int
    public var cancelled: Bool
    public var stopReason: String?
    public var daemonInstalled: Bool
    public var items: [SyncLaneItem]
    public var exitCode: Int32
    public var succeeded: Bool
    /// True when `watch` dropped older items. Counts and `exitCode` still include those items.
    public var itemsTruncated: Bool
    public var completed: Int
    public var skipped: Int
    public var failed: Int
    public var pending: Int
    public var wrote: Int
    /// Worst blocking item across the whole run, including items no longer retained.
    public var blockingErrorCode: String?
    public var blockingMessage: String?

    public init(mode: String, rounds: Int, cancelled: Bool, stopReason: String?, items: [SyncLaneItem], exitCode: Int32, succeeded: Bool,
                itemsTruncated: Bool = false, completed: Int = 0, skipped: Int = 0, failed: Int = 0, pending: Int = 0, wrote: Int = 0,
                blockingErrorCode: String? = nil, blockingMessage: String? = nil) {
        self.mode = mode
        self.rounds = rounds
        self.cancelled = cancelled
        self.stopReason = stopReason
        self.daemonInstalled = false
        self.items = items
        self.exitCode = exitCode
        self.succeeded = succeeded
        self.itemsTruncated = itemsTruncated
        self.completed = completed
        self.skipped = skipped
        self.failed = failed
        self.pending = pending
        self.wrote = wrote
        self.blockingErrorCode = blockingErrorCode
        self.blockingMessage = blockingMessage
    }
}

public enum SyncText {
    public static func redact(_ text: String) -> String {
        var value = replacing(text, #"(?i)bearer\s+\S+"#, "Bearer [redacted]")
        value = replacing(value, #"github_pat_[A-Za-z0-9_]+"#, "[redacted]")
        value = replacing(value, #"ghp_[A-Za-z0-9]+"#, "[redacted]")
        value = replacing(value, #"(?i)\b(token|password|secret)\s*[:=]\s*\S+"#, "$1=[redacted]")
        return stripQuery(value)
    }

    private static func replacing(_ text: String, _ pattern: String, _ template: String) -> String {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return expression.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    private static func stripQuery(_ text: String) -> String {
        guard let expression = try? NSRegularExpression(pattern: #"https?://\S+"#) else { return text }
        var result = text
        let matches = expression.matches(in: result, range: NSRange(result.startIndex..., in: result))
        for match in matches.reversed() {
            guard let span = Range(match.range, in: result) else { continue }
            let raw = String(result[span])
            guard let query = raw.firstIndex(of: "?") else { continue }
            result.replaceSubrange(span, with: String(raw[..<query]))
        }
        return result
    }
}

/// Process-lifetime scheduler. It never installs a background service.
public enum SyncScheduler {
    private static let minimumSleep: TimeInterval = 1
    private static let idleRecheck: TimeInterval = 30
    /// Newest watch items kept in the detail list. One `--once` round is not trimmed.
    /// Trimming does not change the cumulative counts or the exit code.
    public static let retainedItemLimit = 64

    public static func run(mode: SyncRunMode, lanes: [SyncLane], account: @escaping @Sendable () async -> SyncAccountRead,
                           clock: any SyncClock, cancellation: SyncCancellation, progress: any OperationProgressSink,
                           maxRounds: Int? = nil) async -> SyncScheduleReport {
        var items: [SyncLaneItem] = []
        var totals = SyncOutcomeTotals()
        var rounds = 0
        var cancelled = false
        var stopReason: String?
        var itemsTruncated = false
        var nextDue: [String: Date] = [:]
        while true {
            if cancellation.isCancelled() {
                cancelled = true
                stopReason = "cancelled"
                break
            }
            rounds += 1
            let claim = SyncClaimSet()
            let round = await runRound(round: rounds, lanes: lanes, account: account, clock: clock, cancellation: cancellation,
                                       progress: progress, claim: claim, nextDue: &nextDue)
            items.append(contentsOf: round.items)
            totals.add(round.items)
            if mode == .watch, items.count > Self.retainedItemLimit {
                items.removeFirst(items.count - Self.retainedItemLimit)
                itemsTruncated = true
            }
            if round.cancelled { cancelled = true }
            if let reason = round.stopReason { stopReason = reason }
            if round.stop { break }
            if mode == .once { break }
            if let maxRounds, rounds >= maxRounds { break }
            let pause = await sleepInterval(lanes: lanes, nextDue: nextDue, now: clock.now())
            do {
                try await clock.sleep(seconds: pause)
            } catch {
                cancelled = true
                stopReason = "cancelled"
                break
            }
            if cancellation.isCancelled() {
                cancelled = true
                stopReason = "cancelled"
                break
            }
        }
        return SyncScheduleReport(mode: mode.rawValue, rounds: rounds, cancelled: cancelled, stopReason: stopReason,
                                  items: items, exitCode: totals.exitCode, succeeded: totals.succeeded,
                                  itemsTruncated: itemsTruncated, completed: totals.completed, skipped: totals.skipped,
                                  failed: totals.failed, pending: totals.pending, wrote: totals.wrote,
                                  blockingErrorCode: totals.blockingErrorCode, blockingMessage: totals.blockingMessage)
    }

    private struct RoundStop {
        var items: [SyncLaneItem]
        var stop: Bool
        var cancelled: Bool
        var stopReason: String?
    }

    private static func runRound(round: Int, lanes: [SyncLane], account: @escaping @Sendable () async -> SyncAccountRead,
                                 clock: any SyncClock, cancellation: SyncCancellation, progress: any OperationProgressSink,
                                 claim: SyncClaimSet, nextDue: inout [String: Date]) async -> RoundStop {
        var items: [SyncLaneItem] = []
        var baseline: SyncAccountRead?
        let now = clock.now()
        for index in lanes.indices {
            let lane = lanes[index]
            if cancellation.isCancelled() {
                items.append(contentsOf: stopItems(Array(lanes[index...]), message: "已取消，未写入。", exitCode: 2, errorCode: "CANCELLED"))
                return RoundStop(items: items, stop: true, cancelled: true, stopReason: "cancelled")
            }
            let enabled = await lane.enabled()
            if !enabled {
                items.append(skipped(lane.id, "已关闭，未写入。"))
                continue
            }
            if let due = nextDue[lane.id], due > now {
                items.append(skipped(lane.id, "未到间隔，本轮未写入。"))
                continue
            }
            let read = await account()
            if let baseline, baseline != read {
                items.append(contentsOf: stopItems(Array(lanes[index...]), message: "账户已变化，已停止后续写入。", exitCode: 2, errorCode: "VALIDATION"))
                return RoundStop(items: items, stop: true, cancelled: false, stopReason: "account-changed")
            }
            if baseline == nil { baseline = read }
            if lane.requiresAccount {
                switch read {
                case .absent:
                    items.append(failed(lane.id, exitCode: ProcessExitCode.unauthenticated, message: "未登录，未写入。", errorCode: "UNAUTHENTICATED"))
                    await schedule(lane, clock: clock, nextDue: &nextDue)
                    continue
                case let .unavailable(exitCode, message):
                    items.append(failed(lane.id, exitCode: exitCode, message: message, errorCode: exitCode == ProcessExitCode.network ? "NETWORK" : "VALIDATION"))
                    await schedule(lane, clock: clock, nextDue: &nextDue)
                    continue
                case .ready:
                    break
                }
            }
            let context = SyncRoundContext(round: round, accountRead: read, progress: progress, claim: claim,
                                           isCancelled: { cancellation.isCancelled() }, stillCurrent: { await account() == read })
            progress.emit(OperationProgress(phase: "lane", message: "开始 \(lane.id)"))
            let produced = await lane.run(context)
            progress.emit(OperationProgress(phase: "lane", message: "结束 \(lane.id)"))
            if produced.isEmpty {
                items.append(skipped(lane.id, "没有需要同步的项目。"))
            } else {
                items.append(contentsOf: produced.map(redacted))
            }
            await schedule(lane, clock: clock, nextDue: &nextDue)
            let still = await context.stillCurrent()
            if cancellation.isCancelled() || !still || produced.contains(where: \.stopsLaterLanes) {
                let accountChanged = !cancellation.isCancelled() && !still
                let message = accountChanged ? "账户已变化，已停止后续写入。" : "已取消，未写入。"
                let code: Int32 = accountChanged ? 2 : 2
                let errorCode = accountChanged ? "VALIDATION" : "CANCELLED"
                if index + 1 < lanes.count {
                    items.append(contentsOf: stopItems(Array(lanes[(index + 1)...]), message: message, exitCode: code, errorCode: errorCode))
                }
                return RoundStop(items: items, stop: true, cancelled: !accountChanged, stopReason: accountChanged ? "account-changed" : "cancelled")
            }
        }
        return RoundStop(items: items, stop: false, cancelled: false, stopReason: nil)
    }

    private static func schedule(_ lane: SyncLane, clock: any SyncClock, nextDue: inout [String: Date]) async {
        let interval = max(minimumSleep, await lane.interval())
        nextDue[lane.id] = clock.now().addingTimeInterval(interval)
    }

    private static func sleepInterval(lanes: [SyncLane], nextDue: [String: Date], now: Date) async -> TimeInterval {
        var candidates: [TimeInterval] = []
        for lane in lanes {
            guard await lane.enabled() else { continue }
            guard let due = nextDue[lane.id] else {
                candidates.append(minimumSleep)
                continue
            }
            candidates.append(max(minimumSleep, due.timeIntervalSince(now)))
        }
        return candidates.min() ?? idleRecheck
    }

    private static func redacted(_ item: SyncLaneItem) -> SyncLaneItem {
        var copy = item
        copy.message = SyncText.redact(item.message)
        return copy
    }

    private static func skipped(_ lane: String, _ message: String) -> SyncLaneItem {
        SyncLaneItem(lane: lane, target: "*", status: .skipped, exitCode: 0, message: message, wrote: false)
    }

    private static func failed(_ lane: String, exitCode: Int32, message: String, errorCode: String) -> SyncLaneItem {
        SyncLaneItem(lane: lane, target: "*", status: .failed, exitCode: exitCode, message: message, wrote: false, errorCode: errorCode)
    }

    private static func stopItems(_ lanes: [SyncLane], message: String, exitCode: Int32, errorCode: String) -> [SyncLaneItem] {
        lanes.map { failed($0.id, exitCode: exitCode, message: message, errorCode: errorCode) }
    }
}

/// Counts every lane item. Watch may drop old details; these totals stay.
private struct SyncOutcomeTotals {
    var completed = 0
    var skipped = 0
    var failed = 0
    var pending = 0
    var wrote = 0
    private var seen = 0
    private var blockingExit: Int32 = 0
    private var hasBlocking = false
    var blockingErrorCode: String?
    var blockingMessage: String?

    mutating func add(_ items: [SyncLaneItem]) {
        for item in items {
            seen += 1
            if item.wrote { wrote += 1 }
            switch item.status {
            case .completed: completed += 1
            case .skipped: skipped += 1
            case .failed:
                failed += 1
                note(item)
            case .pending:
                pending += 1
                note(item)
            }
        }
    }

    private mutating func note(_ item: SyncLaneItem) {
        let normalized = item.exitCode == 0 ? ProcessExitCode.validation : item.exitCode
        if hasBlocking && normalized <= blockingExit { return }
        hasBlocking = true
        blockingExit = normalized
        blockingErrorCode = item.errorCode
        blockingMessage = item.message
    }

    var succeeded: Bool { seen > 0 && !hasBlocking }
    var exitCode: Int32 {
        if succeeded { return ProcessExitCode.success }
        return hasBlocking ? blockingExit : ProcessExitCode.validation
    }
}
