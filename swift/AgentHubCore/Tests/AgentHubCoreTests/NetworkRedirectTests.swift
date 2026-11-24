@testable import AgentHubCore
import Foundation
import Network
import XCTest

final class NetworkRedirectTests: XCTestCase, @unchecked Sendable {
    func testDeadlineCancelsARealConnectionWhenNoBodyArrives() async throws {
        let disconnected = expectation(description: "peer observed explicit cancellation")
        let server = try await LoopbackHTTPServer.start { _ in .headersOnly(2) }
        defer { server.stop() }
        server.onDisconnect { disconnected.fulfill() }
        let transport = NetworkSessionFactory.makeBoundedTransport(purpose: .artifact, allowsInsecureHTTPForTesting: true)
        do {
            _ = try await transport.read(URLRequest(url: server.url("/headers")), budget: .init(maxBytes: 3, deadline: .milliseconds(80)))
            XCTFail("unfinished response")
        } catch let error as HTTPTransportError {
            XCTAssertEqual(error, .deadlineExceeded)
        }
        await fulfillment(of: [disconnected], timeout: 2)
        XCTAssertEqual(server.requests.count, 1)
    }

    func testThreeSameOriginRedirectsSucceedAndFourthCancels() async throws {
        let server = try await LoopbackHTTPServer.start { path in
            let count = Int(path.dropFirst()) ?? 0
            if count == 0 { return .ok }
            return .redirect("/\(count - 1)")
        }
        defer { server.stop() }
        let transport = NetworkSessionFactory.makeBoundedTransport(purpose: .artifact, allowsInsecureHTTPForTesting: true)
        let result = try await transport.read(URLRequest(url: server.url("/3")), budget: .init(maxBytes: 10))
        XCTAssertEqual(result.data, Data("ok".utf8))
        XCTAssertEqual(server.requests.count, 4)
        do {
            _ = try await transport.read(URLRequest(url: server.url("/4")), budget: .init(maxBytes: 10))
            XCTFail("fourth redirect must be refused")
        } catch let error as HTTPTransportError { XCTAssertEqual(error, .tooManyRedirects) }
        XCTAssertEqual(server.requests.count, 8)
    }

    func testCrossOriginDefaultRejectionNeverContactsTarget() async throws {
        let target = try await LoopbackHTTPServer.start { _ in .ok }
        defer { target.stop() }
        let source = try await LoopbackHTTPServer.start { _ in .redirect(target.url("/target").absoluteString) }
        defer { source.stop() }
        let transport = NetworkSessionFactory.makeBoundedTransport(purpose: .artifact, allowsInsecureHTTPForTesting: true)
        do {
            _ = try await transport.read(URLRequest(url: source.url("/cross")), budget: .init(maxBytes: 10))
            XCTFail("cross origin must not be followed")
        } catch let error as HTTPTransportError { XCTAssertEqual(error, .redirectRejected) }
        XCTAssertEqual(source.requests.count, 1)
        XCTAssertTrue(target.requests.isEmpty)
    }

    func testExplicitOriginAllowlistFollowsCrossOriginWithoutHubCredentials() async throws {
        let target = try await LoopbackHTTPServer.start { _ in .ok }
        defer { target.stop() }
        let source = try await LoopbackHTTPServer.start { _ in .redirect(target.url("/target").absoluteString) }
        defer { source.stop() }
        let allowed = try XCTUnwrap(HTTPOrigin(target.url("/target")))
        let transport = NetworkSessionFactory.makeHTTPTransport(policy: .init(purpose: .hubAPI, allowedRedirectOrigins: [allowed]))
        defer { transport.session.invalidateAndCancel() }
        var request = URLRequest(url: source.url("/cross"))
        request.setValue("Bearer hub-pat", forHTTPHeaderField: "Authorization")
        request.setValue("mutation-key", forHTTPHeaderField: "Idempotency-Key")
        request.setValue("cookie-secret", forHTTPHeaderField: "Cookie")
        let (body, _) = try await transport.send(request)
        XCTAssertEqual(body, Data("ok".utf8))
        XCTAssertTrue(try XCTUnwrap(source.requests.first).lowercased().contains("authorization: bearer hub-pat"))
        let received = try XCTUnwrap(target.requests.first).lowercased()
        for forbidden in ["authorization:", "cookie:", "idempotency-key:"] { XCTAssertFalse(received.contains(forbidden)) }
    }

    func testBoundedAllowlistPermitsOnlyTheExplicitOrigin() async throws {
        let target = try await LoopbackHTTPServer.start { _ in .ok }
        defer { target.stop() }
        let source = try await LoopbackHTTPServer.start { _ in .redirect(target.url("/file").absoluteString) }
        defer { source.stop() }
        let allowed = try XCTUnwrap(HTTPOrigin(target.url("/different-path")))
        let transport = NetworkSessionFactory.makeBoundedTransport(
            purpose: .artifact, allowedRedirectOrigins: [allowed], allowsInsecureHTTPForTesting: true
        )
        let response = try await transport.read(URLRequest(url: source.url("/cross")), budget: .init(maxBytes: 10))
        XCTAssertEqual(response.data, Data("ok".utf8))
        XCTAssertEqual(target.requests.count, 1)
    }

    func testSameOriginHubRedirectPreservesExplicitPAT() async throws {
        let server = try await LoopbackHTTPServer.start { path in path == "/start" ? .redirect("/end") : .ok }
        defer { server.stop() }
        let transport = NetworkSessionFactory.makeHTTPTransport()
        defer { transport.session.invalidateAndCancel() }
        var request = URLRequest(url: server.url("/start"))
        request.setValue("Bearer explicit-hub-pat", forHTTPHeaderField: "Authorization")
        let (body, _) = try await transport.send(request)
        XCTAssertEqual(body, Data("ok".utf8))
        XCTAssertEqual(server.requests.count, 2)
        XCTAssertTrue(server.requests.allSatisfy { $0.lowercased().contains("authorization: bearer explicit-hub-pat") })
    }

    func testLegacyHubTransportAlsoRejectsCrossOriginAndLimitsRedirects() async throws {
        let target = try await LoopbackHTTPServer.start { _ in .ok }
        defer { target.stop() }
        let source = try await LoopbackHTTPServer.start { path in
            path == "/cross" ? .redirect(target.url("/target").absoluteString) : .redirect("/loop")
        }
        defer { source.stop() }
        let transport = NetworkSessionFactory.makeHTTPTransport()
        defer { transport.session.invalidateAndCancel() }
        do { _ = try await transport.send(URLRequest(url: source.url("/cross"))); XCTFail("Hub cross origin") }
        catch let error as HTTPTransportError { XCTAssertEqual(error, .redirectRejected) }
        XCTAssertTrue(target.requests.isEmpty)
        do { _ = try await transport.send(URLRequest(url: source.url("/loop"))); XCTFail("Hub redirect loop") }
        catch let error as HTTPTransportError { XCTAssertEqual(error, .tooManyRedirects) }
    }

    func testHTTPSDowngradeCannotBeAllowedAndOriginsUseEffectivePort() throws {
        let https = URL(string: "https://example.test/start")!
        let http = URL(string: "http://example.test/end")!
        let policy = NetworkSessionPolicy(purpose: .artifact, allowedRedirectOrigins: [HTTPOrigin(http)!], allowsInsecureHTTPForTesting: true)
        XCTAssertThrowsError(try policy.redirect(URLRequest(url: http), from: https, count: 1)) {
            XCTAssertEqual($0 as? HTTPTransportError, .redirectRejected)
        }
        XCTAssertEqual(HTTPOrigin(https), HTTPOrigin(URL(string: "https://EXAMPLE.test:443/end")!))
        XCTAssertNotEqual(HTTPOrigin(https), HTTPOrigin(URL(string: "https://example.test:8443/end")!))
        _ = try policy.redirect(URLRequest(url: URL(string: "https://example.test:443/end")!), from: https, count: 3)
    }

    func testHTTPForExternalRequestsRequiresExplicitTestConfiguration() async throws {
        let server = try await LoopbackHTTPServer.start { _ in .ok }
        defer { server.stop() }
        let production = NetworkSessionFactory.makeBoundedTransport(purpose: .artifact)
        do {
            _ = try await production.read(URLRequest(url: server.url("/file")), budget: .init(maxBytes: 10))
            XCTFail("external production HTTP")
        } catch let error as HTTPTransportError { XCTAssertEqual(error, .disallowedURL) }
        XCTAssertTrue(server.requests.isEmpty)
        let testOnly = NetworkSessionFactory.makeBoundedTransport(purpose: .artifact, allowsInsecureHTTPForTesting: true)
        let response = try await testOnly.read(URLRequest(url: server.url("/file")), budget: .init(maxBytes: 10))
        XCTAssertEqual(response.receivedBytes, 2)
    }
}

/// A loopback-only isolated HTTP server exercises URLSession's actual redirect callbacks.
private final class LoopbackHTTPServer: @unchecked Sendable {
    enum Reply: Sendable { case ok, redirect(String), headersOnly(Int) }
    private let listener: NWListener
    private let queue = DispatchQueue(label: "rr03.loopback-http")
    private let lock = NSLock()
    private var recorded: [String] = []
    private var connections: [NWConnection] = []
    private var ready = false
    private var disconnectHandler: (@Sendable () -> Void)?
    private let handler: @Sendable (String) -> Reply
    var requests: [String] { lock.withLock { recorded } }
    func onDisconnect(_ handler: @escaping @Sendable () -> Void) { lock.withLock { disconnectHandler = handler } }

    private init(handler: @escaping @Sendable (String) -> Reply) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters, on: .any)
        self.handler = handler
    }

    static func start(handler: @escaping @Sendable (String) -> Reply) async throws -> LoopbackHTTPServer {
        let server = try LoopbackHTTPServer(handler: handler)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            server.listener.stateUpdateHandler = { state in
                server.lock.withLock {
                    guard !server.ready else { return }
                    switch state {
                    case .ready: server.ready = true; continuation.resume()
                    case .failed(let error): server.ready = true; continuation.resume(throwing: error)
                    default: break
                    }
                }
            }
            server.listener.newConnectionHandler = { [weak server] connection in server?.accept(connection) }
            server.listener.start(queue: server.queue)
        }
        return server
    }

    func url(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)\(path)")! }

    func stop() {
        listener.stateUpdateHandler = nil
        listener.newConnectionHandler = nil
        listener.cancel()
        let connections = lock.withLock { let result = self.connections; self.connections = []; return result }
        for connection in connections { connection.cancel() }
    }

    private func accept(_ connection: NWConnection) {
        lock.withLock { connections.append(connection) }
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
            guard let self else { connection.cancel(); return }
            var buffer = buffer
            if let data { buffer.append(data) }
            guard buffer.count <= 65_536 else { connection.cancel(); return }
            let request = String(decoding: buffer, as: UTF8.self)
            guard request.contains("\r\n\r\n") else {
                if complete || error != nil { connection.cancel() }
                else { self.receive(connection, buffer: buffer) }
                return
            }
            self.lock.withLock { self.recorded.append(request) }
            let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            let response: String
            let holdsConnection: Bool
            switch self.handler(path) {
            case .ok:
                response = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"
                holdsConnection = false
            case .redirect(let location):
                response = "HTTP/1.1 302 Found\r\nLocation: \(location)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                holdsConnection = false
            case .headersOnly(let length):
                response = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: \(length)\r\n\r\n"
                holdsConnection = true
            }
            connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] _ in
                guard holdsConnection else { connection.cancel(); return }
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self] _, _, complete, error in
                    if let self, complete || error != nil { self.lock.withLock { self.disconnectHandler }?() }
                    connection.cancel()
                }
            })
        }
    }
}
