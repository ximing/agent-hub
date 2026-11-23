import AgentHubCore
import Foundation
import XCTest

final class HubAPIClientTests: XCTestCase {
    private let base = URL(string: "http://hub.test")!
    private let cursor = "999999999999999999999999999999"
    private let generation = "999999999999999999999999999999"
    private let digest = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    private let assetID = "22222222-2222-4222-8222-222222222222"
    private let revisionID = "33333333-3333-4333-8333-333333333333"

    func testHTTP404And409PreserveServerCode() async throws {
        let transport = ScriptTransport([
            { request in
                self.expect(request, method: "GET", path: HubAPIClient.Path.me)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer pat-1")
                return self.json(
                    request,
                    status: 404,
                    body: #"{"error":{"code":"NOT_FOUND","message":"Account is missing.","details":null}}"#
                )
            },
            { request in
                self.expect(request, method: "POST", path: HubAPIClient.Path.assetRevisions(self.assetID))
                return self.json(
                    request,
                    status: 409,
                    body: #"{"error":{"code":"CONFLICT","message":"Base revision changed.","details":{"baseRevisionId":"33333333-3333-4333-8333-333333333333"}}}"#
                )
            },
            { request in
                self.expect(request, method: "POST", path: HubAPIClient.Path.bindings)
                return self.json(
                    request,
                    status: 409,
                    body: #"{"error":{"code":"STALE_PLAN","message":"Plan generations no longer match.","details":{"planId":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"}}}"#
                )
            },
            { request in
                return self.json(
                    request,
                    status: 404,
                    body: #"{"error":{"code":"FUTURE_CODE","message":"Reserved for a newer server."}}"#
                )
            },
        ])
        let client = HubAPIClient(baseURL: base, bearerToken: "pat-1", transport: transport)

        do {
            _ = try await client.me()
            XCTFail("404 must not decode as success")
        } catch let HubClientError.http(server) {
            XCTAssertEqual(server.status, 404)
            XCTAssertEqual(server.code, "NOT_FOUND")
            XCTAssertEqual(server.codePreserved, .known(.NOT_FOUND))
            XCTAssertEqual(server.details, .null)
        }

        do {
            _ = try await client.createRevision(assetId: assetID, request: revisionRequest(baseRevisionId: revisionID))
            XCTFail("409 must not decode as a revision")
        } catch let HubClientError.conflict(server) {
            XCTAssertEqual(server.status, 409)
            XCTAssertEqual(server.code, "CONFLICT")
            XCTAssertEqual(server.codePreserved, .known(.CONFLICT))
            XCTAssertEqual(
                server.details,
                .object(["baseRevisionId": .string(revisionID)])
            )
        }

        do {
            _ = try await client.createBinding(bindingRequest())
            XCTFail("409 STALE_PLAN must not decode as a binding")
        } catch let HubClientError.conflict(server) {
            XCTAssertEqual(server.code, "STALE_PLAN")
            XCTAssertEqual(server.codePreserved, .known(.STALE_PLAN))
            XCTAssertNotEqual(server.code, "CONFLICT")
        }

        do {
            _ = try await client.me()
            XCTFail("unknown error code must not decode as success")
        } catch let HubClientError.http(server) {
            XCTAssertEqual(server.code, "FUTURE_CODE")
            XCTAssertEqual(server.codePreserved, .unknown("FUTURE_CODE"))
            XCTAssertNil(server.details)
        }
    }

    func testMalformedHTTPAndDecodeFailureAreNotSuccess() async throws {
        let transport = ScriptTransport([
            { request in self.json(request, status: 500, body: "{") },
            { request in self.json(request, status: 200, body: #"{"account":{}}"#) },
        ])
        let client = HubAPIClient(baseURL: base, bearerToken: "pat-1", transport: transport)
        do {
            _ = try await client.me()
            XCTFail("malformed HTTP must throw")
        } catch let HubClientError.malformedHTTP(status) {
            XCTAssertEqual(status, 500)
        }
        do {
            _ = try await client.me()
            XCTFail("undecodable 200 must throw")
        } catch HubClientError.decoding {
        } catch {
            XCTFail("expected decoding error, got \(error)")
        }
    }

    func testTransportFailureIsNotSuccess() async throws {
        let client = HubAPIClient(
            baseURL: base,
            bearerToken: "pat-1",
            transport: FailingTransport()
        )
        do {
            _ = try await client.me()
            XCTFail("transport failure must not look like a successful read")
        } catch let HubClientError.transport(message) {
            XCTAssertFalse(message.isEmpty)
        }
    }

    func testMissingCredentialDoesNotSend() async throws {
        let transport = ScriptTransport([])
        let client = HubAPIClient(baseURL: base, bearerToken: nil, transport: transport)
        do {
            _ = try await client.me()
            XCTFail("missing PAT must throw")
        } catch HubClientError.missingCredential {
        }
        XCTAssertTrue(transport.recordedRequests().isEmpty)
    }

    func testLoginIssuesPATAndKeepsCursorString() async throws {
        let transport = ScriptTransport([
            { request in
                self.expect(request, method: "POST", path: HubAPIClient.Path.login)
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                let body = try self.object(request)
                XCTAssertEqual(body["displayName"] as? String, "ada")
                XCTAssertEqual(body["password"] as? String, "correct-horse")
                return self.json(request, status: 200, body: #"{"token":"session-bearer"}"#)
            },
            { request in
                self.expect(request, method: "POST", path: HubAPIClient.Path.accessTokens)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer session-bearer")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), "issue-1")
                let body = try self.object(request)
                XCTAssertTrue(body["deviceId"] is NSNull)
                XCTAssertEqual(body["label"] as? String, "studio-mac")
                return self.json(request, status: 201, body: self.issuedTokenJSON)
            },
            { request in
                self.expect(request, method: "GET", path: HubAPIClient.Path.assets)
                let items = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
                XCTAssertEqual(items?.first { $0.name == "cursor" }?.value, self.cursor)
                XCTAssertEqual(items?.first { $0.name == "q" }?.value, "review")
                XCTAssertNil(Int(self.cursor))
                XCTAssertNil(UInt64(self.cursor))
                return self.json(request, status: 200, body: self.assetPageJSON(kind: "experimental_kind", cursor: self.cursor))
            },
        ])
        let anonymous = HubAPIClient(baseURL: base, bearerToken: nil, transport: transport)
        let session = try await anonymous.login(LoginRequest(displayName: "ada", password: "correct-horse"))
        XCTAssertEqual(session.token, "session-bearer")

        let sessionClient = HubAPIClient(baseURL: base, bearerToken: session.token, transport: transport)
        let issued = try await sessionClient.issueAccessToken(
            IssueAccessTokenBody(deviceId: nil, label: "studio-mac"),
            idempotencyKey: "issue-1"
        )
        XCTAssertEqual(issued.token, "ah_pat_plaintext_0123456789")
        XCTAssertEqual(issued.accessToken.preview, "ah_pat_abcd")

        let api = HubAPIClient(baseURL: base, bearerToken: issued.token, transport: transport)
        let page = try await api.listAssets(AssetListQuery(q: "review", cursor: cursor))
        XCTAssertEqual(page.nextCursor?.raw, cursor)
        XCTAssertEqual(page.items[0].kind, .unknown("experimental_kind"))
        XCTAssertNotEqual(page.items[0].kind, .known(.command))
    }

    func testNumericCursorIsNotCoerced() async throws {
        let transport = ScriptTransport([
            { request in
                self.json(request, status: 200, body: self.assetPageJSON(kind: "command", cursor: nil, numericCursor: true))
            },
        ])
        let client = HubAPIClient(baseURL: base, bearerToken: "pat-1", transport: transport)
        do {
            _ = try await client.listAssets()
            XCTFail("numeric cursor must not become a string or Int")
        } catch HubClientError.decoding {
        }
    }

    func testCreateAssetRevisionAndBindingPaths() async throws {
        let transport = ScriptTransport([
            { request in
                self.expect(request, method: "POST", path: HubAPIClient.Path.assets)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer pat-1")
                let body = try self.object(request)
                XCTAssertEqual(body["kind"] as? String, "command")
                XCTAssertEqual(body["slug"] as? String, "ah-review")
                XCTAssertTrue(body["description"] is NSNull)
                XCTAssertTrue(body["source"] is NSNull)
                XCTAssertNil(body["id"])
                return self.json(request, status: 201, body: self.assetJSON(kind: "command"))
            },
            { request in
                self.expect(request, method: "POST", path: HubAPIClient.Path.assetRevisions(self.assetID))
                let body = try self.object(request)
                XCTAssertEqual(body["baseRevisionId"] as? String, self.revisionID)
                XCTAssertTrue(body["baseRevisionId"] is String)
                XCTAssertNotNil(body["content"])
                XCTAssertNil(body["kind"])
                XCTAssertNil(body["contentDigest"])
                XCTAssertNil(body["sourceObjectKey"])
                XCTAssertNil(body["manifest"])
                return self.json(request, status: 201, body: self.revisionJSON)
            },
            { request in
                self.expect(request, method: "POST", path: HubAPIClient.Path.bindings)
                let body = try self.object(request)
                XCTAssertTrue(body["generation"] is String)
                XCTAssertEqual(body["generation"] as? String, self.generation)
                XCTAssertTrue(body["projectId"] is NSNull)
                XCTAssertTrue(body["requiredSemantics"] is NSNull)
                return self.json(request, status: 201, body: self.bindingJSON)
            },
        ])
        let client = HubAPIClient(baseURL: base, bearerToken: "pat-1", transport: transport)
        let asset = try await client.createAsset(
            CreateAssetRequest(
                kind: "command",
                slug: "ah-review",
                title: "Review",
                description: nil,
                tags: ["command"],
                favorite: false,
                source: nil
            )
        )
        XCTAssertEqual(asset.id.raw, assetID)
        XCTAssertEqual(asset.kind, .known(.command))

        let revision = try await client.createRevision(
            assetId: assetID,
            request: revisionRequest(baseRevisionId: revisionID)
        )
        XCTAssertEqual(revision.baseRevisionId?.raw, revisionID)
        XCTAssertEqual(revision.kind, .known(.prompt))

        let binding = try await client.createBinding(bindingRequest())
        XCTAssertEqual(binding.generation.raw, generation)
        XCTAssertNil(Int(binding.generation.raw))
        XCTAssertEqual(binding.targets[0].product, .unknown("future_agent"))
        XCTAssertEqual(binding.scope, .known(.user))
    }

    func testURLProtocolInjectionPreservesNotFound() async throws {
        HubStubURLProtocol.setHandler { _ in
            let body = Data(#"{"error":{"code":"NOT_FOUND","message":"Missing.","details":null}}"#.utf8)
            return (404, body)
        }
        defer { HubStubURLProtocol.setHandler(nil) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HubStubURLProtocol.self]
        configuration.timeoutIntervalForRequest = 2
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let client = HubAPIClient(baseURL: base, bearerToken: "pat-1", session: URLSession(configuration: configuration))
        do {
            _ = try await client.me()
            XCTFail("injected URLProtocol 404 must throw")
        } catch let HubClientError.http(server) {
            XCTAssertEqual(server.status, 404)
            XCTAssertEqual(server.code, "NOT_FOUND")
        }
    }

    func testDeploymentPathsKeepGenerationAndCursorStrings() async throws {
        let generation = "999999999999999999999999999999"
        let planValue = try fixtureValue("deployment-plan.json")
        let beginValue = try fixtureValue("begin-deployment-response.json")
        let receiptValue = try fixtureValue("deployment-receipt.json")
        let desiredValue = try fixtureValue("desired-state.json")
        let syncValue = try fixtureValue("sync-page.json")
        let device = "66666666-6666-4666-8666-666666666666"
        let planID = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
        let deploymentID = "18181818-1818-4181-8181-181818181818"

        HubStubURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, HubAPIClient.Path.deploymentPlans)
            let body = try? JSONSerialization.jsonObject(with: requestBody(request) ?? Data()) as? [String: Any]
            XCTAssertEqual(body?["localMappingGeneration"] as? String, generation)
            XCTAssertNil(body?["path"])
            XCTAssertNil(body?["discoveryDigest"])
            let logical = body?["logicalPath"] as? [String: Any]
            XCTAssertEqual(logical?["root"] as? String, "agentsProjectSkills")
            XCTAssertEqual(logical?["relativePath"] as? String, "ah-review")
            XCTAssertFalse((logical?["relativePath"] as? String ?? "").contains("/Users/"))
            return (200, planValue)
        }
        defer { HubStubURLProtocol.setHandler(nil) }
        let client = HubAPIClient(
            baseURL: base,
            bearerToken: "pat-1",
            session: HubAPIClient.ephemeralSession(protocolClasses: [HubStubURLProtocol.self])
        )
        let plan = try await client.createDeploymentPlan(
            CreateDeploymentPlanBody(
                deviceId: device,
                localInstanceId: "13131313-1313-4131-8131-131313131313",
                targetGroupId: "tg-fixture",
                logicalPath: LogicalPathBody(root: "agentsProjectSkills", relativePath: "ah-review"),
                expectedExistingState: .absent(),
                localMappingGeneration: generation,
                rootIdentityDigest: digest,
                discoveredReaders: []
            )
        )
        XCTAssertEqual(plan.id.raw, planID)
        XCTAssertEqual(plan.localMappingGeneration.raw, "8")
        XCTAssertEqual(plan.ownerSet[0].generation.raw, "3")

        HubStubURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, HubAPIClient.Path.deploymentPlanBegin(planID))
            let body = try? JSONSerialization.jsonObject(with: requestBody(request) ?? Data()) as? [String: Any]
            XCTAssertEqual(body?["localMappingGeneration"] as? String, generation)
            XCTAssertTrue(body?["ownershipBaseline"] is NSNull)
            XCTAssertTrue(body?["transactionPreimage"] is NSNull)
            let generations = body?["generations"] as? [String: Any]
            let bindings = generations?["bindings"] as? [[String: Any]]
            XCTAssertEqual(bindings?.first?["generation"] as? String, generation)
            return (200, beginValue)
        }
        let beginBody = BeginDeploymentBody(
            planDigest: digest,
            ownerSetDigest: digest,
            generations: GenerationSnapshotBody(
                bindings: [GenerationRefBody(id: ownerBinding, generation: generation)],
                subscriptions: [],
                deviceProjects: [],
                agentProfiles: []
            ),
            localMappingGeneration: generation,
            rootIdentityDigest: digest,
            ownershipBaseline: nil,
            transactionPreimage: nil
        )
        let began = try await client.beginDeployment(planId: planID, request: beginBody)
        XCTAssertEqual(began.attemptId.raw, "dddddddd-dddd-4ddd-8ddd-dddddddddddd")
        XCTAssertEqual(began.acceptedGenerationSnapshot.bindings[0].generation.raw, "3")
        XCTAssertNil(Int(generation))

        HubStubURLProtocol.setHandler { _ in
            (409, Data(#"{"error":{"code":"STALE_PLAN","message":"Plan is stale.","details":null}}"#.utf8))
        }
        do {
            _ = try await client.beginDeployment(planId: planID, request: beginBody)
            XCTFail("STALE_PLAN must not decode as a begin response")
        } catch let HubClientError.conflict(server) {
            XCTAssertEqual(server.code, "STALE_PLAN")
            XCTAssertEqual(server.codePreserved, .known(.STALE_PLAN))
        }

        HubStubURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, HubAPIClient.Path.deploymentReceipts(deploymentID))
            let body = try? JSONSerialization.jsonObject(with: requestBody(request) ?? Data()) as? [String: Any]
            XCTAssertEqual(body?["localMappingGeneration"] as? String, generation)
            return (200, receiptValue)
        }
        let receipt = try await client.submitDeploymentReceipt(
            deploymentId: deploymentID,
            request: SubmitDeploymentReceiptBody(
                planId: planID,
                operationId: "cccccccc-cccc-4ccc-8ccc-cccccccccccc",
                attemptId: "dddddddd-dddd-4ddd-8ddd-dddddddddddd",
                phase: "filesApplied",
                groupId: "tg-fixture",
                ownerSetDigest: digest,
                outputDigest: digest,
                managementState: "bound",
                discoveryState: "expectedVisible",
                discoverySource: "shared-directory",
                runtimeState: "notVerified",
                appliedAt: "2026-11-22T12:05:00Z",
                localMappingGeneration: generation
            )
        )
        XCTAssertEqual(receipt.phase, .known(.filesApplied))
        XCTAssertEqual(receipt.managementState, .known(.unbound))
        XCTAssertEqual(receipt.ownershipBaseline?.ownerIds.first?.raw, "77777777-7777-4777-8777-777777777777")

        HubStubURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, HubAPIClient.Path.desiredState(device))
            return (200, desiredValue)
        }
        let desired = try await client.desiredState(deviceId: device)
        XCTAssertEqual(desired.cursor.raw, "0")
        XCTAssertFalse(desired.cursor.raw.isEmpty)

        HubStubURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, HubAPIClient.Path.sync)
            XCTAssertEqual(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, generation)
            return (200, syncValue)
        }
        let page = try await client.sync(since: generation)
        XCTAssertEqual(page.cursor.raw, "129")
        XCTAssertEqual(page.changes[0].sequence.raw, "129")

        HubStubURLProtocol.setHandler { _ in
            (200, Data(#"{"cursor":20,"resetRequired":false,"more":false,"changes":[]}"#.utf8))
        }
        do {
            _ = try await client.sync(since: "0")
            XCTFail("numeric cursor must not decode")
        } catch HubClientError.decoding {
        }
    }

    private func fixtureValue(_ name: String) throws -> Data {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("tests/fixtures/contract/\(name)")
        let wrapper = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        return try JSONSerialization.data(withJSONObject: try XCTUnwrap(wrapper?["value"]))
    }

    private var ownerBinding: String { "77777777-7777-4777-8777-777777777777" }

    private func expect(_ request: URLRequest, method: String, path: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(request.httpMethod, method, file: file, line: line)
        XCTAssertEqual(request.url?.path, path, file: file, line: line)
    }

    private func json(_ request: URLRequest, status: Int, body: String) -> (Data, HTTPURLResponse) {
        let response = HTTPURLResponse(
            url: request.url ?? base,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (Data(body.utf8), response)
    }

    private func object(_ request: URLRequest) throws -> [String: Any] {
        let body = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    private func revisionRequest(baseRevisionId: String?) -> CreateRevisionRequest {
        CreateRevisionRequest(
            baseRevisionId: baseRevisionId,
            content: .object([
                "kind": .string("prompt"),
                "description": .string("Review prompt"),
                "body": .string("Review {{topic}}"),
                "variables": .array([
                    .object([
                        "name": .string("topic"),
                        "description": .null,
                        "required": .bool(true),
                    ]),
                ]),
            ])
        )
    }

    private func bindingRequest() -> BindingCreateRequest {
        BindingCreateRequest(
            assetId: assetID,
            scope: "user",
            projectId: nil,
            targets: [BindingTargetBody(product: "claude", surface: "user", nativeEntry: "claudeCommand")],
            revisionSelector: RevisionSelectorBody(kind: "followLatest", revisionId: nil),
            enabled: true,
            generation: generation,
            requiredSemantics: nil
        )
    }

    private func assetJSON(kind: String) -> String {
        """
        {"id":"\(assetID)","kind":"\(kind)","slug":"ah-review","title":"Review","description":null,"tags":["command"],"favorite":false,"headRevisionId":null,"source":null,"createdAt":"2026-11-22T12:00:00.000Z","updatedAt":"2026-11-22T12:05:00.000Z"}
        """
    }

    private func assetPageJSON(kind: String, cursor: String?, numericCursor: Bool = false) -> String {
        let cursorJSON: String
        if numericCursor {
            cursorJSON = "20"
        } else if let cursor {
            cursorJSON = "\"\(cursor)\""
        } else {
            cursorJSON = "null"
        }
        return """
        {"items":[\(assetJSON(kind: kind))],"nextCursor":\(cursorJSON)}
        """
    }

    private var revisionJSON: String {
        """
        {"id":"\(revisionID)","assetId":"24242424-2424-4242-8242-242424242424","kind":"prompt","baseRevisionId":"\(revisionID)","contentDigest":"\(digest)","sourceObjectKey":null,"manifest":[{"relativePath":"prompt.txt","byteLength":16,"digest":"\(digest)","mediaType":"text/plain","executable":false}],"content":{"kind":"prompt","description":"Review prompt","body":"Review {{topic}}","variables":[{"name":"topic","description":null,"required":true}]},"createdAt":"2026-11-22T12:00:00.000Z"}
        """
    }

    private var bindingJSON: String {
        """
        {"id":"77777777-7777-4777-8777-777777777777","assetId":"\(assetID)","scope":"user","projectId":null,"targets":[{"product":"future_agent","surface":"user","nativeEntry":"claudeCommand"}],"revisionSelector":{"kind":"followLatest","revisionId":null},"enabled":true,"generation":"\(generation)","requiredSemantics":null,"createdAt":"2026-11-22T12:00:00.000Z","updatedAt":"2026-11-22T12:05:00.000Z"}
        """
    }

    private var issuedTokenJSON: String {
        """
        {"accessToken":{"id":"12121212-1212-4121-8121-121212121212","userId":"11111111-1111-4111-8111-111111111111","deviceId":null,"preview":"ah_pat_abcd","createdAt":"2026-11-22T12:00:00.000Z","revokedAt":null},"token":"ah_pat_plaintext_0123456789"}
        """
    }
}

private final class ScriptTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var scripts: [(URLRequest) throws -> (Data, HTTPURLResponse)]
    private var requests: [URLRequest] = []

    init(_ scripts: [(URLRequest) throws -> (Data, HTTPURLResponse)]) {
        self.scripts = scripts
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let script = try dequeue(request)
        return try script(request)
    }

    func recordedRequests() -> [URLRequest] {
        snapshot()
    }

    private func dequeue(_ request: URLRequest) throws -> (URLRequest) throws -> (Data, HTTPURLResponse) {
        lock.lock()
        defer { lock.unlock() }
        requests.append(request)
        if scripts.isEmpty {
            throw HubClientError.transport("no scripted response")
        }
        return scripts.removeFirst()
    }

    private func snapshot() -> [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }
}

private struct FailingTransport: HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        throw URLError(.cannotConnectToHost)
    }
}

private func requestBody(_ request: URLRequest) -> Data? {
    if let body = request.httpBody, !body.isEmpty {
        return body
    }
    guard let stream = request.httpBodyStream else { return nil }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
        let count = buffer.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return 0 }
            return stream.read(base.assumingMemoryBound(to: UInt8.self), maxLength: raw.count)
        }
        if count <= 0 { break }
        data.append(buffer, count: count)
    }
    return data
}

private final class HubStubURLProtocol: URLProtocol, @unchecked Sendable {
    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var handler: (@Sendable (URLRequest) -> (Int, Data))?
    }

    private static let box = Box()

    static func setHandler(_ handler: (@Sendable (URLRequest) -> (Int, Data))?) {
        box.lock.lock()
        box.handler = handler
        box.lock.unlock()
    }

    private static func currentHandler() -> (@Sendable (URLRequest) -> (Int, Data))? {
        box.lock.lock()
        defer { box.lock.unlock() }
        return box.handler
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let client else { return }
        let handler = Self.currentHandler()
        guard let handler, let url = request.url else {
            client.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let (status, data) = handler(request)
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        ) else {
            client.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: data)
        client.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
