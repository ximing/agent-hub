import AgentHubContract
import AgentHubCore
import FileBackend
import Foundation
import XCTest

final class DiagnosticsTests: XCTestCase, @unchecked Sendable {
    func testEventRejectsUnsafeIDsAndInvalidMeasurementsBeforeSink() {
        let unsafe = [
            "req_" + String(repeating: "a", count: 61), "https://fake.test/file?token=fake",
            "/Users/fixture/private.txt", "C:\\fixture\\private.txt", "req_bad\nline", "req_bad\0end",
            "req_bad\tline", "req_雪", "req_%0a", "ghp_fake_fixture", "github_pat_fake_fixture",
            "pat-fixture", "req_PATfixture", "req_ghp_fixture", "req_token_fixture", "req_", ""
        ]
        let sink = CapturedDiagnostics()
        for value in unsafe {
            sink.record(DiagnosticEvent(
                category: .ui, action: .modelRead, phase: .failed, errorCode: .serverCode(value),
                httpStatus: 999, elapsedMilliseconds: .infinity, byteCount: -1,
                requestId: value, attemptId: value
            ))
        }
        XCTAssertEqual(sink.events.count, unsafe.count)
        for event in sink.events {
            XCTAssertEqual(event.requestId.rawValue, "rejected")
            XCTAssertEqual(event.requestId.disposition, .rejected)
            XCTAssertEqual(event.attemptId, event.requestId)
            XCTAssertEqual(event.errorCode, .unknown)
            XCTAssertNil(event.httpStatus)
            XCTAssertNil(event.elapsedMilliseconds)
            XCTAssertNil(event.byteCount)
        }
        for elapsed in [-1.0, Double.nan] {
            XCTAssertNil(DiagnosticEvent(category: .api, action: .httpRequest, phase: .failed,
                                         elapsedMilliseconds: elapsed).elapsedMilliseconds)
        }
        let id = "req_" + String(repeating: "a", count: 60)
        XCTAssertEqual(DiagnosticCorrelationID(id).rawValue, id)
        XCTAssertEqual(DiagnosticCorrelationID(UUID().uuidString).disposition, .accepted)
        XCTAssertEqual(DiagnosticCorrelationID("attempt-1").disposition, .accepted)
        XCTAssertEqual(DiagnosticCorrelationID(nil).disposition, .absent)
        XCTAssertEqual(DiagnosticCorrelationID(nil).rawValue, "absent")
        XCTAssertEqual(Set(DiagnosticCategory.allCases.map(\.rawValue)), ["api", "import", "deploy", "recovery", "ui", "cli"])
    }

    func testErrorClassificationNeverReadsDescriptionsOrUnknownWireText() {
        XCTAssertEqual(DiagnosticErrorCode.classify(UnprintableError()), .unknown)
        for raw in ["NEW_CODE", "ghp_fake_fixture", "/Users/fixture/private", "https://fake.test/?token=fake", "bad\ncode", String(repeating: "x", count: 1_000)] {
            let server = HubServerError(status: 503, code: raw, message: "fake-password", details: .string("fake body"))
            XCTAssertEqual(DiagnosticErrorCode.classify(HubClientError.http(server)), .unknown)
            XCTAssertEqual(server.codePreserved.raw, raw)
        }
        XCTAssertEqual(DiagnosticErrorCode.serverCode("STALE_PLAN"), .server(.STALE_PLAN))
        XCTAssertEqual(DiagnosticErrorCode.classify(HubClientError.transport("https://fake.test/private")), .network)
        XCTAssertEqual(DiagnosticErrorCode.classify(HubClientError.decoding("fake body")), .decoding)
        XCTAssertEqual(DiagnosticErrorCode.classify(URLError(.timedOut, userInfo: [NSURLErrorFailingURLStringErrorKey: "https://fake.test/?token=fake"])), .timedOut)
        XCTAssertEqual(DiagnosticErrorCode.classify(CancellationError()), .canceled)
        XCTAssertEqual(DiagnosticErrorCode.classify(FileBackendError(code: .io, message: "/Users/fixture/private")), .io)
    }

    func testDataTransportRecordsOnlyAllowlistedResponseFields() async throws {
        let script = DiagnosticHTTPScript(status: 503, chunks: [Data("fake-body-/Users/fixture/private".utf8)])
        let url = script.install()
        defer { script.uninstall(url) }
        let sink = CapturedDiagnostics()
        let session = URLSession(configuration: configuration())
        defer { session.invalidateAndCancel() }
        let transport = URLSessionHTTPTransport(session: session, diagnostics: sink)
        var request = URLRequest(url: url)
        request.setValue("Bearer ghp_fake_fixture", forHTTPHeaderField: "Authorization")
        request.setValue("https://fake.test/?token=fake", forHTTPHeaderField: "X-Request-ID")
        let (data, response) = try await transport.send(request)
        XCTAssertEqual(response.statusCode, 503)
        XCTAssertEqual(data, script.chunks[0])
        let event = try XCTUnwrap(sink.events.only)
        XCTAssertEqual(event.category, .api)
        XCTAssertEqual(event.action, .httpRequest)
        XCTAssertEqual(event.phase, .failed)
        XCTAssertEqual(event.errorCode, .httpStatus)
        XCTAssertEqual(event.httpStatus, 503)
        XCTAssertEqual(event.byteCount, data.count)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(event.elapsedMilliseconds), 0)
        XCTAssertEqual(event.requestId.rawValue, "rejected")
        assertNoFixtureSecrets(event)
    }

    func testDataTransportFailureAndCancellationRecordOneTerminal() async throws {
        for code: URLError.Code in [.timedOut, .cancelled] {
            let script = DiagnosticHTTPScript(failure: URLError(code, userInfo: [NSURLErrorFailingURLStringErrorKey: "https://fake.test/?token=fake"]))
            let url = script.install()
            defer { script.uninstall(url) }
            let sink = CapturedDiagnostics()
            let session = URLSession(configuration: configuration())
            defer { session.invalidateAndCancel() }
            do { _ = try await URLSessionHTTPTransport(session: session, diagnostics: sink).send(URLRequest(url: url)); XCTFail("expected failure") }
            catch { XCTAssertEqual(DiagnosticErrorCode.classify(error), code == .cancelled ? .canceled : .timedOut) }
            let event = try XCTUnwrap(sink.events.only)
            XCTAssertEqual(event.action, .httpRequest)
            XCTAssertEqual(event.phase, code == .cancelled ? .canceled : .failed)
            XCTAssertEqual(event.errorCode, code == .cancelled ? .canceled : .timedOut)
            XCTAssertNil(event.byteCount)
            XCTAssertNotNil(event.elapsedMilliseconds)
            assertNoFixtureSecrets(event)
        }
    }

    func testBoundedImportRecordsStatusElapsedAndActualBytes() async throws {
        let script = DiagnosticHTTPScript(status: 206, chunks: [Data("ab".utf8), Data("c".utf8)])
        let url = script.install(host: "raw.githubusercontent.com")
        defer { script.uninstall(url) }
        let sink = CapturedDiagnostics()
        let transport = bounded(sink, purpose: .gitHubRaw)
        var request = URLRequest(url: url)
        request.setValue("req_safe-1", forHTTPHeaderField: "X-Request-ID")
        let result = try await transport.read(request, budget: .init(maxBytes: 3))
        XCTAssertEqual(result.data, Data("abc".utf8))
        let event = try XCTUnwrap(sink.events.only)
        XCTAssertEqual(event.category, .import)
        XCTAssertEqual(event.action, .boundedRead)
        XCTAssertEqual(event.phase, .succeeded)
        XCTAssertEqual(event.httpStatus, 206)
        XCTAssertEqual(event.byteCount, 3)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(event.elapsedMilliseconds), 0)
        XCTAssertEqual(event.requestId.rawValue, "req_safe-1")
    }

    func testBoundedOverrunRecordsOnlyWinningFailureAndByteCount() async throws {
        let stopped = expectation(description: "underlying producer canceled")
        let script = DiagnosticHTTPScript(chunks: [Data("ab".utf8), Data("cd".utf8)], onStop: { stopped.fulfill() })
        let url = script.install()
        defer { script.uninstall(url) }
        let sink = CapturedDiagnostics()
        let transport = bounded(sink)
        do { _ = try await transport.read(URLRequest(url: url), budget: .init(maxBytes: 3)); XCTFail("overrun succeeded") }
        catch let error as HTTPTransportError { XCTAssertEqual(error, .bodyTooLarge(limit: 3, receivedBytes: 4)) }
        await fulfillment(of: [stopped], timeout: 2)
        let event = try XCTUnwrap(sink.events.only)
        XCTAssertEqual(event.category, .api)
        XCTAssertEqual(event.phase, .failed)
        XCTAssertEqual(event.errorCode, .bodyTooLarge)
        XCTAssertEqual(event.byteCount, 4)
    }

    func testBoundedActiveCancellationRecordsOneCanceledTerminal() async throws {
        let started = expectation(description: "request started")
        let stopped = expectation(description: "producer stopped")
        let script = DiagnosticHTTPScript(holds: true, onStart: { started.fulfill() }, onStop: { stopped.fulfill() })
        let url = script.install()
        defer { script.uninstall(url) }
        let sink = CapturedDiagnostics()
        let transport = bounded(sink)
        let task = Task { try await transport.read(URLRequest(url: url), budget: .init(maxBytes: 3)) }
        await fulfillment(of: [started], timeout: 2)
        task.cancel()
        do { _ = try await task.value; XCTFail("canceled request succeeded") }
        catch { XCTAssertEqual(DiagnosticErrorCode.classify(error), .canceled) }
        await fulfillment(of: [stopped], timeout: 2)
        let event = try XCTUnwrap(sink.events.only)
        XCTAssertEqual(event.action, .boundedRead)
        XCTAssertEqual(event.phase, .canceled)
        XCTAssertEqual(event.errorCode, .canceled)
        XCTAssertNotNil(event.elapsedMilliseconds)
    }

    func testBoundedEarlyCancellationDeadlineAndInvalidBudgetRecordOnce() async throws {
        for scenario in 0...2 {
            let sink = CapturedDiagnostics()
            let script = DiagnosticHTTPScript(holds: true)
            let url = script.install()
            defer { script.uninstall(url) }
            let transport = bounded(sink)
            let task = Task {
                if scenario == 0 { withUnsafeCurrentTask { $0?.cancel() } }
                return try await transport.read(URLRequest(url: url), budget: .init(
                    maxBytes: scenario == 2 ? -1 : 3, deadline: .milliseconds(20)
                ))
            }
            do { _ = try await task.value; XCTFail("expected rejection") } catch { }
            let event = try XCTUnwrap(sink.events.only)
            XCTAssertEqual(event.phase, scenario == 0 ? .canceled : .failed)
            XCTAssertEqual(event.errorCode, scenario == 0 ? .canceled : scenario == 1 ? .deadlineExceeded : .invalidBudget)
            XCTAssertNotNil(event.elapsedMilliseconds)
        }
    }

    func testBoundedRacingCancellationRecordsExactlyTheReturnedWinner() async throws {
        for iteration in 0..<24 {
            let started = expectation(description: "race request started")
            let script = DiagnosticHTTPScript(chunks: [Data("abc".utf8)], onStart: { started.fulfill() })
            let url = script.install()
            defer { script.uninstall(url) }
            let sink = CapturedDiagnostics()
            let transport = bounded(sink)
            let task = Task { try await transport.read(URLRequest(url: url), budget: .init(maxBytes: iteration.isMultiple(of: 2) ? 3 : 1)) }
            await fulfillment(of: [started], timeout: 2)
            task.cancel()
            let expectedPhase: DiagnosticPhase
            let expectedCode: DiagnosticErrorCode?
            do {
                _ = try await task.value
                expectedPhase = .succeeded; expectedCode = nil
            } catch {
                let code = DiagnosticErrorCode.classify(error)
                expectedPhase = code == .canceled ? .canceled : .failed; expectedCode = code
            }
            let event = try XCTUnwrap(sink.events.only)
            XCTAssertEqual(event.phase, expectedPhase)
            XCTAssertEqual(event.errorCode, expectedCode)
        }
    }

    func testClosedGateRecordsRefusalAndLeavesRecoveryMaterialUntouched() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let marker = directory.appendingPathComponent("fake-recovery-material")
        let bytes = Data("fake-private-body".utf8)
        try bytes.write(to: marker)
        let sink = CapturedDiagnostics()
        let core = DeploymentCore(stateDirectory: directory, diagnostics: sink)
        let result = core.apply(plan: try fixturePlan(), context: context(directory, attemptId: "attempt-1"))
        XCTAssertEqual(result.code, "PRECONDITION_FAILED")
        XCTAssertFalse(result.profileDeployable)
        XCTAssertTrue(result.filesWritten.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [marker.lastPathComponent])
        XCTAssertEqual(try Data(contentsOf: marker), bytes)
        XCTAssertEqual(sink.events.map(\.phase), [.started, .refused])
        XCTAssertTrue(sink.events.allSatisfy { $0.category == .deploy && $0.action == .apply && $0.attemptId.rawValue == "attempt-1" })
        XCTAssertEqual(sink.events.last?.errorCode, .server(.PRECONDITION_FAILED))
        XCTAssertNotNil(sink.events.last?.elapsedMilliseconds)
    }

    func testFixtureRefusalDropsMessagesAndRejectsUnsafeAttemptID() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let raw = "https://fake.test/file?token=ghp_fake_fixture"
        let sink = CapturedDiagnostics()
        let result = try await DeploymentCore(stateDirectory: directory, diagnostics: sink).applyFixture(
            plan: fixturePlan(message: raw), context: context(directory, attemptId: "/Users/fixture/private"), payloads: []
        )
        XCTAssertEqual(result.code, "CROSS_READER_SEMANTIC_GAP")
        XCTAssertTrue(result.message.contains(raw))
        XCTAssertEqual(result.status, "refused")
        XCTAssertEqual(sink.events.map(\.phase), [.started, .refused])
        XCTAssertEqual(sink.events.last?.errorCode, .server(.CROSS_READER_SEMANTIC_GAP))
        XCTAssertEqual(sink.events.last?.attemptId.rawValue, "rejected")
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        sink.events.forEach(assertNoFixtureSecrets)
    }

    func testExplicitRecoveryRecordsResultWithoutLoggingPathsOrBody() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let layout = DiscoveryLayout(projectRoot: directory.appendingPathComponent("project"), homeRoot: directory.appendingPathComponent("home"))
        let rootURL = layout.anchorDirectory(for: .claudeProjectCommands)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let root = try AnchoredRoot.open(url: rootURL)
        let old = Data("fake-old-body".utf8)
        let next = Data("fake-new-body".utf8)
        let identity = try root.createFile(relativePath: "fixture.md", bytes: old)
        let attempt = try root.stageReplace(relativePath: "fixture.md", newBytes: next, expected: ExpectedFile(sha256: FileDigest.sha256(old), identity: identity))
        _ = try root.commitReplace(attempt.id, stopAfter: .preserved)
        let sink = CapturedDiagnostics()
        let actions = try await DeploymentCore(stateDirectory: directory.appendingPathComponent("state"), diagnostics: sink)
            .recover(layout: layout, logicalRoot: .claudeProjectCommands)
        XCTAssertEqual(actions.count, 1)
        XCTAssertEqual(try root.read(relativePath: "fixture.md"), next)
        XCTAssertEqual(sink.events.map(\.phase), [.started, .succeeded])
        XCTAssertTrue(sink.events.allSatisfy { $0.category == .recovery && $0.action == .recover })
        XCTAssertEqual(sink.events.last?.attemptId.rawValue, attempt.id)
        XCTAssertNotNil(sink.events.last?.elapsedMilliseconds)
        sink.events.forEach(assertNoFixtureSecrets)
    }

    private func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DiagnosticHTTPProtocol.self]
        return configuration
    }

    private func bounded(_ sink: CapturedDiagnostics, purpose: NetworkPurpose = .artifact) -> URLSessionBoundedHTTPTransport {
        URLSessionBoundedHTTPTransport(policy: .init(purpose: purpose), protocolClasses: [DiagnosticHTTPProtocol.self], diagnostics: sink)
    }

    private func assertNoFixtureSecrets(_ event: DiagnosticEvent) {
        let text = String(describing: event)
        for secret in ["ghp_fake", "fake-body", "fake-password", "/Users/fixture", "https://", "private.txt"] {
            XCTAssertFalse(text.contains(secret))
        }
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rr08-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func context(_ directory: URL, attemptId: String) -> DeploymentContext {
        DeploymentContext(layout: DiscoveryLayout(projectRoot: directory.appendingPathComponent("project"), homeRoot: directory.appendingPathComponent("home")),
                          begin: .accepted(attemptId: attemptId, startBefore: .distantFuture), now: Date())
    }

    private func fixturePlan(message: String? = nil) throws -> DeploymentPlan {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("tests/fixtures/contract/deployment-plan.json")
        let wrapper = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var value = try XCTUnwrap(wrapper["value"] as? [String: Any])
        if let message {
            var items = try XCTUnwrap(value["diagnostics"] as? [[String: Any]])
            items[0]["message"] = message
            value["diagnostics"] = items
        }
        return try JSONDecoder().decode(DeploymentPlan.self, from: JSONSerialization.data(withJSONObject: value))
    }
}

private struct UnprintableError: Error, CustomStringConvertible {
    var description: String { fatalError("diagnostics must not describe arbitrary errors") }
}

private final class CapturedDiagnostics: DiagnosticSink, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [DiagnosticEvent] = []
    var events: [DiagnosticEvent] { lock.withLock { storage } }
    func record(_ event: DiagnosticEvent) { lock.withLock { storage.append(event) } }
}

private extension Array {
    var only: Element? { count == 1 ? first : nil }
}

/// Test data is keyed by unique URLs, removed after each test; sinks are always instance scoped.
private final class DiagnosticHTTPScript: Sendable {
    let status: Int
    let chunks: [Data]
    let failure: URLError?
    let holds: Bool
    let onStart: (@Sendable () -> Void)?
    let onStop: (@Sendable () -> Void)?

    init(status: Int = 200, chunks: [Data] = [], failure: URLError? = nil, holds: Bool = false,
         onStart: (@Sendable () -> Void)? = nil, onStop: (@Sendable () -> Void)? = nil) {
        self.status = status; self.chunks = chunks; self.failure = failure; self.holds = holds
        self.onStart = onStart; self.onStop = onStop
    }

    func install(host: String = "objects.test") -> URL {
        let url = URL(string: "https://\(host)/\(UUID().uuidString)?signature=fake")!
        DiagnosticHTTPProtocol.registry.lock.withLock { DiagnosticHTTPProtocol.registry.scripts[url.absoluteString] = self }
        return url
    }
    func uninstall(_ url: URL) { _ = DiagnosticHTTPProtocol.registry.lock.withLock { DiagnosticHTTPProtocol.registry.scripts.removeValue(forKey: url.absoluteString) } }
}

private final class DiagnosticHTTPProtocol: URLProtocol, @unchecked Sendable {
    final class Registry: @unchecked Sendable {
        let lock = NSLock()
        var scripts: [String: DiagnosticHTTPScript] = [:]
    }
    static let registry = Registry()
    private let lock = NSLock()
    private var script: DiagnosticHTTPScript?
    private var stopped = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let script = Self.registry.lock.withLock({ Self.registry.scripts[url.absoluteString] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable)); return
        }
        lock.withLock { self.script = script }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: script.status, httpVersion: "HTTP/1.1", headerFields: ["X-Private": "ghp_fake_fixture"])!, cacheStoragePolicy: .notAllowed)
        script.onStart?()
        for chunk in script.chunks { client?.urlProtocol(self, didLoad: chunk) }
        if let failure = script.failure { client?.urlProtocol(self, didFailWithError: failure) }
        else if !script.holds { client?.urlProtocolDidFinishLoading(self) }
    }
    override func stopLoading() {
        let script = lock.withLock { () -> DiagnosticHTTPScript? in
            guard !stopped else { return nil }
            stopped = true
            return self.script
        }
        script?.onStop?()
    }
}
