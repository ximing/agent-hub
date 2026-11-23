import Foundation

/// Request/response seam so tests can answer HTTP without binding a port.
/// Production calls go through `URLSessionHTTPTransport`.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionHTTPTransport: HTTPTransport, Sendable {
    public let session: URLSession

    public init(session: URLSession) {
        self.session = session
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw HubClientError.transport("response was not HTTP")
            }
            return (data, http)
        } catch let error as HubClientError {
            throw error
        } catch {
            throw HubClientError.transport(error.localizedDescription)
        }
    }
}
