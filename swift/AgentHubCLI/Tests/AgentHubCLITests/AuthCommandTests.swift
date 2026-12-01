@testable import AgentHubCLICore
import AgentHubCore
import AuthenticationServices
import Foundation
import XCTest

final class AuthCommandTests: XCTestCase {
    private let account = "11111111-1111-4111-8111-111111111111"
    private let other = "22222222-2222-4222-8222-222222222222"
    private let device = "66666666-6666-4666-8666-666666666666"
    private let pat = "device-pat-value-1234"
    private let sessionToken = "session-token-value"

    override func tearDown() {
        StubHTTP.reset()
        super.tearDown()
    }

    func testPersistLoginSurvivesRestartWithoutReissuingOrPrintingTheToken() async throws {
        let harness = try Harness()
        defer { harness.cleanup() }
        enqueueLoginChain(devices: [])
        let loggedIn = await harness.run(["auth", "login", "--persist", "--display-name", "Ada"], password: "correct-horse")
        XCTAssertEqual(loggedIn.code, 0, loggedIn.stderr)
        XCTAssertFalse(loggedIn.stdout.contains(pat))
        XCTAssertFalse(loggedIn.stdout.contains(sessionToken))
        XCTAssertFalse(loggedIn.stdout.contains("correct-horse"))
        XCTAssertFalse(loggedIn.stderr.contains("correct-horse"))
        XCTAssertTrue(loggedIn.stdout.contains("sharesHubLoginWithApp: false"))
        XCTAssertTrue(loggedIn.stdout.contains(device))
        XCTAssertEqual(StubHTTP.requests.map { $0.url?.path }, [
            "/api/v1/auth/login", "/api/v1/me", "/api/v1/devices", "/api/v1/auth/access-tokens", "/api/v1/me",
        ])
        XCTAssertEqual(StubHTTP.requests[4].value(forHTTPHeaderField: "Authorization"), "Bearer \(pat)")
        XCTAssertNotEqual(StubHTTP.requests[1].value(forHTTPHeaderField: "Authorization"), "Bearer \(pat)")

        StubHTTP.reset()
        StubHTTP.enqueue { _ in .init(status: 200, body: Data(self.assetPage.utf8)) }
        let searched = await harness.run(["assets", "search"])
        XCTAssertEqual(searched.code, 0, searched.stderr)
        XCTAssertEqual(StubHTTP.requests.map { $0.url?.path }, ["/api/v1/assets"])
        XCTAssertEqual(StubHTTP.requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer \(pat)")
        XCTAssertFalse(searched.stdout.contains(pat))
    }

    func testFailedSaveDoesNotRetryIssuanceOrClaimSuccess() async throws {
        let harness = try Harness(credentials: RejectingSaveStore())
        defer { harness.cleanup() }
        enqueueLoginChain(devices: [])
        StubHTTP.enqueue { request in
            XCTAssertEqual(request.url?.path, "/api/v1/auth/access-tokens/12121212-1212-4121-8121-121212121212")
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(self.pat)")
            XCTAssertNil(request.httpBody)
            return .init(status: 200, body: Data(#"{"id":"12121212-1212-4121-8121-121212121212","revokedAt":"2026-11-22T12:00:00.000Z"}"#.utf8))
        }
        let failed = await harness.run(["auth", "login", "--persist", "--display-name", "Ada"], password: "correct-horse")
        XCTAssertNotEqual(failed.code, 0)
        XCTAssertFalse(failed.stdout.contains(pat))
        XCTAssertFalse(failed.stderr.contains(pat))
        XCTAssertFalse(failed.stdout.contains(sessionToken))
        XCTAssertFalse(failed.stdout.contains("persistence: persisted"))
        XCTAssertEqual(StubHTTP.requests.filter { $0.url?.path == "/api/v1/auth/access-tokens" }.count, 1)
        XCTAssertEqual(StubHTTP.requests.filter { $0.httpMethod == "DELETE" }.map { $0.url?.path }, [
            "/api/v1/auth/access-tokens/12121212-1212-4121-8121-121212121212",
        ])
        XCTAssertFalse(StubHTTP.requests.contains { $0.url?.path == "/api/v1/devices/\(self.device)/credential" })
        let retained = try await harness.credentials.read(try CredentialKey(serviceURL: URL(string: "http://hub.test")!, accountID: account))
        XCTAssertNil(retained)
    }

    func testRegisterConflictDoesNotCreateADevice() async throws {
        let harness = try Harness()
        defer { harness.cleanup() }
        StubHTTP.enqueue { _ in
            .init(status: 409, body: Data(#"{"error":{"code":"CONFLICT","message":"taken","details":null}}"#.utf8))
        }
        let result = await harness.run(["auth", "register", "--display-name", "Ada"], password: "correct-horse")
        XCTAssertEqual(result.code, 4, result.stderr)
        XCTAssertTrue(result.stderr.contains("这个显示名已经注册。") || result.stdout.contains("这个显示名已经注册。"))
        XCTAssertEqual(StubHTTP.requests.map { $0.url?.path }, ["/api/v1/auth/register"])
        XCTAssertFalse(result.stdout.contains("correct-horse"))
    }

    func testRegisterShortPasswordDoesNotCallTheServer() async throws {
        let harness = try Harness()
        defer { harness.cleanup() }
        let result = await harness.run(["auth", "register", "--display-name", "Ada"], password: "short")
        XCTAssertEqual(result.code, 2)
        XCTAssertTrue(result.stderr.contains("密码至少 8 位。"))
        XCTAssertTrue(StubHTTP.requests.isEmpty)
    }

    func testOidcOutcomesDoNotExchangeUntilTheCallbackSucceeds() async throws {
        let browser = ScriptedCLIBrowser { _ in throw OidcBrowserError.cancelled }
        let harness = try Harness(browser: browser)
        defer { harness.cleanup() }
        StubHTTP.enqueue { _ in .init(status: 200, body: Data(#"{"enabled":false}"#.utf8)) }
        let disabled = await harness.run(["auth", "oidc-login"])
        XCTAssertEqual(disabled.code, 7, disabled.stderr)
        XCTAssertTrue(browser.started.isEmpty)
        XCTAssertEqual(StubHTTP.requests.map { $0.url?.path }, ["/api/v1/auth/oidc/status"])

        StubHTTP.reset()
        StubHTTP.enqueue { _ in .init(status: 200, body: Data(#"{"enabled":true}"#.utf8)) }
        let cancelled = await harness.run(["auth", "oidc-login"])
        XCTAssertEqual(cancelled.code, 2)
        XCTAssertEqual(browser.started.count, 1)
        XCTAssertFalse(StubHTTP.requests.contains { $0.url?.path == "/api/v1/auth/oidc/exchange" })

        StubHTTP.reset()
        browser.behavior = { _ in URL(string: "agenthub://oidc/callback?error=OIDC_STATE&code=hidden-code")! }
        StubHTTP.enqueue { _ in .init(status: 200, body: Data(#"{"enabled":true}"#.utf8)) }
        let expired = await harness.run(["auth", "oidc-login"])
        XCTAssertEqual(expired.code, 2)
        XCTAssertFalse(expired.stdout.contains("hidden-code"))
        XCTAssertFalse(expired.stderr.contains("hidden-code"))
        XCTAssertFalse(StubHTTP.requests.contains { $0.url?.path == "/api/v1/auth/oidc/exchange" })

        StubHTTP.reset()
        browser.behavior = { _ in URL(string: "agenthub://oidc/callback?code=once-code")! }
        StubHTTP.enqueue { _ in .init(status: 200, body: Data(#"{"enabled":true}"#.utf8)) }
        StubHTTP.enqueue { _ in .init(status: 200, body: Data(#"{"token":"session-token-value"}"#.utf8)) }
        enqueueAdopt(devices: [])
        let exchanged = await harness.run(["auth", "oidc-login"])
        XCTAssertEqual(exchanged.code, 0, exchanged.stderr)
        XCTAssertFalse(exchanged.stdout.contains("once-code"))
        XCTAssertFalse(exchanged.stdout.contains(pat))
        XCTAssertEqual(StubHTTP.requests.filter { $0.url?.path == "/api/v1/auth/oidc/exchange" }.count, 1)
    }

    func testStatusWithoutAnAccountDoesNotCallTheNetwork() async throws {
        let harness = try Harness()
        defer { harness.cleanup() }
        let status = await harness.run(["auth", "status", "--diagnostics"])
        XCTAssertEqual(status.code, 0, status.stderr)
        XCTAssertTrue(status.stdout.contains("authenticated: false"))
        XCTAssertTrue(status.stdout.contains("sharesHubLoginWithApp: false"))
        XCTAssertTrue(status.stdout.contains("com.ximing.agenthub.cli"))
        XCTAssertTrue(StubHTTP.requests.isEmpty)
        let restore = await harness.run(["auth", "restore"])
        XCTAssertEqual(restore.code, 3)
        XCTAssertTrue(StubHTTP.requests.isEmpty)
    }

    func testExplicitTokenWinsAndLogoutDoesNotRevokeIt() async throws {
        let harness = try Harness()
        defer { harness.cleanup() }
        enqueueLoginChain(devices: [])
        _ = await harness.run(["--base-url", "http://hub.test", "auth", "login", "--persist", "--display-name", "Ada"], password: "correct-horse")
        StubHTTP.reset()
        StubHTTP.enqueue { _ in .init(status: 200, body: Data(self.me(account: self.other, devices: []).utf8)) }
        let status = await harness.run(["--token", "explicit-token-value", "auth", "status"])
        XCTAssertEqual(status.code, 0, status.stderr)
        XCTAssertTrue(status.stdout.contains("origin: explicit"))
        XCTAssertFalse(status.stdout.contains("explicit-token-value"))
        XCTAssertEqual(StubHTTP.requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer explicit-token-value")
        StubHTTP.reset()
        StubHTTP.enqueue { _ in .init(status: 200, body: Data(self.me(account: self.other, devices: []).utf8)) }
        let logout = await harness.run(["--token", "explicit-token-value", "auth", "logout"])
        XCTAssertEqual(logout.code, 0, logout.stderr)
        XCTAssertFalse(StubHTTP.requests.contains { $0.httpMethod == "DELETE" })
        XCTAssertTrue(logout.stdout.contains("这不是远端吊销。"))
        let retained = try await harness.credentials.read(try CredentialKey(serviceURL: URL(string: "http://hub.test")!, accountID: account))
        XCTAssertEqual(retained?.token, pat)
    }

    func testDevicesMarkThisMachineByLedgerIDAndRegisterDoesNotIssueAPAT() async throws {
        let harness = try Harness()
        defer { harness.cleanup() }
        let service = try XCTUnwrap(URL(string: "http://hub.test"))
        try LocalInstallationStore(directory: harness.runtime.paths.deviceLedgerDirectory)
            .record(serviceURL: service.absoluteString, accountID: account, deviceID: device)
        let accountID = account
        let selectionFile = harness.runtime.paths.accountSelectionFile
        try await MainActor.run {
            try FileAccountSelectionStore(file: selectionFile)
                .didSignIn(try CredentialKey(serviceURL: service, accountID: accountID))
        }
        _ = try await harness.credentials.save(StoredCredential(token: pat), for: try CredentialKey(serviceURL: service, accountID: account), epoch: 0, expectedVersion: .absent)
        StubHTTP.enqueue { _ in
            .init(status: 200, body: Data(self.me(account: self.account, devices: [
                (self.device, "ledger-mac"), ("77777777-7777-4777-8777-777777777777", "ledger-mac"),
            ]).utf8))
        }
        let listed = await harness.run(["devices", "list"])
        XCTAssertEqual(listed.code, 0, listed.stderr)
        XCTAssertTrue(listed.stdout.contains("\(device)\tledger-mac\tthisMachine=true"))
        XCTAssertTrue(listed.stdout.contains("77777777-7777-4777-8777-777777777777\tledger-mac\tthisMachine=false"))
        XCTAssertFalse(StubHTTP.requests.contains { $0.url?.path == "/api/v1/auth/access-tokens" || $0.httpMethod == "POST" })

        StubHTTP.reset()
        StubHTTP.enqueue { _ in .init(status: 200, body: Data(self.me(account: self.account, devices: [(self.device, "ledger-mac")]).utf8)) }
        let registered = await harness.run(["devices", "register"])
        XCTAssertEqual(registered.code, 0, registered.stderr)
        XCTAssertTrue(registered.stdout.contains("created: false"))
        XCTAssertFalse(StubHTTP.requests.contains { $0.url?.path == "/api/v1/auth/access-tokens" || $0.url?.path == "/api/v1/devices" })
    }

    func testConfiguredServiceReachesExistingCommandsAndOverridesDoNotReuseItsCredential() async throws {
        let harness = try Harness()
        defer { harness.cleanup() }
        let saved = await harness.run(["config", "set", "--service-url", "https://service-a.test/api"], useDefaultBase: false)
        XCTAssertEqual(saved.code, 0, saved.stderr)
        XCTAssertFalse(saved.stdout.contains(harness.home.path))

        enqueueLoginChain(devices: [])
        let loggedIn = await harness.run(["auth", "login", "--persist", "--display-name", "Ada"], password: "correct-horse", useDefaultBase: false)
        XCTAssertEqual(loggedIn.code, 0, loggedIn.stderr)
        XCTAssertEqual(StubHTTP.requests[0].url?.host, "service-a.test")
        XCTAssertFalse(loggedIn.stdout.contains(pat))

        StubHTTP.reset()
        StubHTTP.enqueue { request in
            XCTAssertEqual(request.url?.host, "service-a.test")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(self.pat)")
            return .init(status: 200, body: Data(self.assetPage.utf8))
        }
        let searched = await harness.run(["assets", "search"], useDefaultBase: false)
        XCTAssertEqual(searched.code, 0, searched.stderr)
        XCTAssertEqual(StubHTTP.requests.count, 1)
        XCTAssertEqual(StubHTTP.requests[0].url?.host, "service-a.test")
        XCTAssertTrue(StubHTTP.requests[0].url?.path.hasSuffix("/api/v1/assets") == true)
        XCTAssertFalse(searched.stdout.contains(pat))

        StubHTTP.reset()
        let flagged = await harness.run(["--base-url", "http://other.test", "assets", "search"])
        XCTAssertEqual(flagged.code, 3)
        XCTAssertTrue(StubHTTP.requests.isEmpty)

        StubHTTP.reset()
        let fromEnv = await harness.run(["assets", "search"], environment: ["AGENT_HUB_BASE_URL": "http://env.test"], useDefaultBase: false)
        XCTAssertEqual(fromEnv.code, 3)
        XCTAssertTrue(StubHTTP.requests.isEmpty)

        let corrupt = harness.runtime.paths.cliConfigurationFile
        try Data("{".utf8).write(to: corrupt)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: corrupt.path)
        StubHTTP.reset()
        let closed = await harness.run(["assets", "search"], useDefaultBase: false)
        XCTAssertEqual(closed.code, 2)
        XCTAssertTrue(StubHTTP.requests.isEmpty)
        XCTAssertFalse(closed.stdout.contains(pat))
        XCTAssertFalse(closed.stderr.contains(pat))
    }

    func testCrossServiceCredentialIsNotReused() async throws {
        let harness = try Harness()
        defer { harness.cleanup() }
        enqueueLoginChain(devices: [])
        _ = await harness.run(["--base-url", "http://hub.test", "auth", "login", "--persist", "--display-name", "Ada"], password: "correct-horse")
        StubHTTP.reset()
        let other = await harness.run(["--base-url", "http://other.test", "assets", "search"])
        XCTAssertEqual(other.code, 3)
        XCTAssertTrue(StubHTTP.requests.isEmpty)
    }

    func testSystemOidcMappingDoesNotOpenAWorkspaceURL() throws {
        let source = try String(contentsOf: repoRoot().appendingPathComponent("swift/AgentHubCLI/Sources/AgentHubCLICore/SystemOidcBrowserSession.swift"), encoding: .utf8)
        XCTAssertFalse(source.contains("NSWorkspace.shared"))
        XCTAssertTrue(source.contains("callbackURLScheme: Self.callbackScheme"))
        XCTAssertEqual(SystemOidcBrowserSession.callbackScheme, "agenthub")
        let cancelled = SystemOidcBrowserMapping.result(callback: nil, error: NSError(
            domain: ASWebAuthenticationSessionErrorDomain, code: ASWebAuthenticationSessionError.Code.canceledLogin.rawValue
        ))
        guard case .failure(.cancelled) = cancelled else {
            return XCTFail("expected cancellation")
        }
        let callback = URL(string: "agenthub://oidc/callback?code=once")!
        guard case let .success(url) = SystemOidcBrowserMapping.result(callback: callback, error: nil) else {
            return XCTFail("expected callback")
        }
        XCTAssertEqual(url, callback)
        XCTAssertTrue(source.contains("setActivationPolicy(.accessory)"))
        XCTAssertTrue(source.contains("prefersEphemeralWebBrowserSession = true"))
        XCTAssertFalse(source.contains("prefersEphemeralWebBrowserSession = false"))
        XCTAssertFalse(source.contains("MainActor caller cannot block"))
        XCTAssertEqual(SystemOidcBrowserSession.callbackTimeout, .seconds(5 * 60))
        XCTAssertEqual(OidcBrowserDeadline.seconds(SystemOidcBrowserSession.callbackTimeout), 300)
        XCTAssertGreaterThan(OidcBrowserDeadline.seconds(SystemOidcBrowserSession.callbackTimeout), 30)
        let waited = OidcBrowserDeadline.failure(after: SystemOidcBrowserSession.callbackTimeout)
        XCTAssertEqual(waited, .failed("统一登录在 300 秒内没有返回，已取消这次系统认证会话。"))
        XCTAssertTrue(source.contains("统一登录没有打开。"))
        XCTAssertFalse(source.contains("Task.detached"))
        XCTAssertNotEqual(waited, .failed("统一登录没有打开。"))
        let leaked = SystemOidcBrowserMapping.result(
            callback: nil,
            error: NSError(domain: "probe", code: 1, userInfo: [NSLocalizedDescriptionKey: "callback code=synthetic-g1-code"])
        )
        guard case let .failure(.failed(redacted)) = leaked else {
            return XCTFail("expected a redacted failure")
        }
        XCTAssertFalse(redacted.contains("synthetic-g1-code"))
        XCTAssertTrue(redacted.contains("code=redacted"))
        XCTAssertEqual(
            OidcTraceErrorDomain.sanitize("com.apple.AuthenticationServices.WebAuthenticationSession"),
            "com.apple.AuthenticationServices.WebAuthenticationSession"
        )
        XCTAssertEqual(OidcTraceErrorDomain.sanitize("https://id.example/callback?code=synthetic-g1-code"), "other")
        XCTAssertEqual(OidcTraceErrorDomain.sanitize("token=device-pat-value-1234"), "other")
        XCTAssertEqual(OidcTraceErrorDomain.sanitize(""), "other")
    }

    @MainActor
    func testOidcBrowserDeadlineExpiresWhileTheCallerStaysOnTheMainActor() async throws {
        let cancels = CancelCounter()
        let started = Date()
        do {
            _ = try await OidcBrowserDeadline.race(timeout: .seconds(1)) { _ in
                { cancels.increment() }
            }
            XCTFail("expected the deadline to fail")
        } catch let OidcBrowserError.failed(message) {
            XCTAssertEqual(message, "统一登录在 1 秒内没有返回，已取消这次系统认证会话。")
            XCTAssertFalse(message.contains("synthetic"))
        }
        XCTAssertEqual(cancels.value, 1)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testOidcBrowserDeadlineKeepsTheTimeoutWhenACallbackArrivesDuringCancel() async throws {
        let callback = URL(string: "agenthub://oidc/callback?code=synthetic-g1-code")!
        do {
            _ = try await OidcBrowserDeadline.race(timeout: .seconds(1), sleep: { _ in }) { finish in
                {
                    finish(.success(callback))
                }
            }
            XCTFail("expected the deadline to fail")
        } catch let OidcBrowserError.failed(message) {
            XCTAssertEqual(message, "统一登录在 1 秒内没有返回，已取消这次系统认证会话。")
            XCTAssertFalse(message.contains("synthetic-g1-code"))
        }
    }

    func testOidcBrowserDeadlineCancelsAndReportsWhenTheCallbackDoesNotArrive() async throws {
        let cancels = CancelCounter()
        do {
            _ = try await OidcBrowserDeadline.race(timeout: .seconds(1), sleep: { _ in }) { _ in
                { cancels.increment() }
            }
            XCTFail("expected the deadline to fail")
        } catch let OidcBrowserError.failed(message) {
            XCTAssertEqual(message, "统一登录在 1 秒内没有返回，已取消这次系统认证会话。")
        }
        XCTAssertEqual(cancels.value, 1)
    }

    func testOidcBrowserDeadlineKeepsTheCallbackAndDoesNotCancel() async throws {
        let callback = URL(string: "agenthub://oidc/callback?code=synthetic")!
        let cancels = CancelCounter()
        let result = try await OidcBrowserDeadline.race(timeout: .seconds(30)) { finish in
            finish(.success(callback))
            return { cancels.increment() }
        }
        XCTAssertEqual(result, callback)
        XCTAssertEqual(cancels.value, 0)
    }

    private func enqueueLoginChain(devices: [(String, String)]) {
        StubHTTP.enqueue { _ in .init(status: 200, body: Data(#"{"token":"session-token-value"}"#.utf8)) }
        StubHTTP.enqueue { _ in .init(status: 200, body: Data(self.me(account: self.account, devices: devices).utf8)) }
        StubHTTP.enqueue { _ in .init(status: 201, body: Data(self.deviceJSON(id: self.device, name: "Mac").utf8)) }
        StubHTTP.enqueue { _ in .init(status: 201, body: Data(self.issued.utf8)) }
        StubHTTP.enqueue { _ in .init(status: 200, body: Data(self.me(account: self.account, devices: [(self.device, "Mac")]).utf8)) }
    }

    private func enqueueAdopt(devices: [(String, String)]) {
        StubHTTP.enqueue { _ in .init(status: 200, body: Data(self.me(account: self.account, devices: devices).utf8)) }
        StubHTTP.enqueue { _ in .init(status: 201, body: Data(self.deviceJSON(id: self.device, name: "Mac").utf8)) }
        StubHTTP.enqueue { _ in .init(status: 201, body: Data(self.issued.utf8)) }
        StubHTTP.enqueue { _ in .init(status: 200, body: Data(self.me(account: self.account, devices: [(self.device, "Mac")]).utf8)) }
    }

    private var issued: String {
        """
        {"accessToken":{"id":"12121212-1212-4121-8121-121212121212","userId":"\(account)","deviceId":"\(device)","preview":"device-pat","createdAt":"2026-11-22T12:00:00.000Z","revokedAt":null},"token":"\(pat)"}
        """
    }

    private func me(account: String, devices: [(String, String)]) -> String {
        let rows = devices.map { #"{"id":"\#($0.0)","userId":"\#(account)","name":"\#($0.1)","credentialId":null,"lastSeenAt":null,"createdAt":"2026-11-22T12:00:00.000Z"}"# }
        return #"{"account":{"id":"\#(account)","displayName":"Ada","createdAt":"2026-11-22T12:00:00.000Z"},"devices":[\#(rows.joined(separator: ","))]}"#
    }

    private func deviceJSON(id: String, name: String) -> String {
        #"{"id":"\#(id)","userId":"\#(account)","name":"\#(name)","credentialId":null,"lastSeenAt":null,"createdAt":"2026-11-22T12:00:00.000Z"}"#
    }

    private var assetPage: String {
        #"{"items":[],"nextCursor":null}"#
    }

    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
}

private final class CancelCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

private final class ScriptedCLIBrowser: OidcBrowserLaunching, @unchecked Sendable {
    private nonisolated(unsafe) var urls: [URL] = []
    nonisolated(unsafe) var behavior: @Sendable (URL) throws -> URL
    init(_ behavior: @escaping @Sendable (URL) throws -> URL) { self.behavior = behavior }
    var started: [URL] { urls }
    func start(url: URL) async throws -> URL {
        urls.append(url)
        return try behavior(url)
    }
}

private struct Harness {
    let home: URL
    let runtime: CLIRuntime
    let credentials: any CredentialStore
    let session: URLSession

    init(credentials: any CredentialStore = InMemoryCredentialStore(), browser: (any OidcBrowserLaunching)? = nil) throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("agent-hub-cli-auth-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        self.credentials = credentials
        runtime = CLIRuntime.isolated(home: home, credentials: credentials, oidcBrowser: browser ?? RejectingOidcBrowser())
        session = HubAPIClient.ephemeralSession(protocolClasses: [StubHTTP.self])
    }

    func cleanup() { try? FileManager.default.removeItem(at: home) }

    func run(_ arguments: [String], password: String? = nil, environment: [String: String] = [:], useDefaultBase: Bool = true) async -> CLIResult {
        var env = environment
        env["HOME"] = home.path
        if let password { env["AGENT_HUB_PASSWORD"] = password }
        let command = useDefaultBase && !arguments.contains("--base-url") && env["AGENT_HUB_BASE_URL"] == nil
            ? ["--base-url", "http://hub.test"] + arguments : arguments
        return await AgentHubCLI.run(arguments: command, environment: env, session: session, runtime: runtime)
    }
}

private actor RejectingSaveStore: CredentialStore {
    private let backing = InMemoryCredentialStore()
    func read(_ key: CredentialKey) async throws -> StoredCredential? { await backing.read(key) }
    func activateEpoch(_ epoch: UInt64) async { await backing.activateEpoch(epoch) }
    func save(_ credential: StoredCredential, for key: CredentialKey, epoch: UInt64, expectedVersion: ExpectedCredentialVersion) async throws -> CredentialMutationResult {
        throw CredentialStoreError.denied
    }
    func remove(_ key: CredentialKey, epoch: UInt64, expectedVersion: ExpectedCredentialVersion) async throws -> CredentialMutationResult {
        await backing.remove(key, epoch: epoch, expectedVersion: expectedVersion)
    }
}
