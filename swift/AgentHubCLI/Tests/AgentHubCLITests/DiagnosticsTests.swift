import AgentHubCLICore
import AgentHubCore
import Foundation
import XCTest

final class CLIDiagnosticsTests: XCTestCase, @unchecked Sendable {
    func testHelpAndEmptyArgumentsPreserveOutputAndRecordSafeTerminal() async {
        for arguments in [["--help"], []] {
            let sink = CLIDiagnosticCapture()
            let expected = await AgentHubCLI.run(arguments: arguments, environment: [:])
            let result = await AgentHubCLI.run(arguments: arguments, environment: ["AGENT_HUB_PASSWORD": "fake-password"], diagnostics: sink)
            XCTAssertEqual(result, expected)
            XCTAssertEqual(result.stderr, "")
            XCTAssertEqual(sink.events.map(\.phase), [.started, arguments.isEmpty ? .refused : .succeeded])
            XCTAssertTrue(sink.events.allSatisfy { $0.category == .cli && $0.action == .command })
            XCTAssertNotNil(sink.events.last?.elapsedMilliseconds)
            assertNoSecrets(sink.events)
        }
    }

    func testJSONSuccessMatchesSystemSinkAndDoesNotAddEnvelopeFields() async throws {
        let session = session()
        defer { session.invalidateAndCancel() }
        let arguments = ["assets", "search", "--json", "--request-id=req_cli-safe", "--base-url=https://success.test", "--token=ghp_fake_fixture"]
        let sink = CLIDiagnosticCapture()
        let expected = await AgentHubCLI.run(arguments: arguments, environment: [:], session: session)
        let result = await AgentHubCLI.run(arguments: arguments, environment: [:], session: session, diagnostics: sink)
        XCTAssertEqual(result, expected)
        XCTAssertEqual(result.code, 0)
        XCTAssertEqual(result.stderr, "")
        let envelope = try object(result)
        XCTAssertEqual(Set(envelope.keys), ["ok", "data", "error", "requestId"])
        XCTAssertEqual(envelope["ok"] as? Bool, true)
        XCTAssertEqual(envelope["requestId"] as? String, "req_cli-safe")
        XCTAssertEqual(sink.events.map(\.phase), [.started, .succeeded])
        XCTAssertEqual(sink.events.last?.requestId.rawValue, "req_cli-safe")
        XCTAssertNil(sink.events.last?.errorCode)
        assertNoSecrets(sink.events)
    }

    func testUnknownServerErrorStaysInEnvelopeButIsUnknownInDiagnostics() async throws {
        let session = session()
        defer { session.invalidateAndCancel() }
        let unsafeId = "https://fake.test/private?token=ghp_fake_fixture"
        let arguments = ["assets", "search", "--json", "--request-id=\(unsafeId)", "--base-url=https://failure.test", "--token=ghp_fake_fixture"]
        let sink = CLIDiagnosticCapture()
        let expected = await AgentHubCLI.run(arguments: arguments, environment: [:], session: session)
        let result = await AgentHubCLI.run(arguments: arguments, environment: [:], session: session, diagnostics: sink)
        XCTAssertEqual(result, expected)
        XCTAssertEqual(result.code, 6)
        XCTAssertEqual(result.stderr, "")
        let envelope = try object(result)
        let error = try XCTUnwrap(envelope["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? String, "https://fake.test/error?token=ghp_fake_fixture")
        XCTAssertEqual(envelope["requestId"] as? String, unsafeId)
        XCTAssertEqual(sink.events.map(\.phase), [.started, .failed])
        XCTAssertEqual(sink.events.last?.errorCode, .unknown)
        XCTAssertEqual(sink.events.last?.requestId.rawValue, "rejected")
        assertNoSecrets(sink.events)
    }

    func testUnsafeFallbackIDCannotEnterSyntaxFailureDiagnostic() async throws {
        for unsafeId in ["/Users/fixture/private", "req_" + String(repeating: "x", count: 80), "ghp_fake_fixture", "req_bad\nline"] {
            let sink = CLIDiagnosticCapture()
            let result = await AgentHubCLI.run(arguments: ["--json", "--unknown=1"], environment: ["AGENT_HUB_REQUEST_ID": unsafeId], diagnostics: sink)
            XCTAssertEqual(result.code, 2)
            XCTAssertEqual(result.stderr, "")
            XCTAssertEqual(try object(result)["ok"] as? Bool, false)
            XCTAssertEqual(sink.events.map(\.phase), [.started, .failed])
            XCTAssertEqual(sink.events.last?.errorCode, .server(.VALIDATION))
            XCTAssertEqual(sink.events.last?.requestId.rawValue, "rejected")
            assertNoSecrets(sink.events)
        }
    }

    func testCanceledCommandRecordsCanceledWithoutChangingCLIResult() async throws {
        let session = session()
        defer { session.invalidateAndCancel() }
        let arguments = ["assets", "search", "--json", "--request-id=req_canceled", "--base-url=https://canceled.test", "--token=ghp_fake_fixture"]
        let sink = CLIDiagnosticCapture()
        let expected = await AgentHubCLI.run(arguments: arguments, environment: [:], session: session)
        let result = await AgentHubCLI.run(arguments: arguments, environment: [:], session: session, diagnostics: sink)
        XCTAssertEqual(result, expected)
        XCTAssertEqual(sink.events.map(\.phase), [.started, .canceled])
        XCTAssertEqual(sink.events.last?.errorCode, .canceled)
        XCTAssertEqual(sink.events.last?.requestId.rawValue, "req_canceled")
        assertNoSecrets(sink.events)
    }

    func testConcurrentCommandsKeepCapturedSinksIndependent() async throws {
        let session = session()
        defer { session.invalidateAndCancel() }
        let first = CLIDiagnosticCapture()
        let second = CLIDiagnosticCapture()
        async let a = AgentHubCLI.run(arguments: ["assets", "search", "--json", "--request-id=req_first", "--base-url=https://success.test", "--token=ghp_fake_fixture"], environment: [:], session: session, diagnostics: first)
        async let b = AgentHubCLI.run(arguments: ["assets", "search", "--json", "--request-id=req_second", "--base-url=https://failure.test", "--token=ghp_fake_fixture"], environment: [:], session: session, diagnostics: second)
        let results = await (a, b)
        XCTAssertEqual(results.0.code, 0)
        XCTAssertEqual(results.1.code, 6)
        XCTAssertEqual(first.events.map(\.phase), [.started, .succeeded])
        XCTAssertEqual(second.events.map(\.phase), [.started, .failed])
        XCTAssertEqual(first.events.last?.requestId.rawValue, "req_first")
        XCTAssertEqual(second.events.last?.requestId.rawValue, "req_second")
    }

    func testExecutableSystemLoggingLeavesMachineStdoutAndStderrClean() throws {
        let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let binary = packageRoot.appendingPathComponent(".build/debug/agent-hub")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: binary.path))
        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = binary
        process.arguments = ["--json", "--unknown=fixture"]
        process.environment = [:]
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        process.waitUntilExit()
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        let errors = stderr.fileHandleForReading.readDataToEndOfFile()
        XCTAssertEqual(process.terminationStatus, 2)
        XCTAssertTrue(errors.isEmpty)
        let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: output) as? [String: Any])
        XCTAssertEqual(Set(envelope.keys), ["ok", "data", "error", "requestId"])
        XCTAssertEqual(envelope["ok"] as? Bool, false)
    }

    private func object(_ result: CLIResult) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
    }

    private func assertNoSecrets(_ events: [DiagnosticEvent]) {
        let text = String(describing: events)
        for secret in ["ghp_fake_fixture", "fake-password", "https://", "/Users/fixture", "fake-body"] {
            XCTAssertFalse(text.contains(secret))
        }
    }

    private func session() -> URLSession { HubAPIClient.ephemeralSession(protocolClasses: [CLIDiagnosticHTTPProtocol.self]) }
}

private final class CLIDiagnosticCapture: DiagnosticSink, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [DiagnosticEvent] = []
    var events: [DiagnosticEvent] { lock.withLock { storage } }
    func record(_ event: DiagnosticEvent) { lock.withLock { storage.append(event) } }
}

/// Stateless fixture routing by fake host; no global logger or mutable response queue.
private final class CLIDiagnosticHTTPProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        if url.host == "canceled.test" {
            client?.urlProtocol(self, didFailWithError: URLError(.cancelled)); return
        }
        let success = url.host == "success.test"
        let data = Data((success
            ? #"{"items":[],"nextCursor":null}"#
            : #"{"error":{"code":"https://fake.test/error?token=ghp_fake_fixture","message":"fake-body /Users/fixture/private","details":null}}"#).utf8)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: success ? 200 : 503, httpVersion: "HTTP/1.1", headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}
