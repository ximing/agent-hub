import AgentHubContract
import AgentHubCore
import Foundation

public enum ActivityOutcome: String, Equatable, Sendable {
    case info
    case succeeded
    case failed
}

/// An in-memory event created by this Mac. It is not a server-side job history.
public struct ActivityEvent: Identifiable, Equatable, Sendable {
    public let id: String
    public let date: Date
    public let action: String
    public let summary: String
    public let resourceID: String?
    public let outcome: ActivityOutcome
    public let failure: PresentedFailure?

    public init(
        id: String = UUID().uuidString,
        date: Date = Date(),
        action: String,
        summary: String,
        resourceID: String? = nil,
        outcome: ActivityOutcome,
        failure: PresentedFailure? = nil
    ) {
        self.id = id
        self.date = date
        self.action = action
        self.summary = summary
        self.resourceID = resourceID
        self.outcome = outcome
        self.failure = failure
    }
}

@MainActor
@Observable
public final class ActivityModel {
    public private(set) var events: [ActivityEvent] = []
    public private(set) var lookedUpJobs: [String: Job] = [:]
    public private(set) var pendingJobIDs: Set<String> = []
    public private(set) var failure: PresentedFailure?
    public private(set) var jobFailures: [String: PresentedFailure] = [:]

    private let session: SessionModel
    private var jobRequests: [String: Int] = [:]
    private var reads: [String: ReadTaskSlot] = [:]
    private var focusedJobID: String?

    public init(session: SessionModel) {
        self.session = session
    }

    public var isLookingUpJob: Bool { !pendingJobIDs.isEmpty }

    /// Jobs appear here only after an explicit individual `GET /jobs/{id}` succeeds.
    public var jobs: [Job] {
        lookedUpJobs.values.sorted { $0.createdAt.raw > $1.createdAt.raw }
    }

    public func record(
        action: String,
        summary: String,
        resourceID: String? = nil,
        outcome: ActivityOutcome = .info,
        failure: PresentedFailure? = nil
    ) {
        events.append(
            ActivityEvent(
                id: session.runtime.makeUUID().uuidString,
                date: session.runtime.now(),
                action: action,
                summary: summary,
                resourceID: resourceID,
                outcome: outcome,
                failure: failure
            )
        )
    }

    @discardableResult
    public func lookupJob(id: String) async -> Job? {
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else {
            let presented = PresentedFailure(code: "INVALID_REQUEST", message: "Job ID 不能为空。", status: nil)
            failure = presented
            record(action: "job.lookup", summary: "未查询：Job ID 为空。", outcome: .failed, failure: presented)
            return nil
        }
        guard let api = session.api else {
            let presented = PresentedFailure(code: "MISSING_CREDENTIAL", message: "未登录。", status: nil)
            failure = presented
            record(action: "job.lookup", summary: "未查询：尚未登录。", resourceID: id, outcome: .failed, failure: presented)
            return nil
        }

        let request = (jobRequests[id] ?? 0) + 1
        jobRequests[id] = request
        let slot = reads[id] ?? ReadTaskSlot()
        reads[id] = slot
        let read = slot.start { try await api.job(id: id) }
        focusedJobID = id
        jobFailures[id] = nil
        pendingJobIDs.insert(id)
        failure = nil
        defer {
            slot.finish(read.id)
            if jobRequests[id] == request {
                pendingJobIDs.remove(id)
            }
        }
        do {
            let job = try await read.value { [weak self] in
                guard let self, self.jobRequests[id] == request, slot.isCurrent(read.id) else { return }
                self.cancelReads(id: id)
            }
            guard jobRequests[id] == request else { return nil }
            guard job.id.raw == id else {
                throw HubClientError.decoding("job response id does not match the request")
            }
            lookedUpJobs[id] = job
            record(
                action: "job.lookup",
                summary: "已读取单个 Job：\(job.status.raw)。",
                resourceID: id,
                outcome: .succeeded
            )
            return job
        } catch {
            guard jobRequests[id] == request else { return nil }
            guard let presented = HubFailureMap.presentRead(error) else { return nil }
            jobFailures[id] = presented
            if focusedJobID == id { failure = presented }
            record(
                action: "job.lookup",
                summary: "单个 Job 查询失败。",
                resourceID: id,
                outcome: .failed,
                failure: presented
            )
            return nil
        }
    }

    public func cancelReads(id: String? = nil) {
        let ids = id.map { [$0] } ?? Array(reads.keys)
        for id in ids {
            jobRequests[id, default: 0] += 1
            reads[id]?.cancel()
            pendingJobIDs.remove(id)
        }
    }
}
