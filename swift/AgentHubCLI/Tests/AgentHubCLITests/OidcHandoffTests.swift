@testable import AgentHubCLICore
import AgentHubCore
import Foundation
import XCTest

/// Real `SystemOidcBrowserSession` against a loopback stub. Skipped unless
/// `AGENT_HUB_OIDC_HANDOFF=1`, because the session opens the system browser.
/// Credentials stay in memory. The synthetic code is not printed.
final class OidcHandoffTests: XCTestCase {
    private let account = "11111111-1111-4111-8111-111111111111"
    private let pat = "device-pat-value-1234"

    func testEphemeralHandoffExchangesOnceAndRejectsTheSameCode() async throws {
        try skipUnlessHandoff()
        let stub = try LoopbackOidcStub(mode: "once")
        defer { stub.stop() }
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let credentials = InMemoryCredentialStore()
        let traces = TraceBox()
        let browser = makeBrowser(timeout: .seconds(20), traces: traces)
        let runtime = CLIRuntime.isolated(home: home, credentials: credentials, oidcBrowser: browser)
        let session = HubAPIClient.ephemeralSession()
        let base = stub.baseURL.absoluteString

        let first = await AgentHubCLI.run(
            arguments: ["--base-url", base, "--json", "auth", "oidc-login"],
            environment: ["HOME": home.path],
            session: session,
            runtime: runtime
        )
        let afterFirst = stub.counts()
        let firstEvidence = record("first", result: first, counts: afterFirst, traces: traces)
        XCTAssertEqual(first.code, 0, firstEvidence)
        XCTAssertEqual(afterFirst.status, 1, firstEvidence)
        XCTAssertGreaterThanOrEqual(afterFirst.start, 1, firstEvidence)
        XCTAssertEqual(afterFirst.exchangeOk, 1, firstEvidence)
        XCTAssertEqual(afterFirst.exchangeRejected, 0, firstEvidence)
        XCTAssertEqual(traces.snapshot().filter { $0.kind == .callback && $0.signaled }.count, 1, firstEvidence)
        XCTAssertEqual(traces.snapshot().filter { $0.kind == .start && $0.signaled }.count, 1, firstEvidence)
        XCTAssertFalse(first.stdout.contains("synthetic-handoff"))
        XCTAssertFalse(first.stderr.contains("synthetic-handoff"))
        XCTAssertFalse(first.stdout.contains(pat))
        XCTAssertFalse(first.stderr.contains(pat))
        let key = try CredentialKey(serviceURL: stub.baseURL, accountID: account)
        let stored = await credentials.read(key)
        XCTAssertTrue(stored?.token == pat, firstEvidence)

        let replayBrowser = makeBrowser(timeout: .seconds(20), traces: traces)
        let replayRuntime = CLIRuntime.isolated(home: home, credentials: credentials, oidcBrowser: replayBrowser)
        let replay = await AgentHubCLI.run(
            arguments: ["--base-url", base, "--json", "auth", "oidc-login"],
            environment: ["HOME": home.path],
            session: session,
            runtime: replayRuntime
        )
        let afterReplay = stub.counts()
        let replayEvidence = record("replay", result: replay, counts: afterReplay, traces: traces)
        XCTAssertNotEqual(replay.code, 0, replayEvidence)
        XCTAssertEqual(afterReplay.exchangeOk, 1, replayEvidence)
        XCTAssertEqual(afterReplay.exchangeRejected, 1, replayEvidence)
        XCTAssertEqual(afterReplay.exchange, 2, replayEvidence)
        XCTAssertEqual(traces.snapshot().filter { $0.kind == .callback && $0.signaled }.count, 2, replayEvidence)
        XCTAssertGreaterThanOrEqual(traces.snapshot().filter { $0.kind == .start && $0.signaled }.count, 2, replayEvidence)
        let replayStored = await credentials.read(key)
        XCTAssertTrue(replayStored?.token == pat, replayEvidence)
        XCTAssertFalse(replay.stdout.contains("synthetic-handoff"))
        XCTAssertFalse(replay.stderr.contains("synthetic-handoff"))
        XCTAssertFalse(replay.stdout.contains(pat))
        assertNoLiveKeychainItem(serviceURL: stub.baseURL)
    }

    func testEphemeralHandoffTimeoutDoesNotExchange() async throws {
        try skipUnlessHandoff()
        let stub = try LoopbackOidcStub(mode: "hang")
        defer { stub.stop() }
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let credentials = InMemoryCredentialStore()
        let traces = TraceBox()
        let browser = makeBrowser(timeout: .seconds(2), traces: traces)
        let runtime = CLIRuntime.isolated(home: home, credentials: credentials, oidcBrowser: browser)
        let started = Date()
        let result = await AgentHubCLI.run(
            arguments: ["--base-url", stub.baseURL.absoluteString, "--json", "auth", "oidc-login"],
            environment: ["HOME": home.path],
            session: HubAPIClient.ephemeralSession(),
            runtime: runtime
        )
        let elapsed = Date().timeIntervalSince(started)
        let counts = stub.counts()
        let evidence = record("timeout", result: result, counts: counts, traces: traces)
        XCTAssertEqual(result.code, 7, evidence)
        XCTAssertTrue(result.stdout.contains("2 秒内没有返回") || result.stderr.contains("2 秒内没有返回"))
        XCTAssertEqual(counts.status, 1)
        XCTAssertEqual(counts.exchangeOk, 0)
        XCTAssertEqual(counts.exchangeRejected, 0)
        XCTAssertEqual(counts.exchange, 0)
        XCTAssertGreaterThanOrEqual(traces.snapshot().filter { $0.kind == .start && $0.signaled }.count, 1)
        XCTAssertEqual(traces.snapshot().filter { $0.kind == .callback && $0.signaled }.count, 0)
        XCTAssertGreaterThanOrEqual(traces.snapshot().filter { $0.kind == .cancel }.count, 1)
        XCTAssertLessThan(elapsed, 8)
        let key = try CredentialKey(serviceURL: stub.baseURL, accountID: account)
        let stored = await credentials.read(key)
        XCTAssertNil(stored)
        assertNoLiveKeychainItem(serviceURL: stub.baseURL)
    }

    func testEphemeralHandoffCancelDoesNotExchange() async throws {
        try skipUnlessHandoff()
        let stub = try LoopbackOidcStub(mode: "hang")
        defer { stub.stop() }
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let credentials = InMemoryCredentialStore()
        let traces = TraceBox()
        let browser = makeBrowser(timeout: .seconds(30), traces: traces)
        let runtime = CLIRuntime.isolated(home: home, credentials: credentials, oidcBrowser: browser)
        let started = Date()
        let base = stub.baseURL.absoluteString
        let homePath = home.path
        let task = Task {
            await AgentHubCLI.run(
                arguments: ["--base-url", base, "--json", "auth", "oidc-login"],
                environment: ["HOME": homePath],
                session: HubAPIClient.ephemeralSession(),
                runtime: runtime
            )
        }
        let deadline = Date().addingTimeInterval(8)
        while traces.snapshot().contains(where: { $0.kind == .start && $0.signaled }) == false, Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(traces.snapshot().contains(where: { $0.kind == .start && $0.signaled }))
        task.cancel()
        let result = await task.value
        let elapsed = Date().timeIntervalSince(started)
        let counts = stub.counts()
        let evidence = record("cancel", result: result, counts: counts, traces: traces)
        XCTAssertEqual(counts.exchange, 0, evidence)
        XCTAssertEqual(counts.exchangeOk, 0, evidence)
        XCTAssertEqual(traces.snapshot().filter { $0.kind == .callback && $0.signaled }.count, 0, evidence)
        XCTAssertNotEqual(result.code, 0, evidence)
        XCTAssertFalse(result.stdout.contains("30 秒内没有返回"))
        XCTAssertFalse(result.stderr.contains("30 秒内没有返回"))
        XCTAssertLessThan(elapsed, 8)
        let key = try CredentialKey(serviceURL: stub.baseURL, accountID: account)
        let stored = await credentials.read(key)
        XCTAssertNil(stored)
        assertNoLiveKeychainItem(serviceURL: stub.baseURL)
    }

    /// Cancel, then a new login, replay, and timeout, several times in this process.
    /// The next login's stub is already listening, so the gap after cancel is only the command.
    /// A later green suite does not erase a first-login failure in any round.
    func testEphemeralHandoffConsecutiveRoundsKeepTheFirstLogin() async throws {
        try skipUnlessHandoff()
        for round in 1...8 {
            let before = ProcessOidcTrace.shared.snapshot().count
            let once = try LoopbackOidcStub(mode: "once")
            defer { once.stop() }
            let home = try makeHome()
            defer { try? FileManager.default.removeItem(at: home) }
            let credentials = InMemoryCredentialStore()
            let traces = TraceBox()
            let session = HubAPIClient.ephemeralSession()
            let browser = makeBrowser(timeout: .seconds(20), traces: traces)
            let runtime = CLIRuntime.isolated(home: home, credentials: credentials, oidcBrowser: browser)
            try await cancelThenStop(label: "round\(round)-cancel")
            let first = await AgentHubCLI.run(
                arguments: ["--base-url", once.baseURL.absoluteString, "--json", "auth", "oidc-login"],
                environment: ["HOME": home.path],
                session: session,
                runtime: runtime
            )
            let afterFirst = once.counts()
            let firstEvidence = record("round\(round)-first", result: first, counts: afterFirst, traces: traces)
            XCTAssertEqual(first.code, 0, firstEvidence)
            XCTAssertGreaterThanOrEqual(afterFirst.start, 1, firstEvidence)
            XCTAssertEqual(afterFirst.exchangeOk, 1, firstEvidence)
            XCTAssertEqual(traces.snapshot().filter { $0.kind == .callback && $0.signaled }.count, 1, firstEvidence)
            XCTAssertFalse(first.stdout.contains(pat), firstEvidence)
            XCTAssertFalse(first.stdout.contains("synthetic-handoff"), firstEvidence)
            let key = try CredentialKey(serviceURL: once.baseURL, accountID: account)
            let stored = await credentials.read(key)
            XCTAssertTrue(stored?.token == pat, firstEvidence)
            let replayBrowser = makeBrowser(timeout: .seconds(20), traces: traces)
            let replayRuntime = CLIRuntime.isolated(home: home, credentials: credentials, oidcBrowser: replayBrowser)
            let replay = await AgentHubCLI.run(
                arguments: ["--base-url", once.baseURL.absoluteString, "--json", "auth", "oidc-login"],
                environment: ["HOME": home.path],
                session: session,
                runtime: replayRuntime
            )
            let afterReplay = once.counts()
            let replayEvidence = record("round\(round)-replay", result: replay, counts: afterReplay, traces: traces)
            XCTAssertNotEqual(replay.code, 0, replayEvidence)
            XCTAssertEqual(afterReplay.exchangeOk, 1, replayEvidence)
            XCTAssertEqual(afterReplay.exchangeRejected, 1, replayEvidence)
            XCTAssertEqual(afterReplay.exchange, 2, replayEvidence)
            XCTAssertFalse(replay.stdout.contains(pat), replayEvidence)
            try await timeoutWithoutExchange(label: "round\(round)-timeout")
            let overlap = Self.sessionOverlap(Array(ProcessOidcTrace.shared.snapshot().dropFirst(before)))
            let overlapText = overlap.isEmpty ? "none" : overlap.joined(separator: "; ")
            print("OIDC_HANDOFF overlap round=\(round) \(overlapText)")
            XCTAssertTrue(overlap.isEmpty, "round \(round) \(overlapText)")
            assertNoLiveKeychainItem(serviceURL: once.baseURL)
        }
    }

    private func cancelThenStop(label: String) async throws {
        let stub = try LoopbackOidcStub(mode: "hang")
        defer { stub.stop() }
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let credentials = InMemoryCredentialStore()
        let traces = TraceBox()
        let browser = makeBrowser(timeout: .seconds(30), traces: traces)
        let runtime = CLIRuntime.isolated(home: home, credentials: credentials, oidcBrowser: browser)
        let base = stub.baseURL.absoluteString
        let homePath = home.path
        let task = Task {
            await AgentHubCLI.run(
                arguments: ["--base-url", base, "--json", "auth", "oidc-login"],
                environment: ["HOME": homePath],
                session: HubAPIClient.ephemeralSession(),
                runtime: runtime
            )
        }
        let deadline = Date().addingTimeInterval(8)
        while traces.snapshot().contains(where: { $0.kind == .start && $0.signaled }) == false, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(traces.snapshot().contains(where: { $0.kind == .start && $0.signaled }), label)
        task.cancel()
        let result = await task.value
        let evidence = record(label, result: result, counts: stub.counts(), traces: traces)
        XCTAssertEqual(stub.counts().exchange, 0, evidence)
        XCTAssertNotEqual(result.code, 0, evidence)
        XCTAssertEqual(traces.snapshot().filter { $0.kind == .callback && $0.signaled }.count, 0, evidence)
    }

    private func timeoutWithoutExchange(label: String) async throws {
        let stub = try LoopbackOidcStub(mode: "hang")
        defer { stub.stop() }
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let credentials = InMemoryCredentialStore()
        let traces = TraceBox()
        let browser = makeBrowser(timeout: .seconds(2), traces: traces)
        let runtime = CLIRuntime.isolated(home: home, credentials: credentials, oidcBrowser: browser)
        let result = await AgentHubCLI.run(
            arguments: ["--base-url", stub.baseURL.absoluteString, "--json", "auth", "oidc-login"],
            environment: ["HOME": home.path],
            session: HubAPIClient.ephemeralSession(),
            runtime: runtime
        )
        let counts = stub.counts()
        let evidence = record(label, result: result, counts: counts, traces: traces)
        XCTAssertEqual(result.code, 7, evidence)
        XCTAssertEqual(counts.exchange, 0, evidence)
        XCTAssertEqual(counts.exchangeOk, 0, evidence)
        XCTAssertEqual(traces.snapshot().filter { $0.kind == .callback && $0.signaled }.count, 0, evidence)
        XCTAssertGreaterThanOrEqual(traces.snapshot().filter { $0.kind == .cancel }.count, 1, evidence)
    }

    /// A later session whose start precedes the previous session's system completion.
    private static func sessionOverlap(_ items: [OidcBrowserTrace]) -> [String] {
        var settledAt: [Int: Int] = [:]
        var problems: [String] = []
        var previousGeneration: Int?
        for item in items {
            if item.kind == .settled {
                settledAt[item.generation] = item.atMs
            }
            if item.kind == .start, let previous = previousGeneration {
                if let settled = settledAt[previous] {
                    if item.atMs < settled {
                        problems.append("g\(item.generation) start \(item.atMs) before g\(previous) settled \(settled)")
                    }
                } else {
                    problems.append("g\(item.generation) start \(item.atMs) before g\(previous) settled")
                }
            }
            if item.kind == .start {
                previousGeneration = item.generation
            }
        }
        return problems
    }

    private func skipUnlessHandoff() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AGENT_HUB_OIDC_HANDOFF"] == "1")
    }

    private func makeBrowser(timeout: Duration, traces: TraceBox) -> SystemOidcBrowserSession {
        SystemOidcBrowserSession(timeout: timeout, trace: { item in
            traces.add(item)
            ProcessOidcTrace.shared.add(item)
        })
    }

    /// Redacted JSON stdout plus phase, error domain, error code, and start/close times.
    /// The returned text is safe to put in an assertion message.
    private func record(_ label: String, result: CLIResult, counts: OidcStubCounts, traces: TraceBox) -> String {
        let text = [
            "label=\(label)",
            "exit=\(result.code)",
            "counts status=\(counts.status) start=\(counts.start) exchange=\(counts.exchange) ok=\(counts.exchangeOk) rejected=\(counts.exchangeRejected)",
            "stdout=\(redactDiagnostic(result.stdout))",
            "stderr=\(redactDiagnostic(result.stderr))",
            "local=\(formatTraces(traces.snapshot()))",
            "timing=\(formatTiming(traces.snapshot()))",
            "process=\(formatTraces(ProcessOidcTrace.shared.snapshot()))",
            "processTiming=\(formatTiming(ProcessOidcTrace.shared.snapshot()))"
        ].joined(separator: " ")
        if text.contains(pat) || text.contains("synthetic-handoff") || text.contains("://") {
            XCTFail("OIDC diagnostic leaked a URL, code, or PAT")
            return "redaction-failed"
        }
        print("OIDC_HANDOFF \(text)")
        return text
    }

    private func redactDiagnostic(_ text: String) -> String {
        var value = OidcSecretText.redact(text)
        value = value.replacingOccurrences(of: pat, with: "[pat]")
        value = value.replacingOccurrences(of: "synthetic-handoff", with: "[code]")
        value = value.replacingOccurrences(
            of: #"https?://[^\s"'\\]+"#,
            with: "[url]",
            options: .regularExpression
        )
        value = value.replacingOccurrences(
            of: #"agenthub://[^\s"'\\]+"#,
            with: "[url]",
            options: .regularExpression
        )
        return value
    }

    private func formatTraces(_ items: [OidcBrowserTrace]) -> String {
        items.map { item in
            let domain = item.errorDomain ?? "-"
            let code = item.errorCode.map(String.init) ?? "-"
            let main = item.mainThread ? 1 : 0
            let signaled = item.signaled ? 1 : 0
            return "g\(item.generation) \(item.kind.rawValue) main=\(main) signaled=\(signaled) at=\(item.atMs) domain=\(domain) code=\(code)"
        }.joined(separator: " | ")
    }

    private func formatTiming(_ items: [OidcBrowserTrace]) -> String {
        let generations = Set(items.map(\.generation)).sorted()
        return generations.map { generation in
            let rows = items.filter { $0.generation == generation }
            let start = rows.first { $0.kind == .start }?.atMs
            let close = rows.first { $0.kind == .close }?.atMs
            let settled = rows.first { $0.kind == .settled }?.atMs
            let terminal = rows.first { $0.kind == .callback || $0.kind == .cancel }?.atMs
            let delta: String
            if let start, let close {
                delta = "close-start=\(close - start)"
            } else {
                delta = "close-start=na"
            }
            let settleDelta: String
            if let close, let settled {
                settleDelta = "settled-close=\(settled - close)"
            } else {
                settleDelta = "settled-close=na"
            }
            return "g\(generation) start=\(start.map(String.init) ?? "na") close=\(close.map(String.init) ?? "na") settled=\(settled.map(String.init) ?? "na") terminal=\(terminal.map(String.init) ?? "na") \(delta) \(settleDelta)"
        }.joined(separator: "; ")
    }

    private func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("agent-hub-oidc-handoff-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    private func assertNoLiveKeychainItem(serviceURL: URL) {
        guard let key = try? CredentialKey(serviceURL: serviceURL, accountID: account) else {
            return XCTFail("service url")
        }
        let service = CLIKeychainNamespace.hub + ".gui.pat." + key.service
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-s", service, "-a", account]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch {
            return XCTFail("security failed to start")
        }
        process.waitUntilExit()
        _ = pipe.fileHandleForReading.readDataToEndOfFile()
        XCTAssertNotEqual(process.terminationStatus, 0)
    }
}

private final class ProcessOidcTrace {
    static let shared = TraceBox()
}

private final class TraceBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [OidcBrowserTrace] = []

    func add(_ item: OidcBrowserTrace) {
        lock.lock()
        items.append(item)
        lock.unlock()
    }

    func snapshot() -> [OidcBrowserTrace] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

private struct OidcStubCounts: Decodable {
    var status: Int
    var start: Int
    var exchange: Int
    var exchangeOk: Int
    var exchangeRejected: Int
}

private final class LoopbackOidcStub {
    let baseURL: URL
    private let process: Process
    private let countsURL: URL

    init(mode: String) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("agent-hub-oidc-stub-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let script = directory.appendingPathComponent("stub.py")
        countsURL = directory.appendingPathComponent("counts.json")
        try Data(Self.source.utf8).write(to: script)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [script.path, mode, countsURL.path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        try process.run()
        self.process = process
        let port = try Self.readPort(output.fileHandleForReading)
        baseURL = URL(string: "http://127.0.0.1:\(port)")!
    }

    func stop() {
        if process.isRunning { process.terminate() }
    }

    func counts() -> OidcStubCounts {
        let data = (try? Data(contentsOf: countsURL)) ?? Data("{}".utf8)
        return (try? JSONDecoder().decode(OidcStubCounts.self, from: data))
            ?? OidcStubCounts(status: -1, start: -1, exchange: -1, exchangeOk: -1, exchangeRejected: -1)
    }

    private static func readPort(_ handle: FileHandle) throws -> Int {
        var buffer = Data()
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            let chunk = handle.availableData
            if chunk.isEmpty {
                throw StubError("stub exited before printing a port")
            }
            buffer.append(chunk)
            if let text = String(data: buffer, encoding: .utf8), let line = text.split(separator: "\n").first,
               line.hasPrefix("port="), let port = Int(line.dropFirst(5)) {
                return port
            }
        }
        throw StubError("stub did not print a port")
    }

    private struct StubError: Error, CustomStringConvertible {
        var description: String
        init(_ description: String) { self.description = description }
    }

    private static let source = """
    import json, sys, time
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
    mode, counts_path = sys.argv[1], sys.argv[2]
    counts = {"status": 0, "start": 0, "exchange": 0, "exchangeOk": 0, "exchangeRejected": 0}
    used = set()
    code = "synthetic-handoff"
    me = b'{"account":{"id":"11111111-1111-4111-8111-111111111111","displayName":"Ada","createdAt":"2026-11-22T12:00:00.000Z"},"devices":[]}'
    device = b'{"id":"66666666-6666-4666-8666-666666666666","userId":"11111111-1111-4111-8111-111111111111","name":"Mac","credentialId":null,"lastSeenAt":null,"createdAt":"2026-11-22T12:00:00.000Z"}'
    issued = b'{"accessToken":{"id":"12121212-1212-4121-8121-121212121212","userId":"11111111-1111-4111-8111-111111111111","deviceId":"66666666-6666-4666-8666-666666666666","preview":"device-pat","createdAt":"2026-11-22T12:00:00.000Z","revokedAt":null},"token":"device-pat-value-1234"}'
    rejected = b'{"error":{"code":"OIDC_STATE","message":"code was already used","details":null}}'

    def flush():
        with open(counts_path, "w", encoding="utf-8") as handle:
            json.dump(counts, handle)

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            path = self.path.split("?", 1)[0]
            if path.endswith("/auth/oidc/status"):
                counts["status"] += 1
                flush()
                self.respond(200, b'{"enabled":true}')
            elif path.endswith("/auth/oidc/start"):
                counts["start"] += 1
                flush()
                if mode == "hang":
                    time.sleep(45)
                    return
                self.send_response(302)
                self.send_header("Location", "agenthub://oidc/callback?code=" + code)
                self.end_headers()
            elif path.endswith("/me"):
                self.respond(200, me)
            else:
                self.respond(404, rejected)
        def do_POST(self):
            path = self.path.split("?", 1)[0]
            length = int(self.headers.get("Content-Length", "0"))
            raw = self.rfile.read(length) if length else b""
            if path.endswith("/auth/oidc/exchange"):
                counts["exchange"] += 1
                presented = ""
                try:
                    presented = json.loads(raw.decode()).get("code", "")
                except Exception:
                    presented = ""
                if presented != code or presented in used:
                    counts["exchangeRejected"] += 1
                    flush()
                    self.respond(400, rejected)
                    return
                used.add(presented)
                counts["exchangeOk"] += 1
                flush()
                self.respond(200, b'{"token":"session-token-value"}')
            elif path.endswith("/devices"):
                self.respond(201, device)
            elif path.endswith("/auth/access-tokens"):
                self.respond(201, issued)
            else:
                self.respond(404, rejected)
        def respond(self, status, body):
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        def log_message(self, *_args):
            return

    flush()
    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    print(f"port={server.server_port}", flush=True)
    server.serve_forever()
    """
}
