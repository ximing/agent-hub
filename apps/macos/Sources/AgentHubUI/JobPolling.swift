import AgentHubContract
import Foundation

public enum JobPollingError: Error, Equatable, Sendable {
    /// Includes unknown statuses: only succeeded and failed are terminal in this client.
    case attemptsExhausted(id: String, lastStatus: String)
    case responseMismatch(expectedID: String, actualID: String)
}

@MainActor
enum JobPolling {
    static func waitForJob(
        _ api: any HubAPI,
        id: String,
        runtime: RuntimeDependencies
    ) async throws -> Job {
        for attempt in 0..<12 {
            try Task.checkCancellation()
            let job = try await api.job(id: id)
            try Task.checkCancellation()
            guard job.id.raw == id else {
                throw JobPollingError.responseMismatch(expectedID: id, actualID: job.id.raw)
            }
            if case .known(.succeeded) = job.status { return job }
            if case .known(.failed) = job.status { return job }
            // Keep the existing twelve one-second waits, including the final pending observation.
            try await runtime.sleep(.seconds(1))
            try Task.checkCancellation()
            if attempt == 11 {
                throw JobPollingError.attemptsExhausted(id: id, lastStatus: job.status.raw)
            }
        }
        preconditionFailure("The polling loop always returns or throws")
    }
}
