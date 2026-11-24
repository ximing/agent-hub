import Foundation

/// Request/response seam so tests can answer HTTP without binding a port.
/// Production calls go through `URLSessionHTTPTransport`.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionHTTPTransport: HTTPTransport, Sendable {
    public let session: URLSession
    public let policy: NetworkSessionPolicy
    private let diagnostics: any DiagnosticSink

    public init(
        session: URLSession, policy: NetworkSessionPolicy = .init(purpose: .hubAPI),
        diagnostics: any DiagnosticSink = OSLogDiagnosticSink()
    ) {
        self.session = session
        self.policy = policy
        self.diagnostics = diagnostics
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let start = ContinuousClock.now
        do {
            let (data, response) = try await sendRequest(request)
            diagnostics.record(DiagnosticEvent(
                category: policy.purpose.diagnosticCategory, action: .httpRequest,
                phase: response.statusCode >= 400 ? .failed : .succeeded,
                errorCode: response.statusCode >= 400 ? .httpStatus : nil,
                httpStatus: response.statusCode,
                elapsedMilliseconds: DiagnosticEvent.elapsedMilliseconds(since: start), byteCount: data.count,
                requestId: request.value(forHTTPHeaderField: "X-Request-ID")
            ))
            return (data, response)
        } catch {
            let code = DiagnosticErrorCode.classify(error)
            diagnostics.record(DiagnosticEvent(
                category: policy.purpose.diagnosticCategory, action: .httpRequest,
                phase: code == .canceled ? .canceled : .failed, errorCode: code,
                elapsedMilliseconds: DiagnosticEvent.elapsedMilliseconds(since: start),
                requestId: request.value(forHTTPHeaderField: "X-Request-ID")
            ))
            throw error
        }
    }

    private func sendRequest(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let prepared = try policy.prepare(request)
        let delegate = HTTPRequestDelegate(policy: policy, request: prepared)
        do {
            let (data, response) = try await session.data(for: prepared, delegate: delegate)
            if let rejection = delegate.redirectError { throw rejection }
            guard let http = response as? HTTPURLResponse else {
                throw HubClientError.transport("response was not HTTP")
            }
            return (data, http)
        } catch {
            if let rejection = delegate.redirectError { throw rejection }
            if let network = error as? URLError, network.code != .cancelled {
                // Retain a safe reason code without retaining request URLs or credential userInfo.
                throw HTTPTransportError.network(network.code)
            }
            // CancellationError and URLError.cancelled pass through verbatim.
            throw error
        }
    }
}
