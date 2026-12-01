import AgentHubContract
import AgentHubCore
@testable import AgentHubCLICore
import XCTest

/// One temporary home, fake credentials and a mock Hub. No App process and no saved user login.
final class CLIParityJourneyTests: XCTestCase {
    func testStandaloneCLIJourneyFromLoginThroughExternalUninstall() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ah-cli-journey-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let first = journeyPackage(note: "first")
        let transport = JourneyPayload(bytes: first.envelope)
        let world = JourneyWorld(digest: first.digest)
        let runtime = CLIRuntime.isolated(home: home, artifactTransport: transport)
        let session = HubAPIClient.ephemeralSession(protocolClasses: [JourneyHTTP.self])
        defer { session.invalidateAndCancel() }
        JourneyHTTP.install(world)
        defer { JourneyHTTP.install(nil) }

        func run(_ arguments: [String], password: String? = nil) async -> CLIResult {
            var environment = ["HOME": home.path, "AGENT_HUB_REQUEST_ID": "journey"]
            if let password { environment["AGENT_HUB_PASSWORD"] = password }
            return await AgentHubCLI.run(
                arguments: ["--base-url", "http://hub.test", "--json"] + arguments,
                environment: environment, session: session, runtime: runtime)
        }

        let loggedIn = await run(["auth", "login", "--persist", "--display-name", "Ada"], password: "correct-horse")
        XCTAssertEqual(loggedIn.code, 0, loggedIn.stdout + loggedIn.stderr)
        XCTAssertTrue(loggedIn.stdout.contains("sharesHubLoginWithApp"))
        XCTAssertTrue(loggedIn.stdout.contains("false"))
        XCTAssertFalse(loggedIn.stdout.contains(journeyPAT))
        XCTAssertFalse(loggedIn.stdout.contains("correct-horse"))
        XCTAssertFalse(loggedIn.stderr.contains(journeyPAT))
        XCTAssertEqual(world.issuedTokenCount, 1)
        let status = await run(["auth", "status"])
        XCTAssertEqual(status.code, 0, status.stdout + status.stderr)
        XCTAssertFalse(status.stdout.contains(journeyPAT))
        XCTAssertEqual(world.issuedTokenCount, 1)

        let createdFile = root.appendingPathComponent("created.json")
        try Data(journeySkillJSON(text: "JOURNEY-SKILL-BODY").utf8).write(to: createdFile)
        let created = await run(["assets", "create", "--kind", "skill", "--slug", "review", "--title", "Review", "--content-file", createdFile.path])
        XCTAssertEqual(created.code, 0, created.stdout + created.stderr)
        XCTAssertTrue(world.revisionPosts.contains { $0.contains("JOURNEY-SKILL-BODY") })
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude/skills/review/SKILL.md").path))
        XCTAssertEqual(world.issuedTokenCount, 1)

        let projectDir = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        try Data("JOURNEY-MAP-DIR".utf8).write(to: projectDir.appendingPathComponent("marker.txt"))
        let project = await run(["projects", "create", "--name", "Atlas"])
        XCTAssertEqual(project.code, 0, project.stdout + project.stderr)
        let mapped = await run(["projects", "map", "--project-id", journeyProject, "--directory", projectDir.path])
        XCTAssertEqual(mapped.code, 0, mapped.stdout + mapped.stderr)
        let mapBody = try XCTUnwrap(world.posts.first { $0.method == "PUT" && $0.path.hasPrefix("/api/v1/device-projects/") }?.raw)
        XCTAssertFalse(mapBody.contains("JOURNEY-MAP-DIR"))
        XCTAssertFalse(mapBody.contains(projectDir.path))
        let binding = await run([
            "bindings", "add", "--asset-id", journeyAsset, "--scope", "user", "--generation", "0",
            "--product", "claude", "--surface", "user", "--native-entry", "native-skill-directory", "--subscribe-this-device",
        ])
        XCTAssertEqual(binding.code, 0, binding.stdout + binding.stderr)
        let bindingData = try jsonObject(binding.stdout)["data"] as? [String: Any]
        XCTAssertEqual(bindingData?["installed"] as? Bool, false)
        XCTAssertEqual(bindingData?["filesChanged"] as? Bool, false)
        XCTAssertEqual(world.bindingPosts, 1)

        let installed = await run(["installations", "install", "--asset-id", journeyAsset, "--agent", "claude", "--scope", "global"])
        XCTAssertEqual(installed.code, 0, installed.stdout + installed.stderr + "\n" + world.paths.joined(separator: "\n"))
        XCTAssertTrue(installed.stdout.contains("\"installed\" : true"))
        let note = home.appendingPathComponent(".claude/skills/review/references/note.txt")
        XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), "first")

        let upstream = root.appendingPathComponent("upstream.json")
        try Data(journeySkillJSON(text: "JOURNEY-UPSTREAM-BODY").utf8).write(to: upstream)
        world.paths.removeAll()
        let published = await run(["revisions", "create", "--asset-id", journeyAsset, "--content-file", upstream.path, "--base-revision", journeyRevision])
        XCTAssertEqual(published.code, 0, published.stdout + published.stderr)
        XCTAssertEqual(world.revisionPosts.filter { $0.contains("JOURNEY-UPSTREAM-BODY") && $0.contains(journeyRevision) }.count, 1)
        XCTAssertFalse(world.paths.contains { $0.contains("/compile") })
        let second = journeyPackage(note: "second")
        transport.bytes = second.envelope
        world.digest = second.digest
        world.head = journeyNext
        let updated = await run(["installations", "update", "--detailed"])
        XCTAssertEqual(updated.code, 0, updated.stdout + updated.stderr + "\n" + world.paths.joined(separator: "\n"))
        XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), "second")
        let updateReport = try XCTUnwrap(jsonObject(updated.stdout)["data"] as? [String: Any])
        XCTAssertEqual(updateReport["updated"] as? Int, 1)

        try Data("user-edit".utf8).write(to: note)
        world.paths.removeAll()
        let stopped = await run(["installations", "update", "--detailed"])
        XCTAssertEqual(stopped.code, 5, stopped.stdout + stopped.stderr)
        XCTAssertEqual(try jsonObject(stopped.stdout)["ok"] as? Bool, false)
        XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), "user-edit")
        XCTAssertFalse(world.paths.contains { $0.contains("/compile") || $0.contains("/download") })
        let stoppedReport = try XCTUnwrap(jsonObject(stopped.stdout)["data"] as? [String: Any])
        XCTAssertEqual(stoppedReport["failed"] as? Int, 1)
        XCTAssertEqual(stoppedReport["skipped"] as? Int, 0)
        XCTAssertEqual(stoppedReport["updated"] as? Int, 0)
        XCTAssertTrue(stopped.stdout.contains("EXTERNAL_WRITE_CONFLICT"))
        let checked = await run(["installations", "check"])
        XCTAssertEqual(checked.code, 5, checked.stdout + checked.stderr)
        XCTAssertEqual(try jsonObject(checked.stdout)["ok"] as? Bool, true)
        XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), "user-edit")

        world.invocation = "userOnly"
        let reviewPath = root.appendingPathComponent("reviews").appendingPathComponent("invocation.json")
        try FileManager.default.createDirectory(at: reviewPath.deletingLastPathComponent(), withIntermediateDirectories: true)
        let review = await run([
            "installations", "review", "--asset-id", journeyAsset, "--agent", "claude", "--scope", "global", "--output", reviewPath.path,
        ])
        XCTAssertEqual(review.code, 0, review.stdout + review.stderr)
        XCTAssertTrue(review.stdout.contains("\"repairRequired\" : true"))
        XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), "user-edit")
        let unconfirmed = await run(["installations", "repair-invocation", "--review-file", reviewPath.path])
        XCTAssertEqual(unconfirmed.code, 2, unconfirmed.stdout + unconfirmed.stderr)
        XCTAssertFalse(world.paths.contains { $0.contains("/uploads") })
        world.head = journeyMoved
        let changed = await run(["installations", "repair-invocation", "--review-file", reviewPath.path, "--confirm"])
        XCTAssertEqual(changed.code, 4, changed.stdout + changed.stderr)
        XCTAssertFalse(world.paths.contains { $0.contains("/uploads") })
        XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), "user-edit")

        let pluginSource = root.appendingPathComponent("plugin")
        try installJourneyPlugin(source: pluginSource)
        let plugin = await run(["plugins", "install", pluginSource.path, "--yes"])
        XCTAssertEqual(plugin.code, 0, plugin.stdout + plugin.stderr)
        let external = await run(["sources", "install", "example-skills", "123", "--agent", "claude", "--scope", "global", "--local-only"])
        XCTAssertEqual(external.code, 0, external.stdout + external.stderr)
        let externalData = try XCTUnwrap(jsonObject(external.stdout)["data"] as? [String: Any])
        XCTAssertEqual(externalData["installed"] as? Bool, true)
        let externalID = try XCTUnwrap((externalData["items"] as? [[String: Any]])?.first?["installationID"] as? String)
        let sample = home.appendingPathComponent(".claude/skills/sample/SKILL.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sample.path))
        let removed = await run(["installations", "uninstall", "--id", externalID])
        XCTAssertEqual(removed.code, 0, removed.stdout + removed.stderr)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sample.path))
        XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), "user-edit")
        let listed = await run(["installations", "list", "--origin", "hubRevision"])
        XCTAssertEqual(listed.code, 0, listed.stdout)
        XCTAssertTrue(listed.stdout.contains("hubRevision"))
        XCTAssertFalse(listed.stdout.contains(externalID))
        XCTAssertEqual(world.issuedTokenCount, 1)
        XCTAssertFalse(loggedIn.stdout.contains("launchd"))
    }
}

private let journeyAccount = "11111111-1111-4111-8111-111111111111"
private let journeyDevice = "66666666-6666-4666-8666-666666666666"
private let journeyAsset = "22222222-2222-4222-8222-222222222222"
private let journeyRevision = "33333333-3333-4333-8333-333333333333"
private let journeyNext = "44444444-4444-4444-8444-444444444444"
private let journeyMoved = "45454545-4545-4454-8454-454545454545"
private let journeyBinding = "77777777-7777-4777-8777-777777777777"
private let journeyProject = "13131313-1313-4131-8131-131313131313"
private let journeySubscription = "17171717-1717-4171-8171-171717171717"
private let journeyPAT = "device-pat-value-1234"
private let journeyStamp = "2026-11-22T12:00:00.000Z"
private let journeyInstant = Date(timeIntervalSince1970: 1_893_456_000)

private struct JourneyPost {
    var method: String
    var path: String
    var raw: String
}

private final class JourneyWorld: @unchecked Sendable {
    var digest: String
    var head = journeyRevision
    var invocation = "modelSelectable"
    var deviceReady = false
    var issuedTokenCount = 0
    var bindingPosts = 0
    var paths: [String] = []
    var posts: [JourneyPost] = []
    var revisionPosts: [String] = []
    private var planObject: [String: Any]?

    init(digest: String) { self.digest = digest }

    func response(method: String, path: String, body: [String: Any], raw: String) -> (Int, String) {
        paths.append(method + " " + path)
        posts.append(JourneyPost(method: method, path: path, raw: raw))
        if path == "/api/v1/auth/login" { return (200, #"{"token":"session-token-value"}"#) }
        if path == "/api/v1/me" { return (200, meJSON) }
        if method == "POST", path == "/api/v1/devices" {
            deviceReady = true
            return (201, #"{"id":"\#(journeyDevice)","userId":"\#(journeyAccount)","name":"Mac","credentialId":null,"lastSeenAt":null,"createdAt":"\#(journeyStamp)"}"#)
        }
        if path == "/api/v1/auth/access-tokens" {
            issuedTokenCount += 1
            return (201, #"{"accessToken":{"id":"12121212-1212-4121-8121-121212121212","userId":"\#(journeyAccount)","deviceId":"\#(journeyDevice)","preview":"device-pat","createdAt":"\#(journeyStamp)","revokedAt":null},"token":"\#(journeyPAT)"}"#)
        }
        if method == "POST", path == "/api/v1/assets" { return (201, assetJSON(head: nil)) }
        if method == "GET", path == "/api/v1/assets/\(journeyAsset)" { return (200, assetJSON(head: head)) }
        if method == "POST", path == "/api/v1/assets/\(journeyAsset)/revisions" {
            revisionPosts.append(raw)
            return (201, revisionJSON(id: journeyNext))
        }
        if method == "GET", path.hasPrefix("/api/v1/assets/\(journeyAsset)/revisions/") {
            let id = path.split(separator: "/").last.map(String.init) ?? head
            return (200, revisionJSON(id: id))
        }
        if method == "POST", path == "/api/v1/projects" {
            return (201, #"{"id":"\#(journeyProject)","name":"Atlas","repositoryHint":null,"createdAt":"\#(journeyStamp)","updatedAt":"\#(journeyStamp)"}"#)
        }
        if method == "PUT", path.hasPrefix("/api/v1/device-projects/") {
            let id = path.split(separator: "/").last.map(String.init) ?? journeyDevice
            let instance = body["localInstanceId"] as? String ?? journeyDevice
            return (200, #"{"id":"\#(id)","deviceId":"\#(journeyDevice)","projectId":"\#(journeyProject)","localInstanceId":"\#(instance)","generation":"7","createdAt":"\#(journeyStamp)","updatedAt":"\#(journeyStamp)"}"#)
        }
        if path.contains("/desired-state") { return (200, desiredJSON) }
        if method == "POST", path == "/api/v1/bindings" {
            bindingPosts += 1
            return (201, bindingJSON)
        }
        if method == "PUT", path.contains("/subscriptions/") { return (200, subscriptionJSON) }
        if method == "PUT", path.contains("/agent-profiles/") { return (200, profileJSON) }
        if path == "/api/v1/installation-readiness" { return (200, readinessJSON) }
        if method == "POST", path.hasSuffix("/compile") { return (200, jobJSON) }
        if path == "/api/v1/jobs/12121212-1212-4121-8121-121212121212" { return (200, jobJSON) }
        if method == "POST", path == "/api/v1/deployment-plans" { return plan(body) }
        if path.contains("/download") { return (200, ticketJSON) }
        if path.hasSuffix("/begin") { return begin() }
        if path.hasSuffix("/receipts") { return (200, receiptJSON(body)) }
        return (500, #"{"error":{"code":"UNAVAILABLE","message":"unhandled \#(method) \#(path)","details":null}}"#)
    }

    private var meJSON: String {
        let devices = deviceReady
            ? #"[{"id":"\#(journeyDevice)","userId":"\#(journeyAccount)","name":"Mac","credentialId":null,"lastSeenAt":null,"createdAt":"\#(journeyStamp)"}]"#
            : "[]"
        return #"{"account":{"id":"\#(journeyAccount)","displayName":"Ada","createdAt":"\#(journeyStamp)"},"devices":\#(devices)}"#
    }

    private func assetJSON(head: String?) -> String {
        let headText = head.map { "\"\($0)\"" } ?? "null"
        return #"{"id":"\#(journeyAsset)","kind":"skill","slug":"review","title":"Review","description":null,"tags":[],"favorite":false,"headRevisionId":\#(headText),"source":null,"createdAt":"\#(journeyStamp)","updatedAt":"\#(journeyStamp)"}"#
    }

    private func revisionJSON(id: String) -> String {
        let text = "---\nname: review\ndescription: 中文正式安装\n---\nbody\n"
        let bytes = Data(text.utf8)
        let fileDigest = HubDigest.sha256Hex(bytes)
        let escaped = text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: "\\n")
        let content = #"{"kind":"skill","description":"Review","requiredSemantics":{"invocation":"\#(invocation)","toolAuthorization":false,"subAgent":false,"dynamicPreprocess":false},"optionalExtensions":[],"files":[{"relativePath":"SKILL.md","byteLength":\#(bytes.count),"digest":"\#(fileDigest)","mediaType":"text/markdown","executable":false,"text":"\#(escaped)"}]}"#
        return #"{"id":"\#(id)","assetId":"\#(journeyAsset)","kind":"skill","baseRevisionId":null,"contentDigest":"\#(fileDigest)","sourceObjectKey":null,"manifest":[],"content":\#(content),"createdAt":"\#(journeyStamp)"}"#
    }

    private var desiredJSON: String {
        #"{"deviceId":"\#(journeyDevice)","cursor":"1","generatedAt":"\#(journeyStamp)","bindings":[\#(bindingJSON)],"subscriptions":[\#(subscriptionJSON)],"deviceProjects":[],"agentProfiles":[\#(profileJSON)],"artifacts":[]}"#
    }

    private var bindingJSON: String {
        #"{"id":"\#(journeyBinding)","assetId":"\#(journeyAsset)","scope":"user","projectId":null,"targets":[{"product":"claude","surface":"user","nativeEntry":"native-skill-directory"}],"revisionSelector":{"kind":"followLatest","revisionId":null},"enabled":true,"generation":"1","requiredSemantics":null,"createdAt":"\#(journeyStamp)","updatedAt":"\#(journeyStamp)"}"#
    }

    private var subscriptionJSON: String {
        #"{"id":"\#(journeySubscription)","deviceId":"\#(journeyDevice)","bindingId":"\#(journeyBinding)","localInstanceIds":["\#(journeyDevice)"],"enabled":true,"generation":"1","tombstonedAt":null,"updatedAt":"\#(journeyStamp)"}"#
    }

    private var profileJSON: String {
        #"{"id":"99999999-9999-4999-8999-999999999999","deviceId":"\#(journeyDevice)","product":"claude","surface":"cli","version":"unknown","adapterVersion":"2026-11-22","generation":"1","support":"native","evidence":[],"runtimeVerified":false,"capabilitiesDigest":null,"createdAt":"\#(journeyStamp)","updatedAt":"\#(journeyStamp)"}"#
    }

    private var readinessJSON: String {
        #"{"protocolVersion":1,"adapterVersion":"2026-11-22","exactRevisionCompile":true,"nativeSkillEntry":"native-skill-directory","nativeSkillTargets":[{"product":"claude","scope":"user","logicalRoot":"claudeUserSkills","deploymentEnabled":true,"profileVersion":"fixture"}]}"#
    }

    private var jobJSON: String {
        #"{"id":"12121212-1212-4121-8121-121212121212","userId":"\#(journeyAccount)","type":"compile","status":"succeeded","payload":{},"attempts":1,"runAt":"\#(journeyStamp)","leaseId":null,"lastError":null,"createdAt":"\#(journeyStamp)","updatedAt":"\#(journeyStamp)"}"#
    }

    private var ticketJSON: String {
        #"{"artifactId":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","revisionId":"\#(head)","url":"https://objects.example/verified","digest":"\#(digest)","expiresAt":"\#(ISO8601DateFormatter().string(from: journeyInstant.addingTimeInterval(600)))"}"#
    }

    private func plan(_ body: [String: Any]) -> (Int, String) {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard let data = try? Data(contentsOf: root.appendingPathComponent("tests/fixtures/contract/deployment-plan.json")),
              var object = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["value"] as? [String: Any] else {
            return (500, #"{"error":{"code":"UNAVAILABLE","message":"fixture","details":null}}"#)
        }
        object["expiresAt"] = ISO8601DateFormatter().string(from: journeyInstant.addingTimeInterval(600))
        object["deviceId"] = journeyDevice
        object["localInstanceId"] = body["localInstanceId"] as? String ?? journeyDevice
        object["targetGroupId"] = body["targetGroupId"] as? String ?? "tg-install"
        object["localMappingGeneration"] = body["localMappingGeneration"] as? String ?? "0"
        object["rootIdentityDigest"] = body["rootIdentityDigest"] as? String ?? object["rootIdentityDigest"]
        var owners = object["ownerSet"] as! [[String: Any]]
        owners = [owners[0]]
        owners[0]["ownerId"] = journeyBinding
        owners[0]["resolvedRevisionId"] = head
        object["ownerSet"] = owners
        if let decoded = try? JSONDecoder().decode([OwnerSetMember].self, from: JSONSerialization.data(withJSONObject: owners)) {
            object["ownerSetDigest"] = OwnerSetCanonical.hex(decoded.map {
                .init(ownerId: $0.ownerId.raw, generation: $0.generation.raw, resolvedRevisionId: $0.resolvedRevisionId.raw, digest: $0.digest.raw, semantics: $0.semantics)
            })
        }
        var operation = (object["operations"] as! [[String: Any]])[0]
        operation["kind"] = "replaceManagedDirectory"
        operation["logicalPath"] = body["logicalPath"] as Any
        operation["expectedExistingState"] = body["expectedExistingState"] as Any
        operation["outputDigest"] = digest
        operation["ownerIds"] = [journeyBinding]
        operation["artifactId"] = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
        operation["adapterDigest"] = String(repeating: "d", count: 64)
        object["operations"] = [operation]
        var generations = object["generations"] as! [String: Any]
        generations["bindings"] = [["id": journeyBinding, "generation": "3"]]
        object["generations"] = generations
        planObject = object
        return (200, String(decoding: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), as: UTF8.self))
    }

    private func begin() -> (Int, String) {
        let plan = planObject ?? [:]
        let response: [String: Any] = [
            "attemptId": "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee",
            "planId": plan["id"] as? String ?? "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
            "acceptedGenerationSnapshot": plan["generations"] as Any,
            "startBefore": ISO8601DateFormatter().string(from: journeyInstant.addingTimeInterval(600)),
            "phase": "accepted",
        ]
        return (200, String(decoding: (try? JSONSerialization.data(withJSONObject: response)) ?? Data(), as: UTF8.self))
    }

    private func receiptJSON(_ body: [String: Any]) -> String {
        let id = body["id"] as? String ?? "abababab-abab-4aba-8aba-abababababab"
        let plan = body["planId"] as? String ?? "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
        let operation = body["operationId"] as? String ?? "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
        let attempt = body["attemptId"] as? String ?? "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"
        let group = body["groupId"] as? String ?? "tg-install"
        let owner = body["ownerSetDigest"] as? String ?? String(repeating: "a", count: 64)
        let output = body["outputDigest"] as? String ?? digest
        return #"{"id":"\#(id)","planId":"\#(plan)","operationId":"\#(operation)","attemptId":"\#(attempt)","phase":"filesApplied","groupId":"\#(group)","ownerSetDigest":"\#(owner)","outputDigest":"\#(output)","fileHashes":[],"managementState":"bound","discoveryState":"expectedVisible","discoverySource":"native-skill-directory","runtimeState":"notVerified","error":null,"appliedAt":"\#(journeyStamp)","ownershipBaseline":null,"transactionPreimage":null}"#
    }
}

private struct JourneyPackage {
    var digest: String
    var envelope: Data
}

private func journeyPackage(note: String) -> JourneyPackage {
    let texts = ["SKILL.md": "---\nname: review\ndescription: 中文正式安装\n---\nfirst\n", "references/note.txt": note]
    let digest = ContractCanonical.artifactTreeDigestV1(texts.map { ArtifactTreeDigestEntry(path: $0.key, text: $0.value) })
    let envelope = try! JSONSerialization.data(withJSONObject: ["layout": "tree", "files": texts])
    return JourneyPackage(digest: digest, envelope: envelope)
}

private func journeySkillJSON(text: String) -> String {
    let bytes = Data(text.utf8)
    let object: [String: Any] = [
        "kind": "skill",
        "description": "Review the change",
        "requiredSemantics": ["invocation": "modelSelectable", "toolAuthorization": false, "subAgent": false, "dynamicPreprocess": false],
        "optionalExtensions": [],
        "files": [[
            "relativePath": "SKILL.md",
            "byteLength": bytes.count,
            "digest": HubDigest.sha256Hex(bytes),
            "mediaType": "text/markdown",
            "executable": false,
            "text": text,
        ]],
    ]
    let data = try! JSONSerialization.data(withJSONObject: object)
    return String(decoding: data, as: UTF8.self)
}

private func jsonObject(_ text: String) throws -> [String: Any] {
    try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
}

private final class JourneyPayload: BoundedHTTPTransport, @unchecked Sendable {
    var bytes: Data
    init(bytes: Data) { self.bytes = bytes }
    func read(_ request: URLRequest, budget: HTTPReadBudget) async throws -> BoundedHTTPResponse {
        .init(data: bytes, response: HTTPURLResponse(url: request.url ?? URL(string: "https://objects.example/verified")!, statusCode: 200, httpVersion: nil, headerFields: nil)!, receivedBytes: bytes.count)
    }
}

private final class JourneyHTTP: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var world: JourneyWorld?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    static func install(_ world: JourneyWorld?) { self.world = world }
    override func startLoading() {
        let path = request.url?.path ?? ""
        let method = request.httpMethod ?? "GET"
        let raw = journeyBody(request)
        let body = (try? JSONSerialization.jsonObject(with: raw) as? [String: Any]) ?? [:]
        let stub = Self.world?.response(method: method, path: path, body: body, raw: String(decoding: raw, as: UTF8.self))
            ?? (500, #"{"error":{"code":"UNAVAILABLE","message":"no world","details":null}}"#)
        let http = HTTPURLResponse(url: request.url ?? URL(string: "http://hub.test")!, statusCode: stub.0, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(stub.1.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private func journeyBody(_ request: URLRequest) -> Data {
    if let body = request.httpBody, !body.isEmpty { return body }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var data = Data()
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
    defer { buffer.deallocate() }
    while stream.hasBytesAvailable {
        let count = stream.read(buffer, maxLength: 4096)
        if count <= 0 { break }
        data.append(buffer, count: count)
    }
    return data
}

private func installJourneyPlugin(source: URL) throws {
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    let manifest = PluginManifest(id: "example-skills", displayName: "Example skills", version: "1.0.0", executable: "adapter.sh",
        capabilities: ["healthcheck", "search", "fetch"], configSchema: [], filters: [])
    try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("provider.json"))
    let script = #"""
    #!/bin/sh
    request=$(/bin/cat)
    action=$(printf '%s' "$request" | /usr/bin/plutil -extract action raw -o - -)
    case "$action" in
      fetch)
        stage=$(printf '%s' "$request" | /usr/bin/plutil -extract payload.stagingDir raw -o - -)
        id=$(printf '%s' "$request" | /usr/bin/plutil -extract payload.externalId raw -o - -)
        /bin/mkdir "$stage/upstream-directory"
        printf '%s\n' '---' 'name: sample' 'description: local fixture' '---' 'Private skill body.' > "$stage/upstream-directory/SKILL.md"
        printf '{"ok":true,"data":{"skillDir":"%s/upstream-directory","externalId":"%s","externalName":"sample","slug":"sample","title":"Sample","upstreamVersion":"1.2.0","locatorHints":{}}}' "$stage" "$id"
        ;;
      *) exit 1 ;;
    esac
    """#
    let entry = source.appendingPathComponent("adapter.sh")
    try Data(script.utf8).write(to: entry)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: entry.path)
}
