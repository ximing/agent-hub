import AgentHubContract
@testable import AgentHubCore
import Foundation
import XCTest

final class BoundedHTTPTransportTests: XCTestCase, @unchecked Sendable {
    private func transport(_ purpose: NetworkPurpose = .artifact) -> URLSessionBoundedHTTPTransport {
        NetworkSessionFactory.makeBoundedTransport(purpose: purpose, protocolClasses: [BoundedStubProtocol.self])
    }

    func testMissingContentLengthCountsActualDeliveredBody() async throws {
        let stub = BoundedStub(chunks: [Data("ab".utf8), Data("c".utf8)])
        let url = stub.install()
        defer { stub.uninstall(url) }
        let result = try await transport().read(URLRequest(url: url), budget: .init(maxBytes: 3))
        XCTAssertEqual(result.data, Data("abc".utf8))
        XCTAssertEqual(result.receivedBytes, 3)
        XCTAssertEqual(result.response.statusCode, 200)
    }

    func testFalseLowContentLengthCannotBypassChunkLimitAndCancelsProducer() async throws {
        let stub = BoundedStub(headers: ["Content-Length": "1"], chunks: Array(repeating: Data(repeating: 7, count: 32_768), count: 20))
        let stopped = expectation(description: "underlying URLProtocol stopped")
        stub.onStop = { stopped.fulfill() }
        let url = stub.install()
        defer { stub.uninstall(url) }
        do {
            _ = try await transport().read(URLRequest(url: url), budget: .init(maxBytes: 32_768))
            XCTFail("false length must not bypass budget")
        } catch let error as HTTPTransportError {
            guard case .bodyTooLarge(let limit, let received) = error else { return XCTFail("unexpected \(error)") }
            XCTAssertEqual(limit, 32_768)
            XCTAssertGreaterThan(received, limit)
            XCTAssertLessThanOrEqual(received, stub.deliveredBytes)
        }
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertLessThan(stub.deliveredBytes, 20 * 32_768)
        XCTAssertEqual(stub.stopCount, 1)
    }

    func testFalseHighContentLengthUsesHeaderRejectionAndCancels() async throws {
        let stub = BoundedStub(headers: ["Content-Type": "application/octet-stream", "Content-Length": "999"], chunks: [Data("ok".utf8)], interval: 0.5)
        let stopped = expectation(description: "header rejection cancels")
        stub.onStop = { stopped.fulfill() }
        let url = stub.install()
        defer { stub.uninstall(url) }
        do {
            _ = try await transport().read(URLRequest(url: url), budget: .init(maxBytes: 3))
            XCTFail("oversized header must reject early")
        } catch let error as HTTPTransportError {
            XCTAssertEqual(error, .declaredBodyTooLarge(limit: 3, declaredBytes: 999))
        }
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertEqual(stub.stopCount, 1)
    }

    func testNoLengthChunkOverrunCancelsBeforeRemainingChunks() async throws {
        let stub = BoundedStub(chunks: Array(repeating: Data(repeating: 7, count: 1024), count: 100))
        let stopped = expectation(description: "chunk rejection cancels")
        stub.onStop = { stopped.fulfill() }
        let url = stub.install()
        defer { stub.uninstall(url) }
        do {
            _ = try await transport().read(URLRequest(url: url), budget: .init(maxBytes: 1024))
            XCTFail("stream must fail at first excess chunk")
        } catch let error as HTTPTransportError {
            guard case .bodyTooLarge(let limit, let received) = error else { return XCTFail("unexpected \(error)") }
            XCTAssertEqual(limit, 1024)
            XCTAssertGreaterThan(received, limit)
            XCTAssertLessThanOrEqual(received, stub.deliveredBytes)
        }
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertLessThan(stub.deliveredBytes, 100 * 1024)
    }

    func testCancellationCancelsActiveTaskAndPreservesCancellation() async throws {
        let stub = BoundedStub(chunks: [], completes: false)
        let started = expectation(description: "request started")
        let stopped = expectation(description: "cancel reached producer")
        stub.onStart = { started.fulfill() }
        stub.onStop = { stopped.fulfill() }
        let url = stub.install()
        defer { stub.uninstall(url) }
        let transport = transport()
        let task = Task { try await transport.read(URLRequest(url: url), budget: .init(maxBytes: 10)) }
        await fulfillment(of: [started], timeout: 2)
        task.cancel()
        do { _ = try await task.value; XCTFail("cancelled read succeeded") }
        catch { XCTAssertTrue(error is CancellationError || (error as? URLError)?.code == .cancelled) }
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertEqual(stub.stopCount, 1)
    }

    func testAlreadyCancelledReadDoesNotStartRequest() async throws {
        let stub = BoundedStub(chunks: [])
        let url = stub.install()
        defer { stub.uninstall(url) }
        let transport = transport()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await transport.read(URLRequest(url: url), budget: .init(maxBytes: 10))
        }
        do { _ = try await task.value; XCTFail("pre-cancelled read succeeded") }
        catch is CancellationError { }
        XCTAssertTrue(stub.requests.isEmpty)
    }

    func testDeadlineCancelsEvenWhenServerNeverCompletes() async throws {
        let stub = BoundedStub(chunks: [Data("a".utf8)], completes: false)
        let stopped = expectation(description: "deadline cancels producer")
        stub.onStop = { stopped.fulfill() }
        let url = stub.install()
        defer { stub.uninstall(url) }
        let clock = ContinuousClock()
        let start = clock.now
        do {
            _ = try await transport().read(URLRequest(url: url), budget: .init(maxBytes: 10, deadline: .milliseconds(80)))
            XCTFail("unfinished body must reach deadline")
        } catch let error as HTTPTransportError { XCTAssertEqual(error, .deadlineExceeded) }
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertLessThan(start.duration(to: clock.now), .seconds(2))
    }

    func testCancellationCompletionAndLimitRacesSettleExactlyOnce() async throws {
        let transport = transport()
        for index in 0..<80 {
            let stub = BoundedStub(chunks: [Data("ab".utf8)], interval: 0.0001)
            let url = stub.install()
            let started = expectation(description: "race request started")
            stub.onStart = { started.fulfill() }
            let task = Task { try await transport.read(URLRequest(url: url), budget: .init(maxBytes: index % 2 == 0 ? 1 : 2)) }
            await fulfillment(of: [started], timeout: 2)
            if index % 3 == 0 { task.cancel() }
            else { DispatchQueue.global().asyncAfter(deadline: .now() + 0.0002) { task.cancel() } }
            do {
                let result = try await task.value
                XCTAssertEqual(result.data.count, 2)
                XCTAssertEqual(index % 2, 1)
            } catch let error as HTTPTransportError {
                XCTAssertEqual(error, .bodyTooLarge(limit: 1, receivedBytes: 2))
            } catch {
                XCTAssertTrue(error is CancellationError || (error as? URLError)?.code == .cancelled)
            }
            stub.uninstall(url)
        }
    }

    func testNonHTTPResponseIsRejectedAndCancelled() async throws {
        let stub = BoundedStub(chunks: [], completes: false, nonHTTP: true)
        let stopped = expectation(description: "non HTTP cancels producer")
        stub.onStop = { stopped.fulfill() }
        let url = stub.install()
        defer { stub.uninstall(url) }
        do { _ = try await transport().read(URLRequest(url: url), budget: .init(maxBytes: 10)); XCTFail("non HTTP") }
        catch let error as HTTPTransportError { XCTAssertEqual(error, .nonHTTPResponse) }
        await fulfillment(of: [stopped], timeout: 2)
    }

    func testURLSessionTimeoutAndCancellationErrorsStayTyped() async throws {
        for code: URLError.Code in [.timedOut, .cancelled] {
            let stub = BoundedStub(chunks: [], failure: URLError(code))
            let url = stub.install()
            defer { stub.uninstall(url) }
            do { _ = try await transport().read(URLRequest(url: url), budget: .init(maxBytes: 10)); XCTFail("URL error") }
            catch let error as URLError { XCTAssertEqual(error.code, code) }
        }
    }

    func testFourPurposesUseIndependentEphemeralSessionsAndStripExternalPAT() async throws {
        let hub = NetworkSessionFactory.makeHTTPTransport(protocolClasses: [BoundedStubProtocol.self])
        let api = transport(.gitHubAPI)
        let raw = transport(.gitHubRaw)
        let artifact = transport()
        let sessions = [hub.session, api.session, raw.session, artifact.session]
        XCTAssertEqual(Set(sessions.map(ObjectIdentifier.init)).count, 4)
        for session in sessions {
            let configuration = session.configuration
            XCTAssertNil(configuration.urlCache)
            XCTAssertNil(configuration.httpCookieStorage)
            XCTAssertNil(configuration.urlCredentialStorage)
            XCTAssertFalse(configuration.httpShouldSetCookies)
            XCTAssertEqual(configuration.timeoutIntervalForRequest, 30)
        }
        for session in [api.session, raw.session, artifact.session] {
            XCTAssertEqual(session.configuration.timeoutIntervalForResource, 120)
        }
        for (host, reader) in [("api.github.com", api), ("raw.githubusercontent.com", raw), ("objects.example.test", artifact)] {
            let stub = BoundedStub(chunks: [])
            let url = stub.install(host: host)
            defer { stub.uninstall(url) }
            var request = URLRequest(url: url)
            request.setValue("Bearer hub-pat", forHTTPHeaderField: "Authorization")
            request.setValue("secret", forHTTPHeaderField: "Cookie")
            request.setValue("proxy-secret", forHTTPHeaderField: "Proxy-Authorization")
            _ = try await reader.read(request, budget: .init(maxBytes: 10))
            let sent = try XCTUnwrap(stub.requests.first)
            for header in ["Authorization", "Cookie", "Proxy-Authorization"] {
                XCTAssertNil(sent.value(forHTTPHeaderField: header))
            }
        }
        let stub = BoundedStub(chunks: [])
        let url = stub.install(host: "hub.test")
        defer { stub.uninstall(url) }
        var request = URLRequest(url: url)
        request.setValue("Bearer hub-pat", forHTTPHeaderField: "Authorization")
        _ = try await hub.send(request)
        XCTAssertEqual(stub.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer hub-pat")
        hub.session.invalidateAndCancel()
    }

    func testHubAPIClientAndLegacyTransportPreserveCancellationWithoutArtifactBudget() async throws {
        for error: any Error & Sendable in [CancellationError(), URLError(.cancelled)] {
            let client = HubAPIClient(baseURL: URL(string: "https://hub.test")!, bearerToken: "pat", transport: CancelledTransport(error: error))
            do { _ = try await client.me(); XCTFail("cancelled Hub read succeeded") }
            catch { XCTAssertTrue(error is CancellationError || (error as? URLError)?.code == .cancelled) }
        }
        let stub = BoundedStub(chunks: [], failure: URLError(.cancelled))
        let url = stub.install(host: "hub.test")
        defer { stub.uninstall(url) }
        let legacy = NetworkSessionFactory.makeHTTPTransport(protocolClasses: [BoundedStubProtocol.self])
        defer { legacy.session.invalidateAndCancel() }
        do { _ = try await legacy.send(URLRequest(url: url)); XCTFail("cancelled legacy read") }
        catch let error as URLError { XCTAssertEqual(error.code, .cancelled) }
    }

    func testProductionHubNetworkFailureRetainsSafeReasonCode() async throws {
        let stub = BoundedStub(chunks: [], failure: URLError(.timedOut))
        let url = URL(string: "https://hub.test/api/v1/me")!
        stub.install(at: url)
        defer { stub.uninstall(url) }
        let transport = NetworkSessionFactory.makeHTTPTransport(protocolClasses: [BoundedStubProtocol.self])
        defer { transport.session.invalidateAndCancel() }
        let client = HubAPIClient(baseURL: URL(string: "https://hub.test")!, bearerToken: "pat", transport: transport)
        do { _ = try await client.me(); XCTFail("network timeout") }
        catch let error as HTTPTransportError { XCTAssertEqual(error, .network(.timedOut)) }
        XCTAssertEqual(stub.requests.count, 1)
    }

    func testInvalidBudgetsAndExternalInsecureOrCredentialURLsNeverStart() async throws {
        for budget in [HTTPReadBudget(maxBytes: -1), .init(maxBytes: 10, deadline: .zero)] {
            do { _ = try await transport().read(URLRequest(url: URL(string: "https://objects.test")!), budget: budget); XCTFail("invalid budget") }
            catch let error as HTTPTransportError { XCTAssertEqual(error, .invalidBudget) }
        }
        for url in ["http://objects.test/file", "https://user:password@objects.test/file"] {
            do { _ = try await transport().read(URLRequest(url: URL(string: url)!), budget: .init(maxBytes: 1)); XCTFail("invalid URL") }
            catch let error as HTTPTransportError { XCTAssertEqual(error, .disallowedURL) }
        }
    }

    func testGitHubSourceUsesRealInjectedTransportAndIndependentTreeBudget() async throws {
        let owner = UUID().uuidString
        let treeURL = URL(string: "https://api.github.com/repos/\(owner)/repo/git/trees/main?recursive=1")!
        let rawURL = URL(string: "https://raw.githubusercontent.com/\(owner)/repo/main/skill/SKILL.md")!
        let body = try JSONSerialization.data(withJSONObject: ["tree": [
            ["path": "unrelated/" + String(repeating: "x", count: 1_048_577), "mode": "100644", "type": "blob"],
            ["path": "skill/SKILL.md", "mode": "100644", "type": "blob"]
        ], "truncated": false])
        let tree = BoundedStub(chunks: [body])
        let raw = BoundedStub(chunks: [Data("---\nname: skill\ndescription: sample\n---\nbody\n".utf8)])
        tree.install(at: treeURL)
        raw.install(at: rawURL)
        defer { tree.uninstall(treeURL); raw.uninstall(rawURL) }
        let source = GitHubHTTPSRepositorySource(apiTransport: transport(.gitHubAPI), rawTransport: transport(.gitHubRaw))
        let draft = try await GitHubSkillImporter.importPackage(urlString: "https://github.com/\(owner)/repo/tree/main/skill", source: source)
        XCTAssertEqual(draft.files.map(\.relativePath), ["SKILL.md"])
        XCTAssertEqual(tree.requests.count, 1)
        XCTAssertEqual(raw.requests.count, 1)
        XCTAssertGreaterThan(tree.deliveredBytes, HTTPReadBudget.gitHubBlob.maxBytes)
        XCTAssertEqual(tree.requests.first?.value(forHTTPHeaderField: "Accept"), "application/vnd.github+json")
        XCTAssertNil(raw.requests.first?.value(forHTTPHeaderField: "Authorization"))
    }

    func testGitHubTreeAndBlobOverrunCancelAtTheirOwnBudgets() async throws {
        for isTree in [true, false] {
            let owner = UUID().uuidString
            let limit = isTree ? HTTPReadBudget.gitHubTree.maxBytes : HTTPReadBudget.gitHubBlob.maxBytes
            let url = URL(string: isTree
                ? "https://api.github.com/repos/\(owner)/repo/git/trees/main?recursive=1"
                : "https://raw.githubusercontent.com/\(owner)/repo/main/SKILL.md")!
            let stub = BoundedStub(chunks: [Data(repeating: 65, count: limit)] + Array(repeating: Data(repeating: 65, count: 65_536), count: 20))
            let stopped = expectation(description: "GitHub overrun cancels")
            stub.onStop = { stopped.fulfill() }
            stub.install(at: url)
            defer { stub.uninstall(url) }
            let source = GitHubHTTPSRepositorySource(apiTransport: transport(.gitHubAPI), rawTransport: transport(.gitHubRaw))
            do {
                if isTree { _ = try await source.tree(owner: owner, repo: "repo", ref: "main") }
                else { _ = try await source.blobText(owner: owner, repo: "repo", ref: "main", path: "SKILL.md") }
                XCTFail("GitHub body overrun")
            } catch let error as HTTPTransportError {
                guard case .bodyTooLarge(let actualLimit, let received) = error else { return XCTFail("unexpected \(error)") }
                XCTAssertEqual(actualLimit, limit)
                XCTAssertGreaterThan(received, limit)
                XCTAssertLessThanOrEqual(received, stub.deliveredBytes)
            }
            await fulfillment(of: [stopped], timeout: 2)
            XCTAssertLessThan(stub.deliveredBytes, limit + 20 * 65_536)
            XCTAssertEqual(stub.stopCount, 1)
        }
    }

    func testGitHubRateLimitMetadataIsPreservedWithoutRetry() async throws {
        let owner = UUID().uuidString
        let url = URL(string: "https://api.github.com/repos/\(owner)/repo/git/trees/main?recursive=1")!
        let stub = BoundedStub(status: 429, headers: ["Retry-After": "7", "X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1234"], chunks: [Data(#"{"message":"rate limited"}"#.utf8)])
        stub.install(at: url)
        defer { stub.uninstall(url) }
        let source = GitHubHTTPSRepositorySource(apiTransport: transport(.gitHubAPI), rawTransport: transport(.gitHubRaw))
        do { _ = try await source.tree(owner: owner, repo: "repo", ref: "main"); XCTFail("rate limit") }
        catch let error as GitHubHTTPError {
            XCTAssertEqual(error.status, 429)
            XCTAssertEqual(error.retryAfter, "7")
            XCTAssertEqual(error.rateLimitRemaining, "0")
            XCTAssertEqual(error.rateLimitReset, "1234")
            XCTAssertTrue(error.message.contains("rate limited"))
        }
        XCTAssertEqual(stub.requests.count, 1)
    }

    func testGitHubCancellationStaysCancellation() async throws {
        let source = GitHubHTTPSRepositorySource(apiTransport: CancelledBoundedTransport(), rawTransport: CancelledBoundedTransport())
        do { _ = try await source.tree(owner: "owner", repo: "repo", ref: "main"); XCTFail("cancel") }
        catch is CancellationError { }
        do { _ = try await source.blobText(owner: "owner", repo: "repo", ref: "main", path: "file"); XCTFail("cancel") }
        catch is CancellationError { }
    }

    func testGitHubAuthenticatedSourceUsesBearerTokenAndContentsAPI() async throws {
        let owner = UUID().uuidString
        let treeURL = URL(string: "https://api.github.com/repos/\(owner)/private-repo/git/trees/main?recursive=1")!
        let contentsURL = URL(string: "https://api.github.com/repos/\(owner)/private-repo/contents/skill/SKILL.md?ref=main")!
        let rawURL = URL(string: "https://raw.githubusercontent.com/\(owner)/private-repo/main/skill/SKILL.md")!
        let body = try JSONSerialization.data(withJSONObject: ["tree": [
            ["path": "skill/SKILL.md", "mode": "100644", "type": "blob"]
        ], "truncated": false])
        let tree = BoundedStub(chunks: [body])
        let contents = BoundedStub(chunks: [Data("---\nname: skill\ndescription: private sample\n---\nsecret body\n".utf8)])
        let raw = BoundedStub(chunks: [Data("must-not-be-called".utf8)])
        tree.install(at: treeURL)
        contents.install(at: contentsURL)
        raw.install(at: rawURL)
        defer { tree.uninstall(treeURL); contents.uninstall(contentsURL); raw.uninstall(rawURL) }

        let source = GitHubHTTPSRepositorySource(
            apiTransport: transport(.gitHubAuthenticatedAPI),
            rawTransport: transport(.gitHubRaw),
            bearerToken: "  ghp_example_private_token  "
        )
        let draft = try await GitHubSkillImporter.importPackage(
            urlString: "https://github.com/\(owner)/private-repo/tree/main/skill",
            source: source
        )
        XCTAssertEqual(draft.files.map(\.relativePath), ["SKILL.md"])
        XCTAssertEqual(draft.description, "private sample")
        XCTAssertEqual(tree.requests.count, 1)
        XCTAssertEqual(contents.requests.count, 1)
        XCTAssertTrue(raw.requests.isEmpty, "Authenticated fetch must use api.github.com contents API, never raw.githubusercontent.com")

        let treeReq = try XCTUnwrap(tree.requests.first)
        XCTAssertEqual(treeReq.value(forHTTPHeaderField: "Authorization"), "Bearer ghp_example_private_token")
        XCTAssertEqual(treeReq.value(forHTTPHeaderField: "Accept"), "application/vnd.github+json")
        XCTAssertEqual(treeReq.value(forHTTPHeaderField: "X-GitHub-Api-Version"), "2022-11-28")

        let contentsReq = try XCTUnwrap(contents.requests.first)
        XCTAssertEqual(contentsReq.value(forHTTPHeaderField: "Authorization"), "Bearer ghp_example_private_token")
        XCTAssertEqual(contentsReq.value(forHTTPHeaderField: "Accept"), "application/vnd.github.raw+json")
        XCTAssertEqual(contentsReq.value(forHTTPHeaderField: "X-GitHub-Api-Version"), "2022-11-28")
    }

    func testGitHubAuthenticatedPurposeEnforcesOriginAndStripsNonAuthHeaders() async throws {
        let authAPI = transport(.gitHubAuthenticatedAPI)
        for disallowed in [
            "http://api.github.com/repos/a/b",
            "https://api.github.com:8443/repos/a/b",
            "https://raw.githubusercontent.com/a/b/main/SKILL.md",
            "https://evil.example.test/repos/a/b"
        ] {
            var req = URLRequest(url: URL(string: disallowed)!)
            req.setValue("Bearer ghp_token", forHTTPHeaderField: "Authorization")
            do {
                _ = try await authAPI.read(req, budget: .init(maxBytes: 10))
                XCTFail("disallowed URL \(disallowed) must be rejected")
            } catch let error as HTTPTransportError {
                XCTAssertEqual(error, .disallowedURL)
            }
        }

        let stub = BoundedStub(chunks: [Data("{}".utf8)])
        let url = stub.install(host: "api.github.com")
        defer { stub.uninstall(url) }
        var req = URLRequest(url: url)
        req.setValue("Bearer ghp_token", forHTTPHeaderField: "Authorization")
        req.setValue("idem-1", forHTTPHeaderField: "Idempotency-Key")
        req.setValue("cookie=1", forHTTPHeaderField: "Cookie")
        req.setValue("proxy-secret", forHTTPHeaderField: "Proxy-Authorization")
        _ = try await authAPI.read(req, budget: .init(maxBytes: 10))
        let sent = try XCTUnwrap(stub.requests.first)
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Authorization"), "Bearer ghp_token")
        XCTAssertNil(sent.value(forHTTPHeaderField: "Idempotency-Key"))
        XCTAssertNil(sent.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(sent.value(forHTTPHeaderField: "Proxy-Authorization"))

        // Verify redirect policy retains auth only on same origin and strips it on cross-origin redirects.
        let allowedOther = HTTPOrigin(URL(string: "https://objects.githubusercontent.com")!)!
        let policy = NetworkSessionPolicy(purpose: .gitHubAuthenticatedAPI, allowedRedirectOrigins: [allowedOther])
        var initial = URLRequest(url: URL(string: "https://api.github.com/repos/a/b")!)
        initial.setValue("Bearer ghp_token", forHTTPHeaderField: "Authorization")
        var chain = HTTPRedirectChain(policy: policy, request: initial)
        let sameOrigin = try chain.follow(
            URLRequest(url: URL(string: "https://api.github.com/repositories/123")!),
            from: initial.url!
        )
        XCTAssertEqual(sameOrigin.value(forHTTPHeaderField: "Authorization"), "Bearer ghp_token")
        let crossOrigin = try chain.follow(
            URLRequest(url: URL(string: "https://objects.githubusercontent.com/blob/123")!),
            from: sameOrigin.url!
        )
        XCTAssertNil(crossOrigin.value(forHTTPHeaderField: "Authorization"))
    }
}

private struct CancelledTransport: HTTPTransport {
    let error: any Error & Sendable
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw error }
}

private struct CancelledBoundedTransport: BoundedHTTPTransport {
    func read(_ request: URLRequest, budget: HTTPReadBudget) async throws -> BoundedHTTPResponse { throw CancellationError() }
}

/// In-process URLProtocol fixtures; all access is scoped to a unique URL and no real service is used.
private final class BoundedStub: @unchecked Sendable {
    let status: Int
    let headers: [String: String]
    let chunks: [Data]
    let completes: Bool
    let nonHTTP: Bool
    let interval: Double
    let failure: URLError?
    var onStart: (@Sendable () -> Void)?
    var onStop: (@Sendable () -> Void)?
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private var bytes = 0
    private var stops = 0
    var requests: [URLRequest] { lock.withLock { recorded } }
    var deliveredBytes: Int { lock.withLock { bytes } }
    var stopCount: Int { lock.withLock { stops } }

    init(status: Int = 200, headers: [String: String] = [:], chunks: [Data], completes: Bool = true, nonHTTP: Bool = false, interval: Double = 0.02, failure: URLError? = nil) {
        self.status = status; self.headers = headers; self.chunks = chunks; self.completes = completes
        self.nonHTTP = nonHTTP; self.interval = interval; self.failure = failure
    }

    func install(host: String = "objects.test") -> URL {
        let url = URL(string: "https://\(host)/\(UUID().uuidString)")!
        install(at: url)
        return url
    }
    func install(at url: URL) { BoundedStubProtocol.registry.lock.withLock { BoundedStubProtocol.registry.entries[url.absoluteString] = self } }
    func uninstall(_ url: URL) { _ = BoundedStubProtocol.registry.lock.withLock { BoundedStubProtocol.registry.entries.removeValue(forKey: url.absoluteString) } }
    func started(_ request: URLRequest) { lock.withLock { recorded.append(request) }; onStart?() }
    func delivered(_ count: Int) { lock.withLock { bytes += count } }
    func stopped() { lock.withLock { stops += 1 }; onStop?() }
}

private final class BoundedStubProtocol: URLProtocol, @unchecked Sendable {
    final class Registry: @unchecked Sendable {
        let lock = NSLock()
        var entries: [String: BoundedStub] = [:]
    }
    static let registry = Registry()
    private let queue = DispatchQueue(label: "rr03.bounded-stub")
    private let lock = NSLock()
    private var stopped = false
    private var script: BoundedStub?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url,
              let script = Self.registry.lock.withLock({ Self.registry.entries[url.absoluteString] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable)); return
        }
        lock.withLock { self.script = script }
        script.started(request)
        let response: URLResponse = script.nonHTTP
            ? URLResponse(url: url, mimeType: nil, expectedContentLength: -1, textEncodingName: nil)
            : HTTPURLResponse(url: url, statusCode: script.status, httpVersion: "HTTP/1.1", headerFields: script.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        pump(script, index: 0)
    }

    private func pump(_ script: BoundedStub, index: Int) {
        queue.asyncAfter(deadline: .now() + script.interval) { [self] in
            guard !lock.withLock({ stopped }) else { return }
            if index < script.chunks.count {
                let data = script.chunks[index]
                script.delivered(data.count)
                client?.urlProtocol(self, didLoad: data)
                pump(script, index: index + 1)
            } else if let failure = script.failure {
                client?.urlProtocol(self, didFailWithError: failure)
            } else if script.completes {
                client?.urlProtocolDidFinishLoading(self)
            }
        }
    }

    override func stopLoading() {
        let script = lock.withLock { () -> BoundedStub? in
            guard !stopped else { return nil }
            stopped = true
            return self.script
        }
        script?.stopped()
    }
}
