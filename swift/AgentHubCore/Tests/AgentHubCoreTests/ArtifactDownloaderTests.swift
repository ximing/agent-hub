import AgentHubContract
import AgentHubCore
import CryptoKit
import Foundation
import Network
import XCTest

final class ArtifactDownloaderTests: XCTestCase {
    private let operationID = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
    private let instant = Date(timeIntervalSince1970: 1_893_456_000) // 2030-01-01T00:00:00Z

    func testFileContentHashAndImmutableIdentity() async throws {
        let vector = try vectors()[0]
        let expectation = try expectation(digest: vector.digest)
        let ticket = try ticket(digest: vector.digest)
        XCTAssertNotEqual(vector.digest, hash(Data(vector.rawJSON.utf8)))
        let result = try await downloader(raw: vector.rawJSON).download(expectation: expectation, ticket: ticket)
        XCTAssertEqual(result.content, .file(Data("hello\n".utf8)))
        XCTAssertEqual(result.expectation.planID.raw, "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb")
        XCTAssertEqual(result.expectation.planDigest, expectation.planDigest)
        XCTAssertEqual(result.expectation.operationID.raw, operationID)
        XCTAssertEqual(result.expectation.adapterDigest, expectation.adapterDigest)
        XCTAssertEqual(result.ticket.artifactId, expectation.artifactID)
        XCTAssertEqual(result.ticket.revisionId, ticket.revisionId)
    }

    func testRawJSONHashCannotStandInForContent() async throws {
        let vector = try vectors()[0]
        await reject(raw: vector.rawJSON, digest: vector.wireDigest, error: .digestMismatch)
    }

    func testUnicodeTreeUsesRawPathsAndUTF16Order() async throws {
        let vector = try vectors()[1]
        let result = try await downloader(raw: vector.rawJSON).download(
            expectation: expectation(digest: vector.digest, kind: "replaceManagedDirectory"), ticket: ticket(digest: vector.digest))
        guard case let .tree(files) = result.content else { return XCTFail("tree expected") }
        XCTAssertEqual(files.count, 3)
        XCTAssertTrue(files.contains { Array($0.relativePath.utf8) == Array("e\u{301}.txt".utf8) })
        XCTAssertTrue(files.contains { $0.relativePath == "😀.txt" && $0.bytes == Data("non BMP".utf8) })
        let entries = files.map { ArtifactTreeDigestEntry(path: $0.relativePath, text: String(decoding: $0.bytes, as: UTF8.self)) }
        XCTAssertEqual(ContractCanonical.artifactTreeDigestV1(entries), vector.digest)
    }

    func testCanonicalEquivalentPathFoldingRejectsRatherThanDeploying() async throws {
        let vector = try vectors()[2]
        await reject(raw: vector.rawJSON, digest: vector.digest, kind: "replaceManagedDirectory", error: .digestMismatch)
    }

    func testCompleteFrozenRevisionSetAcceptsSecondOwner() async throws {
        let digest = hash(Data("x".utf8))
        let expectation = try expectation(digest: digest)
        XCTAssertEqual(expectation.resolvedRevisionIDs.count, 2)
        let ticket = try ticket(digest: digest, changes: ["revisionId": "44444444-4444-4444-8444-444444444444"])
        let result = try await downloader(raw: #"{"layout":"file","text":"x"}"#).download(expectation: expectation, ticket: ticket)
        XCTAssertEqual(result.ticket.revisionId, ticket.revisionId)
    }

    func testOperationSubsetDoesNotBorrowFirstOwner() async throws {
        let digest = hash(Data("x".utf8))
        let expectation = try expectation(digest: digest, operationChanges: ["ownerIds": ["15151515-1515-4151-8151-151515151515"]])
        XCTAssertEqual(expectation.resolvedRevisionIDs.map(\.raw), ["44444444-4444-4444-8444-444444444444"])
        do {
            _ = try await downloader(raw: "").download(expectation: expectation, ticket: ticket(digest: digest))
            XCTFail("must reject first owner's revision")
        } catch { XCTAssertEqual(error as? ArtifactValidationError, .ticketRevisionMismatch) }
    }

    func testMissingAndDuplicateOwnerReferencesReject() throws {
        for ids in [
            ["77777777-7777-4777-8777-777777777777", "99999999-9999-4999-8999-999999999999"],
            ["77777777-7777-4777-8777-777777777777", "77777777-7777-4777-8777-777777777777"],
        ] {
            XCTAssertThrowsError(try expectation(operationChanges: ["ownerIds": ids])) {
                XCTAssertEqual($0 as? ArtifactValidationError, .invalidFrozenPlan)
            }
        }
    }

    func testDuplicateOwnerSetAndOperationIdentityReject() throws {
        var object = try planObject()
        var owners = object["ownerSet"] as! [[String: Any]]
        owners.append(owners[0]); object["ownerSet"] = owners
        object["ownerSetDigest"] = ContractCanonical.ownerSetDigest(owners.map {
            OwnerSetDigestInput(ownerId: $0["ownerId"] as! String, generation: $0["generation"] as! String,
                resolvedRevisionId: $0["resolvedRevisionId"] as! String, digest: $0["digest"] as! String, semantics: $0["semantics"] as! String)
        })
        XCTAssertThrowsError(try FrozenArtifactExpectation(plan: decodePlan(object), operationID: operationID)) {
            XCTAssertEqual($0 as? ArtifactValidationError, .invalidFrozenPlan)
        }
        object = try planObject()
        var operations = object["operations"] as! [[String: Any]]
        operations.append(operations[0]); object["operations"] = operations
        XCTAssertThrowsError(try FrozenArtifactExpectation(plan: decodePlan(object), operationID: operationID))
    }

    func testUnselectedOperationStillRequiresValidOwnerReferences() throws {
        var object = try planObject()
        var operations = object["operations"] as! [[String: Any]]
        operations[1]["ownerIds"] = ["99999999-9999-4999-8999-999999999999"]
        object["operations"] = operations
        XCTAssertThrowsError(try FrozenArtifactExpectation(plan: decodePlan(object), operationID: operationID))
    }

    func testIncompletePlanAndWrongOwnerSetDigestRejectDuringContractDecoding() throws {
        var object = try planObject(); object.removeValue(forKey: "generations")
        XCTAssertThrowsError(try decodePlan(object))
        object = try planObject(); object["ownerSetDigest"] = String(repeating: "0", count: 64)
        XCTAssertThrowsError(try decodePlan(object))
    }

    func testAbsentArtifactOutputAdapterAndUnknownOperationReject() throws {
        for field in ["artifactId", "outputDigest", "adapterDigest"] {
            XCTAssertThrowsError(try expectation(operationChanges: [field: NSNull()]))
        }
        XCTAssertThrowsError(try FrozenArtifactExpectation(plan: decodePlan(planObject()), operationID: "missing"))
        for kind in ["upsertCodexPresetKeys", "createSkillSymlink", "addAntigravityManifestEntry", "futureOperation"] {
            XCTAssertThrowsError(try expectation(kind: kind)) {
                XCTAssertEqual($0 as? ArtifactValidationError, .unsupportedOperation)
            }
        }
    }

    func testTicketArtifactRevisionAndDigestBindingBeforeRead() async throws {
        let expectation = try expectation()
        for (changes, failure) in [
            (["artifactId": "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"], ArtifactValidationError.ticketArtifactMismatch),
            (["revisionId": "99999999-9999-4999-8999-999999999999"], .ticketRevisionMismatch),
            (["digest": String(repeating: "0", count: 64)], .digestMismatch),
        ] {
            let transport = ArtifactReadStub { _, _ in XCTFail("must reject before transport"); throw CancellationError() }
            do {
                _ = try await ArtifactDownloader(transport: transport, now: { self.instant }).download(expectation: expectation, ticket: ticket(changes: changes))
                XCTFail("must refuse")
            } catch { XCTAssertEqual(error as? ArtifactValidationError, failure) }
        }
    }

    func testPlanAndTicketExpiryAtBoundaryBeforeRead() async throws {
        let transport = ArtifactReadStub { _, _ in XCTFail("expired request must not be sent"); throw CancellationError() }
        let downloader = ArtifactDownloader(transport: transport, now: { self.instant })
        for (planExpiry, changes, failure) in [
            ("2030-01-01T00:00:00Z", [String: String](), ArtifactValidationError.expiredPlan),
            ("2030-01-02T00:00:00Z", ["expiresAt": "2030-01-01T00:00:00Z"], .expiredTicket),
        ] {
            do {
                _ = try await downloader.download(expectation: expectation(expiry: planExpiry), ticket: ticket(changes: changes))
                XCTFail("boundary expired")
            } catch { XCTAssertEqual(error as? ArtifactValidationError, failure) }
        }
    }

    func testExpirationDuringReceiveRejectsBothPlanAndTicket() async throws {
        for isPlan in [true, false] {
            let clock = ArtifactTestClock(instant)
            let raw = #"{"layout":"file","text":"hello\n"}"#
            let transport = ArtifactReadStub { request, _ in
                clock.advance(3600)
                return self.response(request, raw: raw)
            }
            let expectation = try expectation(expiry: isPlan ? "2030-01-01T00:30:00Z" : "2030-01-02T00:00:00Z")
            do {
                _ = try await ArtifactDownloader(transport: transport, now: { clock.read() }).download(expectation: expectation, ticket: ticket())
                XCTFail("must recheck after receive")
            } catch { XCTAssertEqual(error as? ArtifactValidationError, isPlan ? .expiredPlan : .expiredTicket) }
        }
    }

    func testMutuallyExclusiveTypedEnvelopeShape() async {
        for raw in [
            #"{"layout":"file","text":"hello\n","files":{}}"#,
            #"{"layout":"file","text":"hello\n","files":null}"#,
            #"{"layout":"tree","files":{},"text":null}"#,
            #"{"layout":"tree","files":{"a":12}}"#,
            #"{"layout":"file","text":null}"#, #"{"layout":"file"}"#,
            #"{"layout":"raw","text":"hello\n"}"#, #"{"layout":"file","text":"hello\n","extra":1}"#,
            "hello\n", "[]", "null",
        ] { await reject(raw: raw, error: .invalidEnvelope) }
    }

    func testFileAndTreeMustMatchOperation() async throws {
        await reject(raw: #"{"layout":"tree","files":{}}"#, error: .layoutMismatch)
        await reject(raw: #"{"layout":"file","text":"hello\n"}"#, kind: "replaceManagedDirectory", error: .layoutMismatch)
    }

    func testTraversalAbsoluteAndCollidingPathsReject() async throws {
        for path in ["", "/root", "../a", "a/../b", "a//b", "a/./b", "a/", "a\\b", "C:/file", "a\0b", "a\nb"] {
            let data = try JSONSerialization.data(withJSONObject: ["layout": "tree", "files": [path: "x"]])
            await reject(raw: String(decoding: data, as: UTF8.self), kind: "replaceManagedDirectory", error: .invalidPath)
        }
        await reject(raw: #"{"layout":"tree","files":{"a":"x","a/b":"y"}}"#, kind: "replaceManagedDirectory", error: .invalidPath)
    }

    func testWireAndDecodedBudgetsAreDistinctTypedUnsupported() async throws {
        let vector = try vectors()[0]
        await reject(raw: vector.rawJSON, limits: .init(envelopeBytes: 2), error: .unsupported(.envelopeBytes(limit: 2)))
        await reject(raw: vector.rawJSON, limits: .init(fileBytes: 5), error: .unsupported(.fileBytes(limit: 5)))
        await reject(raw: vector.rawJSON, limits: .init(totalBytes: 5), error: .unsupported(.totalBytes(limit: 5)))
        let raw = #"{"layout":"tree","files":{"a":"12","b":"34"}}"#
        await reject(raw: raw, kind: "replaceManagedDirectory", limits: .init(fileCount: 1), error: .unsupported(.fileCount(limit: 1)))
        await reject(raw: raw, kind: "replaceManagedDirectory", limits: .init(totalBytes: 3), error: .unsupported(.totalBytes(limit: 3)))
        await reject(raw: raw, limits: .init(fileBytes: 16_777_216), error: .unsupported(.invalidLimits))
        XCTAssertEqual(ArtifactValidationError.unsupported(.invalidLimits).code, "UNSUPPORTED")
    }

    func testDefaultSingleTotalAndCountBudgets() async throws {
        XCTAssertEqual(ArtifactLimits.initial.envelopeBytes, 67_108_864)
        let large = String(repeating: "x", count: 1_048_577)
        let raw = String(decoding: try JSONSerialization.data(withJSONObject: ["layout": "file", "text": large]), as: UTF8.self)
        await reject(raw: raw, error: .unsupported(.fileBytes(limit: 1_048_576)))
        var files = Dictionary(uniqueKeysWithValues: (0..<9).map { ("\($0).txt", String(repeating: "x", count: 1_048_576)) })
        var data = try JSONSerialization.data(withJSONObject: ["layout": "tree", "files": files])
        await reject(raw: String(decoding: data, as: UTF8.self), kind: "replaceManagedDirectory", error: .unsupported(.totalBytes(limit: 8_388_608)))
        files = Dictionary(uniqueKeysWithValues: (0..<201).map { ("\($0).txt", "") })
        data = try JSONSerialization.data(withJSONObject: ["layout": "tree", "files": files])
        await reject(raw: String(decoding: data, as: UTF8.self), kind: "replaceManagedDirectory", error: .unsupported(.fileCount(limit: 200)))
    }

    func testActualByteLimitAndTypedTransportBudgetErrors() async throws {
        for transportError in [HTTPTransportError.bodyTooLarge(limit: 10, receivedBytes: 11), .declaredBodyTooLarge(limit: 10, declaredBytes: 11)] {
            let transport = ArtifactReadStub { _, budget in
                XCTAssertEqual(budget.maxBytes, 10); XCTAssertEqual(budget.deadline, .seconds(3))
                throw transportError
            }
            do {
                _ = try await ArtifactDownloader(transport: transport, now: { self.instant }).download(
                    expectation: expectation(), ticket: ticket(), limits: .init(envelopeBytes: 10, deadline: .seconds(3)))
                XCTFail("must fail")
            } catch { XCTAssertEqual(error as? ArtifactValidationError, .unsupported(.envelopeBytes(limit: 10))) }
        }
    }

    func testCancellationRemainsTyped() async throws {
        for cancellation in [CancellationError() as any Error, URLError(.cancelled), HTTPTransportError.network(.cancelled)] {
            let transport = ArtifactReadStub { _, _ in throw cancellation }
            do {
                _ = try await ArtifactDownloader(transport: transport, now: { self.instant }).download(expectation: expectation(), ticket: ticket())
                XCTFail("must cancel")
            } catch {
                if cancellation is CancellationError { XCTAssertTrue(error is CancellationError) }
                else if cancellation is URLError { XCTAssertEqual((error as? URLError)?.code, .cancelled) }
                else { XCTAssertEqual(error as? HTTPTransportError, .network(.cancelled)) }
            }
        }
    }

    func testAllowedURLAndNoAmbientCredentials() async throws {
        let transport = ArtifactReadStub { request, budget in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Idempotency-Key"))
            XCTAssertEqual(budget.maxBytes, ArtifactLimits.initial.envelopeBytes)
            return self.response(request, raw: #"{"layout":"file","text":"hello\n"}"#)
        }
        _ = try await ArtifactDownloader(transport: transport, now: { self.instant }).download(expectation: expectation(), ticket: ticket())
        do {
            _ = try await ArtifactDownloader(transport: transport, now: { self.instant }).download(
                expectation: expectation(), ticket: ticket(changes: ["url": "http://objects.test/a"]))
            XCTFail("HTTPS required")
        } catch { XCTAssertEqual(error as? HTTPTransportError, .disallowedURL) }
    }

    func testHTTPFailureNeverReturnsPayload() async throws {
        let transport = ArtifactReadStub { request, _ in self.response(request, raw: "{}", status: 403) }
        do {
            _ = try await ArtifactDownloader(transport: transport, now: { self.instant }).download(expectation: expectation(), ticket: ticket())
            XCTFail("must fail")
        } catch { XCTAssertEqual(error as? ArtifactValidationError, .httpStatus(403)) }
    }

    func testExactTicketClientGETAndNoFallbackOnMissingEndpoint() async throws {
        let fixture = try sharedFixture()
        let ticketData = try JSONSerialization.data(withJSONObject: fixture["ticket"]!)
        let transport = ArtifactAPIStub { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/artifacts/aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa/download")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-pat")
            return (ticketData, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let client = HubAPIClient(baseURL: URL(string: "https://hub.test")!, bearerToken: "test-pat", transport: transport)
        let ticket = try await client.artifactDownloadTicket(artifactId: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa")
        XCTAssertEqual(ticket.artifactId.raw, "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa")
        let missing = ArtifactAPIStub { request in
            XCTAssertEqual(request.httpMethod, "GET", "no revision POST fallback")
            return (Data(#"{"error":{"code":"NOT_FOUND","message":"missing","details":null}}"#.utf8),
                    HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!)
        }
        do {
            _ = try await HubAPIClient(baseURL: client.baseURL, bearerToken: "test-pat", transport: missing)
                .artifactDownloadTicket(artifactId: ticket.artifactId.raw)
            XCTFail("must refuse missing route")
        } catch let HubClientError.http(server) { XCTAssertEqual(server.code, "NOT_FOUND") }
    }

    func testRealLoopbackTransportValidatesContentAndEnforcesWireBudget() async throws {
        let raw = try vectors()[0].rawJSON
        let server = try await ArtifactLoopback.start(body: Data(raw.utf8))
        defer { server.stop() }
        let transport = NetworkSessionFactory.makeBoundedTransport(purpose: .artifact, allowsInsecureHTTPForTesting: true)
        let downloader = ArtifactDownloader(transport: transport, now: { self.instant }, allowsInsecureHTTPForTesting: true)
        let ticket = try ticket(changes: ["url": server.url.absoluteString])
        let payload = try await downloader.download(expectation: expectation(), ticket: ticket)
        XCTAssertEqual(payload.content, .file(Data("hello\n".utf8)))
        do {
            _ = try await downloader.download(expectation: expectation(), ticket: ticket, limits: .init(envelopeBytes: 2))
            XCTFail("real Content-Length must enforce the budget")
        } catch { XCTAssertEqual(error as? ArtifactValidationError, .unsupported(.envelopeBytes(limit: 2))) }
        XCTAssertEqual(server.requests.count, 2)
        XCTAssertTrue(server.requests.allSatisfy { !$0.lowercased().contains("authorization:") && !$0.lowercased().contains("cookie:") })
    }

    private func reject(raw: String, digest: String? = nil, kind: String = "upsertManagedFile",
                        limits: ArtifactLimits = .initial, error expected: ArtifactValidationError,
                        file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await downloader(raw: raw).download(expectation: expectation(digest: digest, kind: kind), ticket: ticket(digest: digest), limits: limits)
            XCTFail("must reject", file: file, line: line)
        } catch { XCTAssertEqual(error as? ArtifactValidationError, expected, file: file, line: line) }
    }
    private func downloader(raw: String) -> ArtifactDownloader {
        ArtifactDownloader(transport: ArtifactReadStub { request, _ in self.response(request, raw: raw) }, now: { self.instant })
    }
    private func response(_ request: URLRequest, raw: String, status: Int = 200) -> BoundedHTTPResponse {
        let data = Data(raw.utf8)
        return .init(data: data, response: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, receivedBytes: data.count)
    }
    private func expectation(digest: String? = nil, kind: String = "upsertManagedFile", expiry: String = "2030-01-02T00:00:00Z",
                             operationChanges: [String: Any] = [:]) throws -> FrozenArtifactExpectation {
        var object = try planObject()
        object["expiresAt"] = expiry
        var operations = object["operations"] as! [[String: Any]]
        operations[0]["kind"] = kind
        operations[0]["outputDigest"] = try digest ?? vectors()[0].digest
        operations[0].merge(operationChanges) { _, new in new }
        object["operations"] = operations
        return try FrozenArtifactExpectation(plan: decodePlan(object), operationID: operationID)
    }
    private func ticket(digest: String? = nil, changes: [String: String] = [:]) throws -> ArtifactDownloadTicket {
        var object = try sharedFixture()["ticket"] as! [String: Any]
        if let digest { object["digest"] = digest }
        object.merge(changes) { _, new in new }
        return try JSONDecoder().decode(ArtifactDownloadTicket.self, from: JSONSerialization.data(withJSONObject: object))
    }
    private func decodePlan(_ object: [String: Any]) throws -> DeploymentPlan {
        try JSONDecoder().decode(DeploymentPlan.self, from: JSONSerialization.data(withJSONObject: object))
    }
    private func planObject() throws -> [String: Any] {
        let data = try Data(contentsOf: root.appendingPathComponent("tests/fixtures/contract/deployment-plan.json"))
        return (try JSONSerialization.jsonObject(with: data) as! [String: Any])["value"] as! [String: Any]
    }
    private func sharedFixture() throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("packages/dto/src/artifact-download.fixture"))) as! [String: Any]
    }
    private func vectors() throws -> [ArtifactVector] {
        let data = try Data(contentsOf: root.appendingPathComponent("packages/dto/src/artifact-download.fixture"))
        return try JSONDecoder().decode(ArtifactVectors.self, from: data).payloads
    }
    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
    private func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}

private struct ArtifactVectors: Decodable { let payloads: [ArtifactVector] }
private struct ArtifactVector: Decodable { let name: String; let rawJSON: String; let digest: String; let wireDigest: String }
private struct ArtifactReadStub: BoundedHTTPTransport {
    let handler: @Sendable (URLRequest, HTTPReadBudget) async throws -> BoundedHTTPResponse
    func read(_ request: URLRequest, budget: HTTPReadBudget) async throws -> BoundedHTTPResponse { try await handler(request, budget) }
}
private struct ArtifactAPIStub: HTTPTransport {
    let handler: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { try await handler(request) }
}
private final class ArtifactTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ value: Date) { self.value = value }
    func read() -> Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value.addTimeInterval(seconds) } }
}

extension ArtifactDownloaderTests: @unchecked Sendable {}

/// Local TCP only; no external bucket or service is contacted.
private final class ArtifactLoopback: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "rr04.artifact-loopback")
    private let lock = NSLock()
    private let body: Data
    private var ready = false
    private var connections: [NWConnection] = []
    private var recorded: [String] = []
    var requests: [String] { lock.withLock { recorded } }
    var url: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)/exact.bundle")! }

    private init(body: Data) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters, on: .any)
        self.body = body
    }
    static func start(body: Data) async throws -> ArtifactLoopback {
        let server = try ArtifactLoopback(body: body)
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
            server.listener.newConnectionHandler = { [weak server] connection in
                guard let server else { connection.cancel(); return }
                server.lock.withLock { server.connections.append(connection) }
                connection.start(queue: server.queue)
                server.receive(connection, data: Data())
            }
            server.listener.start(queue: server.queue)
        }
        return server
    }
    func stop() {
        listener.stateUpdateHandler = nil
        listener.newConnectionHandler = nil
        listener.cancel()
        let active = lock.withLock { let active = connections; connections = []; return active }
        for connection in active { connection.cancel() }
    }
    private func receive(_ connection: NWConnection, data: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] chunk, _, complete, error in
            guard let self else { connection.cancel(); return }
            var data = data
            if let chunk { data.append(chunk) }
            guard data.count <= 65_536 else { connection.cancel(); return }
            let request = String(decoding: data, as: UTF8.self)
            guard request.contains("\r\n\r\n") else {
                if complete || error != nil { connection.cancel() }
                else { self.receive(connection, data: data) }
                return
            }
            self.lock.withLock { self.recorded.append(request) }
            var response = Data("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(self.body.count)\r\nConnection: close\r\n\r\n".utf8)
            response.append(self.body)
            connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
