import AgentHubContract
import Foundation

public struct JobView: Codable, Equatable, Sendable {
    public var id: String
    public var status: String
    public var type: String
    public var terminal: Bool
    public var succeeded: Bool
    public var payloadOmitted: Bool
    public var attempts: Int
    public var lastError: String?

    public init(id: String, status: String, type: String, terminal: Bool, succeeded: Bool, payloadOmitted: Bool, attempts: Int, lastError: String?) {
        self.id = id
        self.status = status
        self.type = type
        self.terminal = terminal
        self.succeeded = succeeded
        self.payloadOmitted = payloadOmitted
        self.attempts = attempts
        self.lastError = lastError
    }
}

public enum JobWatchError: Error, Equatable, Sendable {
    case mismatch(expected: String, actual: String)
    case timeout(JobView)
    case failed(JobView)
}

public enum JobObservation {
    /// Only the known terminal statuses end a wait. Unknown raw values stay unknown.
    public static func isTerminal(_ status: String) -> Bool {
        status == "succeeded" || status == "failed"
    }

    public static func view(job: Job, expectedID: String) throws -> JobView {
        guard job.id.raw == expectedID else {
            throw JobWatchError.mismatch(expected: expectedID, actual: job.id.raw)
        }
        let status = job.status.raw
        return JobView(id: job.id.raw, status: status, type: job.type.raw, terminal: isTerminal(status),
                       succeeded: status == "succeeded", payloadOmitted: true, attempts: job.attempts,
                       lastError: job.lastError.map(SyncText.redact))
    }

    public static func wait(expectedID: String, timeout: TimeInterval, clock: any SyncClock,
                            fetch: @Sendable () async throws -> Job) async throws -> JobView {
        let deadline = clock.now().addingTimeInterval(timeout)
        while true {
            let view = try view(job: try await fetch(), expectedID: expectedID)
            if view.status == "succeeded" { return view }
            if view.status == "failed" { throw JobWatchError.failed(view) }
            if clock.now() >= deadline { throw JobWatchError.timeout(view) }
            let remaining = deadline.timeIntervalSince(clock.now())
            try await clock.sleep(seconds: min(1, max(0, remaining)))
        }
    }
}
