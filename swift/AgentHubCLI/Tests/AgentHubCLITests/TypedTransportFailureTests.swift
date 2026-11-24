@testable import AgentHubCLICore
import AgentHubCore
import FileBackend
import Foundation
import XCTest

final class TypedTransportFailureTests: XCTestCase, @unchecked Sendable {
    func testTypedFailuresUseExplicitExistingCategoriesAndSafeMessages() throws {
        let network: [any Error] = [
            CancellationError(), URLError(.cancelled), URLError(.timedOut),
            HTTPTransportError.network(.cannotConnectToHost), HTTPTransportError.network(.cancelled),
            HTTPTransportError.deadlineExceeded, HTTPTransportError.nonHTTPResponse,
            HTTPTransportError.redirectRejected, HTTPTransportError.tooManyRedirects
        ]
        for error in network {
            let failure = try XCTUnwrap(mapTransportFailure(error))
            XCTAssertEqual(failure.exitCode, 6)
            XCTAssertEqual(failure.errorCode, "NETWORK")
            XCTAssertTrue(failure.message.contains("server outcome is unknown"))
            XCTAssertEqual(failure.details, .null)
        }
        let validation: [HTTPTransportError] = [
            .invalidBudget, .declaredBodyTooLarge(limit: 1, declaredBytes: 999),
            .bodyTooLarge(limit: 1, receivedBytes: 2), .disallowedURL
        ]
        for error in validation {
            let failure = try XCTUnwrap(mapTransportFailure(error))
            XCTAssertEqual(failure.exitCode, 2)
            XCTAssertEqual(failure.errorCode, "VALIDATION")
        }
        let raw = URLError(.cannotConnectToHost, userInfo: [NSURLErrorFailingURLStringErrorKey: "https://fake.test/?token=ghp_fake_fixture"])
        XCTAssertFalse(try XCTUnwrap(mapTransportFailure(raw)).message.contains("https://"))
        XCTAssertNil(mapTransportFailure(UnknownNontransportError()))
        XCTAssertNil(mapTransportFailure(HubClientError.decoding("fake-body")))
        XCTAssertNil(mapTransportFailure(FileBackendError(code: .io, message: "/Users/fixture/private")))
    }

    func testRealReadAndWriteTypedNetworkAndCancellationKeepMachineContractWithoutRetry() async throws {
        for code: URLError.Code in [.cannotConnectToHost, .cancelled] {
            for write in [false, true] {
                let script = TypedFailureScript(code: code)
                let host = script.install()
                defer { script.uninstall(host) }
                let session = HubAPIClient.ephemeralSession(protocolClasses: [TypedFailureProtocol.self])
                defer { session.invalidateAndCancel() }
                let sink = TypedFailureCapture()
                let requestId = write ? "req_typed-write" : "req_typed-read"
                var arguments = ["--json", "--request-id=\(requestId)", "--base-url=https://\(host)", "--token=ghp_fake_fixture"]
                arguments += write
                    ? ["assets", "create", "--kind=prompt", "--slug=ah-fixture", "--title=fake-body"]
                    : ["assets", "search"]
                let result = await AgentHubCLI.run(arguments: arguments, environment: [:], session: session, diagnostics: sink)
                XCTAssertEqual(result.code, 6)
                XCTAssertEqual(result.stderr, "")
                let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
                XCTAssertEqual(Set(envelope.keys), ["ok", "data", "error", "requestId"])
                XCTAssertEqual(envelope["ok"] as? Bool, false)
                XCTAssertTrue(envelope["data"] is NSNull)
                XCTAssertEqual(envelope["requestId"] as? String, requestId)
                let error = try XCTUnwrap(envelope["error"] as? [String: Any])
                XCTAssertEqual(error["code"] as? String, "NETWORK")
                XCTAssertTrue(try XCTUnwrap(error["message"] as? String).contains("server outcome is unknown"))
                XCTAssertTrue(error["details"] is NSNull)
                XCTAssertEqual(script.methods, [write ? "POST" : "GET"])
                XCTAssertEqual(sink.events.map(\.phase), [.started, code == .cancelled ? .canceled : .failed])
                XCTAssertEqual(sink.events.last?.requestId.rawValue, requestId)
                XCTAssertEqual(sink.events.last?.errorCode, code == .cancelled ? .canceled : .network)
                for text in [result.stdout, String(describing: sink.events)] {
                    for secret in [host, "ghp_fake_fixture", "fake-body", "/Users/fixture", "https://"] {
                        XCTAssertFalse(text.contains(secret))
                    }
                }
            }
        }
    }
}

private struct UnknownNontransportError: Error { }

private final class TypedFailureCapture: DiagnosticSink, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [DiagnosticEvent] = []
    var events: [DiagnosticEvent] { lock.withLock { storage } }
    func record(_ event: DiagnosticEvent) { lock.withLock { storage.append(event) } }
}

private final class TypedFailureScript: @unchecked Sendable {
    let code: URLError.Code
    private let lock = NSLock()
    private var recordedMethods: [String] = []
    var methods: [String] { lock.withLock { recordedMethods } }
    init(code: URLError.Code) { self.code = code }
    func record(_ request: URLRequest) { lock.withLock { recordedMethods.append(request.httpMethod ?? "") } }
    func install() -> String {
        let host = UUID().uuidString.lowercased() + ".typed.test"
        TypedFailureProtocol.registry.lock.withLock { TypedFailureProtocol.registry.scripts[host] = self }
        return host
    }
    func uninstall(_ host: String) { _ = TypedFailureProtocol.registry.lock.withLock { TypedFailureProtocol.registry.scripts.removeValue(forKey: host) } }
}

private final class TypedFailureProtocol: URLProtocol, @unchecked Sendable {
    final class Registry: @unchecked Sendable {
        let lock = NSLock()
        var scripts: [String: TypedFailureScript] = [:]
    }
    static let registry = Registry()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let host = request.url?.host, let script = Self.registry.lock.withLock({ Self.registry.scripts[host] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable)); return
        }
        script.record(request)
        client?.urlProtocol(self, didFailWithError: URLError(script.code, userInfo: [
            NSURLErrorFailingURLStringErrorKey: "https://fake.test/?token=ghp_fake_fixture",
            NSLocalizedDescriptionKey: "/Users/fixture/private fake-body"
        ]))
    }
    override func stopLoading() { }
}
