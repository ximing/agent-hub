import AgentHubContract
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

    func testUploadStateReadUsesOwnedAuthenticatedPathAndRejectsIdentityMismatch() async throws {
        let data = try fixtureValue("upload-session.json")
        let upload = try JSONDecoder().decode(UploadSession.self, from:data)
        let transport = ScriptTransport([{ request in
            self.expect(request,method:"GET",path:"/api/v1/uploads/\(upload.id.raw)")
            XCTAssertEqual(request.value(forHTTPHeaderField:"Authorization"),"Bearer test")
            XCTAssertNil(request.httpBody)
            return self.json(request,status:200,body:String(decoding:data,as:UTF8.self))
        }, { request in self.json(request,status:200,body:String(decoding:data,as:UTF8.self)) }])
        let client = HubAPIClient(baseURL:base,bearerToken:"test",transport:transport)
        let result = try await client.uploadSession(id:upload.id.raw)
        XCTAssertEqual(result,upload)
        do { _ = try await client.uploadSession(id:assetID); XCTFail("mismatched upload must be rejected") }
        catch HubClientError.decoding { }
    }

    func testInstallationReadinessIsAuthenticatedAndPreservesUnknownTargets() async throws {
        let transport = ScriptTransport([{ request in
            self.expect(request, method: "GET", path: "/api/v1/installation-readiness")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test")
            XCTAssertNil(request.httpBody)
            return self.json(request, status: 200, body: String(decoding: try self.fixtureValue("installation-readiness-unknown-target.json"), as: UTF8.self))
        }])
        let client = HubAPIClient(baseURL: base, bearerToken: "test", transport: transport)
        let readiness = try await client.installationReadiness()
        XCTAssertEqual(readiness.protocolVersion, 1)
        XCTAssertEqual(readiness.nativeSkillEntry, "native-skill-directory")
        XCTAssertEqual(readiness.nativeSkillTargets.first?.product, .unknown("future"))
        XCTAssertEqual(readiness.nativeSkillTargets.first?.deploymentEnabled, false)
    }

    func testCompilePinnedRevisionUsesExactRevisionPathAndExistingJobContract() async throws {
        let transport = ScriptTransport([{ request in
            self.expect(request, method: "POST", path: "/api/v1/assets/\(self.assetID)/revisions/\(self.revisionID)/compile")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), "compile-exact")
            XCTAssertNil(request.httpBody)
            return self.json(request, status: 202, body: String(decoding: try self.fixtureValue("job.json"), as: UTF8.self))
        }])
        let client = HubAPIClient(baseURL: base, bearerToken: "test", transport: transport)
        let job = try await client.compileRevision(assetId: assetID, revisionId: revisionID, idempotencyKey: "compile-exact")
        XCTAssertEqual(job.payload["revisionId"], .string(revisionID))
    }

    func testBindingListQueryAndConditionalDeleteKeepDecimalStrings() async throws {
        let transport = ScriptTransport([
            { request in
                self.expect(request, method: "GET", path: HubAPIClient.Path.bindings)
                let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
                XCTAssertEqual(query["q"], "中文 %_ /test")
                XCTAssertEqual(query["enabled"], "false")
                XCTAssertEqual(query["snapshotCursor"], self.cursor)
                XCTAssertEqual(query["includeDeleted"], "true")
                XCTAssertNil(request.httpBody)
                return self.json(request, status: 200,
                    body: "{\"items\":[],\"nextCursor\":null,\"total\":0,\"deviceId\":null,\"snapshotCursor\":\"\(self.cursor)\"}")
            },
            { request in
                self.expect(request, method: "DELETE", path: HubAPIClient.Path.binding(self.assetID))
                XCTAssertEqual(request.value(forHTTPHeaderField: "If-Match"), "\"\(self.generation)\"")
                return self.json(request, status: 200, body: self.bindingJSON)
            },
        ])
        let client = HubAPIClient(baseURL: base, bearerToken: "test", transport: transport)
        let page = try await client.listBindings(BindingListQuery(q: "中文 %_ /test", enabled: false,
            includeDeleted: true, cursor: "1", snapshotCursor: cursor))
        XCTAssertEqual(page.snapshotCursor.raw, cursor)
        _ = try await client.deleteBinding(id: assetID, baseGeneration: generation)
    }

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

    func testAssetReadUpdateFiltersAndRevisionHistory() async throws {
        let transport = ScriptTransport([
            { request in
                self.expect(request, method: "GET", path: HubAPIClient.Path.asset(self.assetID))
                return self.json(request, status: 200, body: self.assetJSON(kind: "prompt"))
            },
            { request in
                self.expect(request, method: "PATCH", path: HubAPIClient.Path.asset(self.assetID))
                let body = try self.object(request)
                XCTAssertEqual(body["title"] as? String, "Updated title")
                XCTAssertTrue(body["description"] is NSNull)
                XCTAssertTrue(body["source"] is NSNull)
                XCTAssertEqual(body["favorite"] as? Bool, true)
                XCTAssertNil(body["slug"])
                XCTAssertNil(body["tags"])
                XCTAssertNil(body["kind"])
                return self.json(request, status: 200, body: self.assetJSON(kind: "prompt"))
            },
            { request in
                self.expect(request, method: "GET", path: HubAPIClient.Path.assetRevisions(self.assetID))
                let items = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
                XCTAssertEqual(items?.first { $0.name == "cursor" }?.value, self.cursor)
                XCTAssertEqual(items?.first { $0.name == "limit" }?.value, "25")
                return self.json(
                    request,
                    status: 200,
                    body: #"{"items":[\#(self.revisionJSON)],"nextCursor":"\#(self.cursor)"}"#
                )
            },
            { request in
                self.expect(request, method: "GET", path: HubAPIClient.Path.assets)
                let items = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
                XCTAssertEqual(items?.first { $0.name == "kind" }?.value, "prompt")
                XCTAssertEqual(items?.first { $0.name == "tag" }?.value, "swift")
                XCTAssertEqual(items?.first { $0.name == "favorite" }?.value, "false")
                XCTAssertEqual(items?.first { $0.name == "cursor" }?.value, self.cursor)
                XCTAssertEqual(items?.first { $0.name == "limit" }?.value, "10")
                return self.json(request, status: 200, body: self.assetPageJSON(kind: "prompt", cursor: self.cursor))
            },
        ])
        let client = HubAPIClient(baseURL: base, bearerToken: "pat-1", transport: transport)

        let asset = try await client.asset(id: assetID)
        XCTAssertEqual(asset.id.raw, assetID)
        let updated = try await client.updateAsset(
            id: assetID,
            request: UpdateAssetRequest(
                title: "Updated title",
                description: .null,
                favorite: true,
                source: .null
            )
        )
        XCTAssertEqual(updated.kind, .known(.prompt))

        let revisions = try await client.listRevisions(
            assetId: assetID,
            query: PageQuery(cursor: cursor, limit: 25)
        )
        XCTAssertEqual(revisions.items.map(\.id.raw), [revisionID])
        XCTAssertEqual(revisions.nextCursor?.raw, cursor)

        let filtered = try await client.listAssets(
            AssetListQuery(kind: "prompt", tag: "swift", favorite: false, cursor: cursor, limit: 10)
        )
        XCTAssertEqual(filtered.nextCursor?.raw, cursor)
    }

    func testDeviceProjectBindingAndAgentProfileRequests() async throws {
        let device = "66666666-6666-4666-8666-666666666666"
        let project = "55555555-5555-4555-8555-555555555555"
        let mapping = "44444444-4444-4444-8444-444444444444"
        let localInstance = "13131313-1313-4131-8131-131313131313"
        let profile = "88888888-8888-4888-8888-888888888888"
        let transport = ScriptTransport([
            { request in
                self.expect(request, method: "POST", path: HubAPIClient.Path.devices)
                let body = try self.object(request)
                XCTAssertEqual(body["name"] as? String, "Studio Mac")
                XCTAssertEqual(body.count, 1)
                return self.json(request, status: 201, body: self.deviceJSON(device))
            },
            { request in
                self.expect(request, method: "POST", path: HubAPIClient.Path.projects)
                let body = try self.object(request)
                XCTAssertEqual(body["name"] as? String, "Agent Hub")
                XCTAssertTrue(body["repositoryHint"] is NSNull)
                return self.json(request, status: 201, body: self.projectJSON(project))
            },
            { request in
                self.expect(request, method: "PUT", path: HubAPIClient.Path.deviceProject(mapping))
                let body = try self.object(request)
                XCTAssertEqual(body["deviceId"] as? String, device)
                XCTAssertEqual(body["projectId"] as? String, project)
                XCTAssertEqual(body["localInstanceId"] as? String, localInstance)
                XCTAssertEqual(body["baseGeneration"] as? String, "0")
                return self.json(
                    request,
                    status: 200,
                    body: self.deviceProjectJSON(mapping, device: device, project: project, localInstance: localInstance)
                )
            },
            { request in
                self.expect(request, method: "GET", path: HubAPIClient.Path.binding(self.ownerBinding))
                XCTAssertNil(request.httpBody)
                return self.json(request, status: 200, body: self.bindingJSON)
            },
            { request in
                self.expect(request, method: "PATCH", path: HubAPIClient.Path.binding(self.ownerBinding))
                let body = try self.object(request)
                XCTAssertEqual(body["baseGeneration"] as? String, self.generation)
                XCTAssertEqual(body["scope"] as? String, "user")
                XCTAssertTrue(body["projectId"] is NSNull)
                XCTAssertEqual(body["enabled"] as? Bool, false)
                XCTAssertTrue(body["requiredSemantics"] is NSNull)
                XCTAssertNil(body["targets"])
                XCTAssertNil(body["revisionSelector"])
                return self.json(request, status: 200, body: self.bindingJSON)
            },
            { request in
                self.expect(request, method: "DELETE", path: HubAPIClient.Path.binding(self.ownerBinding))
                XCTAssertNil(request.httpBody)
                return self.json(request, status: 200, body: self.bindingJSON)
            },
            { request in
                self.expect(
                    request,
                    method: "PUT",
                    path: HubAPIClient.Path.agentProfile(deviceId: device, profileId: profile)
                )
                XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), "profile-1")
                let body = try self.object(request)
                XCTAssertEqual(body["baseGeneration"] as? String, "0")
                XCTAssertEqual(body["product"] as? String, "claude")
                XCTAssertEqual(body["surface"] as? String, "project")
                XCTAssertEqual(body["support"] as? String, "native_limited")
                XCTAssertEqual(body["runtimeVerified"] as? Bool, false)
                XCTAssertTrue(body["capabilitiesDigest"] is NSNull)
                let evidence = try XCTUnwrap(body["evidence"] as? [[String: Any]])
                XCTAssertEqual(evidence.count, 1)
                XCTAssertEqual(evidence[0]["kind"] as? String, "runtime")
                XCTAssertTrue(evidence[0]["ref"] is NSNull)
                XCTAssertEqual(evidence[0]["note"] as? String, "discovered locally")
                return self.json(request, status: 200, body: self.agentProfileJSON(profile, device: device))
            },
        ])
        let client = HubAPIClient(baseURL: base, bearerToken: "pat-1", transport: transport)

        let createdDevice = try await client.createDevice(CreateDeviceRequest(name: "Studio Mac"))
        XCTAssertEqual(createdDevice.id.raw, device)
        let createdProject = try await client.createProject(CreateProjectRequest(name: "Agent Hub", repositoryHint: nil))
        XCTAssertNil(createdProject.repositoryHint)
        let deviceProject = try await client.putDeviceProject(
            id: mapping,
            request: PutDeviceProjectRequest(
                deviceId: device,
                projectId: project,
                localInstanceId: localInstance,
                baseGeneration: "0"
            )
        )
        XCTAssertEqual(deviceProject.generation.raw, "1")

        let binding = try await client.binding(id: ownerBinding)
        XCTAssertEqual(binding.id.raw, ownerBinding)
        let patched = try await client.patchBinding(
            id: ownerBinding,
            request: PatchBindingRequest(
                baseGeneration: generation,
                scope: "user",
                projectId: .null,
                enabled: false,
                requiredSemantics: .null
            )
        )
        XCTAssertEqual(patched.scope, .known(.user))
        let deleted = try await client.deleteBinding(id: ownerBinding)
        XCTAssertEqual(deleted.id.raw, ownerBinding)

        let agentProfile = try await client.putAgentProfile(
            deviceId: device,
            profileId: profile,
            request: PutAgentProfileRequest(
                baseGeneration: "0",
                product: "claude",
                surface: "project",
                version: "2.0.0",
                adapterVersion: "2026-11-22",
                support: "native_limited",
                evidence: [ProfileEvidenceBody(kind: "runtime", ref: nil, note: "discovered locally")],
                runtimeVerified: false,
                capabilitiesDigest: nil
            ),
            idempotencyKey: "profile-1"
        )
        XCTAssertEqual(agentProfile.support, .known(.nativeLimited))
        XCTAssertEqual(agentProfile.evidence[0].kind, .known(.runtime))
    }

    func testRequiredDeploymentKeysAndSyncCursorFailBeforeTransport() async throws {
        let transport = ScriptTransport([])
        let client = HubAPIClient(baseURL: base, bearerToken: "pat-1", transport: transport)
        let planID = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
        let begin = BeginDeploymentBody(
            planDigest: digest,
            ownerSetDigest: digest,
            generations: GenerationSnapshotBody(bindings: [], subscriptions: [], deviceProjects: [], agentProfiles: []),
            localMappingGeneration: "0",
            rootIdentityDigest: digest,
            ownershipBaseline: nil,
            transactionPreimage: nil
        )
        let receipt = SubmitDeploymentReceiptBody(
            id: "18181818-1818-4181-8181-181818181818",
            planId: planID,
            operationId: "cccccccc-cccc-4ccc-8ccc-cccccccccccc",
            attemptId: "dddddddd-dddd-4ddd-8ddd-dddddddddddd",
            phase: "filesApplied",
            groupId: "tg-fixture",
            ownerSetDigest: digest,
            outputDigest: nil,
            fileHashes: [],
            managementState: "bound",
            discoveryState: "unknown",
            discoverySource: nil,
            runtimeState: "notVerified",
            error: nil,
            appliedAt: "2026-11-22T12:05:00Z",
            ownershipBaseline: nil,
            transactionPreimage: nil
        )

        do {
            _ = try await client.beginDeployment(planId: planID, request: begin)
            XCTFail("begin without Idempotency-Key must fail")
        } catch let HubClientError.invalidRequest(message) {
            XCTAssertTrue(message.contains("Idempotency-Key"))
        }
        do {
            _ = try await client.submitDeploymentReceipt(planId: planID, request: receipt)
            XCTFail("receipt without Idempotency-Key must fail")
        } catch let HubClientError.invalidRequest(message) {
            XCTAssertTrue(message.contains("Idempotency-Key"))
        }
        do {
            _ = try await client.sync(since: nil)
            XCTFail("sync without since must fail")
        } catch let HubClientError.invalidRequest(message) {
            XCTAssertTrue(message.contains("since"))
        }
        XCTAssertTrue(transport.recordedRequests().isEmpty)
    }

    func testLegacyReceiptIdentityIsStableAcrossReconstruction() throws {
        func makeReceipt(
            operationId: String = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
        ) -> SubmitDeploymentReceiptBody {
            SubmitDeploymentReceiptBody(
                planId: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
                operationId: operationId,
                attemptId: "dddddddd-dddd-4ddd-8ddd-dddddddddddd",
                phase: "filesApplied",
                groupId: "tg-fixture",
                ownerSetDigest: digest,
                outputDigest: nil,
                managementState: "bound",
                discoveryState: "unknown",
                discoverySource: nil,
                runtimeState: "notVerified",
                appliedAt: "2026-11-22T12:05:00Z",
                localMappingGeneration: generation
            )
        }

        let request = makeReceipt()
        let retry = makeReceipt()
        let differentOperation = makeReceipt(operationId: "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee")
        XCTAssertEqual(request.id, retry.id)
        XCTAssertNotEqual(request.id, differentOperation.id)
        XCTAssertTrue(Id.isValid(request.id))

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(request)
        XCTAssertEqual(data, try encoder.encode(retry), "reconstructed retries must keep the same request hash")

        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual((body["fileHashes"] as? [Any])?.count, 0)
        XCTAssertTrue(body["error"] is NSNull)
        XCTAssertTrue(body["ownershipBaseline"] is NSNull)
        XCTAssertTrue(body["transactionPreimage"] is NSNull)
        XCTAssertNil(body["localMappingGeneration"])
        XCTAssertEqual(request.localMappingGeneration, generation)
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
            XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), "begin-1")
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
        let began = try await client.beginDeployment(planId: planID, request: beginBody, idempotencyKey: "begin-1")
        XCTAssertEqual(began.attemptId.raw, "dddddddd-dddd-4ddd-8ddd-dddddddddddd")
        XCTAssertEqual(began.acceptedGenerationSnapshot.bindings[0].generation.raw, "3")
        XCTAssertNil(Int(generation))

        HubStubURLProtocol.setHandler { _ in
            (409, Data(#"{"error":{"code":"STALE_PLAN","message":"Plan is stale.","details":null}}"#.utf8))
        }
        do {
            _ = try await client.beginDeployment(planId: planID, request: beginBody, idempotencyKey: "begin-stale")
            XCTFail("STALE_PLAN must not decode as a begin response")
        } catch let HubClientError.conflict(server) {
            XCTAssertEqual(server.code, "STALE_PLAN")
            XCTAssertEqual(server.codePreserved, .known(.STALE_PLAN))
        }

        HubStubURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, HubAPIClient.Path.deploymentReceipts(planID))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), "receipt-1")
            let body = try? JSONSerialization.jsonObject(with: requestBody(request) ?? Data()) as? [String: Any]
            XCTAssertEqual(body?["id"] as? String, deploymentID)
            XCTAssertEqual(body?["planId"] as? String, planID)
            XCTAssertEqual((body?["fileHashes"] as? [Any])?.count, 0)
            XCTAssertTrue(body?["error"] is NSNull)
            XCTAssertTrue(body?["ownershipBaseline"] is NSNull)
            XCTAssertTrue(body?["transactionPreimage"] is NSNull)
            XCTAssertNil(body?["localMappingGeneration"])
            return (201, receiptValue)
        }
        let receipt = try await client.submitDeploymentReceipt(
            planId: planID,
            request: SubmitDeploymentReceiptBody(
                id: deploymentID,
                planId: planID,
                operationId: "cccccccc-cccc-4ccc-8ccc-cccccccccccc",
                attemptId: "dddddddd-dddd-4ddd-8ddd-dddddddddddd",
                phase: "filesApplied",
                groupId: "tg-fixture",
                ownerSetDigest: digest,
                outputDigest: digest,
                fileHashes: [],
                managementState: "bound",
                discoveryState: "expectedVisible",
                discoverySource: "shared-directory",
                runtimeState: "notVerified",
                error: nil,
                appliedAt: "2026-11-22T12:05:00Z",
                ownershipBaseline: nil,
                transactionPreimage: nil
            ),
            idempotencyKey: "receipt-1"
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

    func testRevokeAccessTokenTargetsTheIssuedIDNotTheDevice() async throws {
        let issued = "12121212-1212-4121-8121-121212121212"
        let transport = ScriptTransport([{ request in
            self.expect(request, method: "DELETE", path: "/api/v1/auth/access-tokens/\(issued)")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer device-pat-value-1234")
            XCTAssertNil(request.httpBody)
            XCTAssertFalse(request.url?.path.contains("/devices/") ?? true)
            return self.json(request, status: 200, body: #"{"id":"\#(issued)","revokedAt":"2026-11-22T12:00:00.000Z"}"#)
        }])
        let client = HubAPIClient(baseURL: base, bearerToken: "device-pat-value-1234", transport: transport)
        let revoked = try await client.revokeAccessToken(id: issued)
        XCTAssertEqual(revoked.id.raw, issued)
        do {
            _ = try await client.revokeAccessToken(id: "../devices")
            XCTFail("a path segment must be rejected before any request")
        } catch let error as HubClientError {
            XCTAssertEqual(error, .invalidRequest("invalid resource id"))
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

    private func deviceJSON(_ id: String) -> String {
        """
        {"id":"\(id)","userId":"11111111-1111-4111-8111-111111111111","name":"Studio Mac","credentialId":null,"lastSeenAt":null,"createdAt":"2026-11-22T12:00:00.000Z"}
        """
    }

    private func projectJSON(_ id: String) -> String {
        """
        {"id":"\(id)","name":"Agent Hub","repositoryHint":null,"createdAt":"2026-11-22T12:00:00.000Z","updatedAt":"2026-11-22T12:05:00.000Z"}
        """
    }

    private func deviceProjectJSON(_ id: String, device: String, project: String, localInstance: String) -> String {
        """
        {"id":"\(id)","deviceId":"\(device)","projectId":"\(project)","localInstanceId":"\(localInstance)","generation":"1","createdAt":"2026-11-22T12:00:00.000Z","updatedAt":"2026-11-22T12:05:00.000Z"}
        """
    }

    private func agentProfileJSON(_ id: String, device: String) -> String {
        """
        {"id":"\(id)","deviceId":"\(device)","product":"claude","surface":"project","version":"2.0.0","adapterVersion":"2026-11-22","generation":"1","support":"native_limited","evidence":[{"kind":"runtime","ref":null,"note":"discovered locally"}],"runtimeVerified":false,"capabilitiesDigest":null,"createdAt":"2026-11-22T12:00:00.000Z","updatedAt":"2026-11-22T12:05:00.000Z"}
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
