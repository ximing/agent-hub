@testable import AgentHubCLICore
import AgentHubCore
import Foundation
import XCTest

final class CLITests: XCTestCase {
    private let base = ["--base-url", "http://hub.test", "--request-id", "req_test"]
    private let token = ["--token", "pat-test"]
    private let hex = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    private let device = "66666666-6666-4666-8666-666666666666"
    private let instance = "13131313-1313-4131-8131-131313131313"
    private let asset = "22222222-2222-4222-8222-222222222222"

    override func tearDown() {
        StubHTTP.reset()
        super.tearDown()
    }

    func testHelpAndMissingCommand() async {
        let help = await runCLI(["--help"])
        XCTAssertEqual(help.code, 0)
        XCTAssertTrue(help.stdout.contains("assets search"))
        XCTAssertTrue(help.stdout.contains("deploy apply"))
        XCTAssertTrue(help.stdout.contains("PRECONDITION_FAILED"))
        XCTAssertFalse(help.stdout.contains("help <subcommand>"))
        XCTAssertFalse(help.stdout.contains("AGENT_HUB_PASSWORD="))

        let missing = await runCLI([])
        XCTAssertEqual(missing.code, 2)
        XCTAssertTrue(missing.stdout.contains("deploy plan"))
        XCTAssertEqual(missing.stderr, "")
    }

    func testHelpPrecedesInvalidSyntaxEnvironmentAndSeparator() async {
        let expected = await runCLI(["--help"])
        for arguments in [
            ["help"], ["--password=fixture-secret", "--help"],
            ["assets", "search", "--", "-h"], ["--json", "--unknown", "--help"],
            ["--title", "--help"],
        ] {
            let result = await runCLI(arguments, environment: ["AGENT_HUB_BASE_URL": "invalid", "AGENT_HUB_TOKEN": ""])
            XCTAssertEqual(result, expected, "\(arguments)")
        }
        XCTAssertTrue(StubHTTP.requests.isEmpty)
    }

    func testFailureWireAndRequestIdMatchLegacyParsingBoundary() async throws {
        let environment = ["AGENT_HUB_REQUEST_ID": "environment-request"]
        let cases = [
            ["assets", "search"], ["assets", "search", "--q=a", "--q=b"],
            ["assets", "search", "--unknown=x"], ["assets", "search", "--slug=other-command"],
            ["assets", "search", "--q="], ["assets", "search", "--token", "-bad"],
            ["assets", "search", "--base-url=file:///tmp"], ["assets", "search", "--token=bad\nheader"],
            ["assets", "search", "--request-id=duplicate"], ["assets", "unknown"],
            ["--", "--favorite", "assets", "search"],
            ["assets", "search", "--", "--json"], ["auth", "login", "--password=fixture-secret"],
        ]
        for tail in cases {
            let arguments = base + ["--json"] + tail
            let expectedRequestId = (try? legacyParseInvocation(arguments: arguments, environment: environment))?.requestId
                ?? environment["AGENT_HUB_REQUEST_ID"]!
            let result = await runCLI(arguments, environment: environment)
            let envelope = try jsonObject(result)
            XCTAssertEqual(envelope["requestId"] as? String, expectedRequestId, "\(tail)")
            XCTAssertTrue(envelope["data"] is NSNull)
            XCTAssertEqual(envelope["ok"] as? Bool, false)
            let error = try XCTUnwrap(envelope["error"] as? [String: Any])
            XCTAssertTrue(error["details"] is NSNull)
            XCTAssertEqual(result.code, tail == ["assets", "search"] ? 3 : 2)
            XCTAssertFalse(result.stdout.contains("fixture-secret"))
        }
        let fallback = await runCLI(["--json", "--unknown=x"])
        XCTAssertEqual(try jsonObject(fallback)["requestId"] as? String, "cli")
        let text = await runCLI(base + ["assets", "search", "--q=a", "--q=b"])
        XCTAssertEqual(text.code, 2)
        XCTAssertEqual(text.stdout, "")
        XCTAssertTrue(text.stderr.hasPrefix("VALIDATION:"))
        XCTAssertTrue(text.stderr.contains("requestId: cli"))
        XCTAssertTrue(StubHTTP.requests.isEmpty)
    }

    func testSyntaxFailureCannotBeginOrWriteLocalState() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let marker = directory.appendingPathComponent("untouched")
        try Data("original".utf8).write(to: marker)
        let plan = try writePlan()
        defer { try? FileManager.default.removeItem(at: plan) }
        let arguments = base + token + ["--json", "--state-directory", directory.path, "deploy", "apply", "--plan-file", plan.path]
        for invalid in [["--plan-file", plan.path], ["--q=other-command"], ["--unknown=x"], ["--", "--token=x"]] {
            let result = await runCLI(arguments + invalid)
            XCTAssertEqual(result.code, 2)
            XCTAssertEqual(try errorCode(result), "VALIDATION")
            XCTAssertTrue(StubHTTP.requests.isEmpty)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["untouched"])
            XCTAssertEqual(try Data(contentsOf: marker), Data("original".utf8))
        }
    }

    func testTypedOptionsReachBusinessWithEnvironmentOverrides() async throws {
        StubHTTP.enqueue { request in
            XCTAssertEqual(request.url?.host, "flag.test")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer flag-token")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), "flag-key")
            let body = try XCTUnwrap(self.bodyObject(request))
            XCTAssertEqual(body["title"] as? String, "-literal=title")
            XCTAssertEqual(body["tags"] as? [String], ["first", "second", ""])
            XCTAssertEqual(body["favorite"] as? Bool, true)
            return self.json(status: 201, self.assetJSON)
        }
        let result = await runCLI([
            "--title=-literal=title", "assets", "--tag=first", "--base-url=https://flag.test", "create",
            "--kind=prompt", "--slug=ah-cli-probe", "--tag", "second", "--tag", "",
            "--favorite", "--favorite", "--json", "--json", "--request-id=flag-request",
            "--idempotency-key=flag-key", "--token=flag-token",
        ], environment: [
            "AGENT_HUB_BASE_URL": "https://environment.test", "AGENT_HUB_TOKEN": "environment-token",
            "AGENT_HUB_REQUEST_ID": "environment-request",
        ])
        XCTAssertEqual(result.code, 0)
        let envelope = try jsonObject(result)
        XCTAssertEqual(envelope["requestId"] as? String, "flag-request")
        XCTAssertTrue(envelope["error"] is NSNull)
        XCTAssertEqual(StubHTTP.requests.count, 1)
    }

    func testExitCodes() async throws {
        let missingTitle = await runCLI(base + ["--json", "assets", "create", "--kind", "prompt", "--slug", "ah-cli-probe"])
        XCTAssertEqual(missingTitle.code, 2)
        XCTAssertEqual(try errorCode(missingTitle), "VALIDATION")

        let unauthenticated = await runCLI(base + ["--json", "assets", "search"])
        XCTAssertEqual(unauthenticated.code, 3)
        XCTAssertEqual(try errorCode(unauthenticated), "UNAUTHENTICATED")
        XCTAssertTrue(StubHTTP.requests.isEmpty)

        StubHTTP.enqueue { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer pat-test")
            return self.error(status: 401, code: "UNAUTHENTICATED", message: "Authentication is required.")
        }
        let rejected = await runCLI(base + token + ["--json", "assets", "search"])
        XCTAssertEqual(rejected.code, 3)
        XCTAssertEqual(try errorCode(rejected), "UNAUTHENTICATED")

        StubHTTP.enqueue { _ in
            self.error(status: 409, code: "CONFLICT", message: "baseGeneration does not match.")
        }
        let conflict = await runCLI(base + token + ["--json", "bindings", "add"] + self.bindingArgs(generation: "1"))
        XCTAssertEqual(conflict.code, 4)
        XCTAssertEqual(try errorCode(conflict), "CONFLICT")

        let plan = try writePlan()
        defer { try? FileManager.default.removeItem(at: plan) }
        StubHTTP.enqueue { request in
            XCTAssertTrue(request.url?.path.hasSuffix("/begin") == true)
            return self.error(status: 409, code: "STALE_PLAN", message: "Plan generations no longer match.")
        }
        let stale = await runCLI(base + token + ["--json", "deploy", "apply", "--plan-file", plan.path])
        XCTAssertEqual(stale.code, 5)
        XCTAssertEqual(try errorCode(stale), "STALE_PLAN")
        XCTAssertFalse(stale.stdout.contains("\"deployed\" : true"))

        StubHTTP.enqueue { _ in throw URLError(.cannotConnectToHost) }
        let offline = await runCLI(base + token + ["--json", "assets", "search"])
        XCTAssertEqual(offline.code, 6)
        XCTAssertEqual(try errorCode(offline), "NETWORK")

        StubHTTP.enqueue { _ in
            self.error(status: 409, code: "UNSUPPORTED", message: "This profile cannot be deployed.")
        }
        let unsupported = await runCLI(base + token + ["--json", "deploy", "plan"] + self.planArgs())
        XCTAssertEqual(unsupported.code, 7)
        XCTAssertEqual(try errorCode(unsupported), "UNSUPPORTED")

        StubHTTP.enqueue { _ in
            self.error(status: 403, code: "FORBIDDEN", message: "Not allowed.")
        }
        let forbidden = await runCLI(base + token + ["--json", "assets", "search"])
        XCTAssertEqual(forbidden.code, 8)
        XCTAssertEqual(try errorCode(forbidden), "FORBIDDEN")

        StubHTTP.reset()
        let unreadable = try unreadablePlan()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadable.path)
            try? FileManager.default.removeItem(at: unreadable)
        }
        let denied = await runCLI(base + ["--json", "deploy", "apply", "--plan-file", unreadable.path])
        XCTAssertEqual(denied.code, 8)
        XCTAssertEqual(try errorCode(denied), "FORBIDDEN")
        XCTAssertTrue(StubHTTP.requests.isEmpty)
    }

    func testSearchCreateBindPlanStatusDoNotClaimDeployment() async throws {
        StubHTTP.enqueue { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/assets")
            return self.json(status: 200, self.assetPage)
        }
        let search = await runCLI(base + token + ["assets", "search", "--kind", "prompt", "--q", "ah-cli-probe"])
        XCTAssertEqual(search.code, 0)
        XCTAssertTrue(search.stdout.contains("ah-cli-probe"))
        XCTAssertFalse(search.stdout.contains("deployed"))

        StubHTTP.enqueue { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/v1/assets")
            let body = try XCTUnwrap(self.bodyObject(request))
            XCTAssertEqual(body["kind"] as? String, "prompt")
            XCTAssertEqual(body["slug"] as? String, "ah-cli-probe")
            XCTAssertNil(body["password"])
            return self.json(status: 201, self.assetJSON)
        }
        let created = await runCLI(base + token + [
            "assets", "create", "--kind", "prompt", "--slug", "ah-cli-probe", "--title", "CLI probe", "--tag", "probe",
        ])
        XCTAssertEqual(created.code, 0)
        XCTAssertTrue(created.stdout.contains("saved on the server; not deployed"))
        XCTAssertFalse(created.stdout.contains("deployed successfully"))

        StubHTTP.enqueue { request in
            XCTAssertEqual(request.url?.path, "/api/v1/bindings")
            let body = try XCTUnwrap(self.bodyObject(request))
            XCTAssertEqual(body["generation"] as? String, "0")
            return self.json(status: 201, self.binding)
        }
        let bound = await runCLI(base + token + ["bindings", "add"] + self.bindingArgs(generation: "0"))
        XCTAssertEqual(bound.code, 0)
        XCTAssertTrue(bound.stdout.contains("not deployed"))

        StubHTTP.enqueue { request in
            XCTAssertEqual(request.url?.path, "/api/v1/deployment-plans")
            let encoded = String(decoding: self.bodyData(request), as: UTF8.self)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [String: Any])
            let logical = body["logicalPath"] as? [String: Any]
            XCTAssertEqual(logical?["root"] as? String, "agentsProjectSkills")
            XCTAssertEqual(logical?["relativePath"] as? String, "ah-review")
            XCTAssertNil(body["discoveryDigest"])
            XCTAssertFalse(encoded.contains("/Users"))
            return self.json(status: 201, try self.fixture("deployment-plan"))
        }
        let planned = await runCLI(base + token + ["--json", "deploy", "plan"] + self.planArgs())
        XCTAssertEqual(planned.code, 0)
        let planObject = try jsonObject(planned)
        XCTAssertEqual(planObject["ok"] as? Bool, true)
        XCTAssertTrue(planObject["data"] is [String: Any])
        XCTAssertTrue(planObject["error"] is NSNull)

        StubHTTP.enqueue { _ in self.json(status: 200, self.desiredState) }
        let status = await runCLI(base + token + ["deploy", "status", "--device-id", self.device])
        XCTAssertEqual(status.code, 0)
        XCTAssertTrue(status.stdout.contains("desired state; not a local deployment"))
        XCTAssertFalse(status.stdout.contains("deployed"))
    }

    func testApplyRefusesWhileCompilerGateIsClosed() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let plan = try writePlan()
        defer { try? FileManager.default.removeItem(at: plan) }

        let local = await runCLI(base + [
            "--json", "--state-directory", directory.path, "deploy", "apply", "--plan-file", plan.path,
        ])
        XCTAssertEqual(local.code, 7)
        XCTAssertEqual(try errorCode(local), "PRECONDITION_FAILED")
        let localObject = try jsonObject(local)
        XCTAssertEqual(localObject["ok"] as? Bool, false)
        XCTAssertTrue(localObject["data"] is NSNull)
        let details = try XCTUnwrap((localObject["error"] as? [String: Any])?["details"] as? [String: Any])
        XCTAssertEqual(details["deployed"] as? Bool, false)
        XCTAssertEqual(details["profileDeployable"] as? Bool, false)
        XCTAssertEqual(details["filesWritten"] as? Int, 0)
        XCTAssertEqual(details["status"] as? String, "refused")
        XCTAssertTrue(local.stdout.contains("No file is written"))
        XCTAssertFalse(local.stdout.contains("\"deployed\" : true"))
        XCTAssertTrue(StubHTTP.requests.isEmpty)
        let leftover = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertTrue(leftover.isEmpty)

        StubHTTP.reset()
        StubHTTP.enqueue { request in
            XCTAssertTrue(request.url?.path.hasSuffix("/begin") == true)
            return self.error(status: 409, code: "PRECONDITION_FAILED", message: "Deployment is disabled for this profile.")
        }
        let server = await runCLI(base + token + ["--json", "deploy", "apply", "--plan-file", plan.path])
        XCTAssertEqual(server.code, 7)
        XCTAssertEqual(try errorCode(server), "PRECONDITION_FAILED")
        XCTAssertTrue(try jsonObject(server)["data"] is NSNull)
        XCTAssertEqual(StubHTTP.requests.count, 1)
        XCTAssertFalse(server.stdout.contains("deployed"))

        StubHTTP.reset()
        StubHTTP.enqueue { _ in self.json(status: 200, try self.fixture("begin-deployment-response")) }
        let acceptedBegin = await runCLI(base + token + ["--json", "deploy", "apply", "--plan-file", plan.path])
        XCTAssertEqual(acceptedBegin.code, 7)
        XCTAssertEqual(try errorCode(acceptedBegin), "PRECONDITION_FAILED")
        let accepted = try jsonObject(acceptedBegin)
        XCTAssertEqual(accepted["ok"] as? Bool, false)
        XCTAssertTrue(accepted["data"] is NSNull)
        let acceptedDetails = try XCTUnwrap((accepted["error"] as? [String: Any])?["details"] as? [String: Any])
        XCTAssertEqual(acceptedDetails["deployed"] as? Bool, false)
        XCTAssertEqual(StubHTTP.requests.count, 1)

        let human = await runCLI(base + ["deploy", "apply", "--plan-file", plan.path])
        XCTAssertEqual(human.code, 7)
        XCTAssertTrue(human.stderr.contains("PRECONDITION_FAILED"))
        XCTAssertFalse(human.stdout.contains("deployed"))
        XCTAssertFalse(human.stderr.contains("deployed"))
    }

    func testPasswordFlagIsRejectedAndLoginDoesNotEchoPassword() async throws {
        let flagged = await runCLI(base + ["--json", "auth", "login", "--password", "secret-value", "--display-name", "ada"])
        XCTAssertEqual(flagged.code, 2)
        XCTAssertFalse(flagged.stdout.contains("secret-value"))

        StubHTTP.enqueue { request in
            let body = try XCTUnwrap(self.bodyObject(request))
            XCTAssertEqual(body["password"] as? String, "correct-horse")
            XCTAssertEqual(request.url?.path, "/api/v1/auth/login")
            return self.json(status: 200, #"{"token":"session-token-value","account":{},"expiresAt":"2026-11-23T00:00:00Z"}"#)
        }
        let loggedIn = await runCLI(
            base + ["auth", "login", "--display-name", "ada"],
            environment: ["AGENT_HUB_PASSWORD": "correct-horse"]
        )
        XCTAssertEqual(loggedIn.code, 0)
        XCTAssertTrue(loggedIn.stdout.contains("not a device PAT"))
        XCTAssertTrue(loggedIn.stdout.contains("not deployed"))
        XCTAssertTrue(loggedIn.stdout.contains("session-token-value"))
        XCTAssertFalse(loggedIn.stdout.contains("correct-horse"))
    }

    func testExecutableHelpAndClosedGate() throws {
        let binary = builtBinary()
        try XCTSkipIf(binary == nil, "agent-hub binary is produced by swift build")
        let help = try spawn(binary!, ["--help"])
        XCTAssertEqual(help.code, 0)
        XCTAssertTrue(help.stdout.contains("assets search"))

        let plan = try writePlan()
        defer { try? FileManager.default.removeItem(at: plan) }
        let apply = try spawn(binary!, ["--json", "--base-url", "http://hub.test", "deploy", "apply", "--plan-file", plan.path])
        XCTAssertEqual(apply.code, 7)
        let object = try JSONSerialization.jsonObject(with: Data(apply.stdout.utf8)) as? [String: Any]
        let error = object?["error"] as? [String: Any]
        XCTAssertEqual(error?["code"] as? String, "PRECONDITION_FAILED")
        XCTAssertEqual(object?["ok"] as? Bool, false)
    }

    func testSkillStatesTheGateAndHasNoSecret() throws {
        let skill = try String(contentsOf: repoRoot().appendingPathComponent("skills/agent-hub/SKILL.md"), encoding: .utf8)
        XCTAssertTrue(skill.contains("agent-hub --help"))
        XCTAssertTrue(skill.contains("assets search"))
        XCTAssertTrue(skill.contains("assets create"))
        XCTAssertTrue(skill.contains("bindings add"))
        XCTAssertTrue(skill.contains("deploy plan"))
        XCTAssertTrue(skill.contains("deploy apply"))
        XCTAssertTrue(skill.contains("deploy status"))
        XCTAssertTrue(skill.contains("PRECONDITION_FAILED"))
        XCTAssertTrue(skill.contains("不是部署") || skill.contains("不是已部署"))
        XCTAssertFalse(skill.contains("AGENT_HUB_PASSWORD="))
        XCTAssertFalse(skill.contains("ah_pat_"))
        XCTAssertFalse(skill.contains("Bearer "))
    }

    func testNewCommandsValidateBeforeNetwork() async throws {
        let missingGet = await runCLI(base + token + ["assets", "get"])
        XCTAssertEqual(missingGet.code, 2)
        let missingUpdate = await runCLI(base + token + ["assets", "update", "--id", asset])
        XCTAssertEqual(missingUpdate.code, 2)
        let missingRemove = await runCLI(base + token + ["bindings", "remove"])
        XCTAssertEqual(missingRemove.code, 2)
        let missingRoot = await runCLI(base + ["import", "scan", "--root", "/tmp/agent-hub-missing-import-root"])
        XCTAssertEqual(missingRoot.code, 2)
        XCTAssertTrue(StubHTTP.requests.isEmpty)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let scan = await runCLI(base + ["import", "scan", "--root", directory.path])
        XCTAssertEqual(scan.code, 0, scan.stderr)
        XCTAssertTrue(scan.stdout.contains("rootIdentityDigest:"))
    }

    func testImportApplyValidatesAndUploadsWithoutDeploy() async throws {
        for arguments in [
            ["import", "apply"],
            ["import", "apply", "--root", "/tmp"],
            ["import", "apply", "--root", "/tmp", "--asset-id", asset],
        ] {
            let missing = await runCLI(base + token + arguments)
            XCTAssertEqual(missing.code, 2, arguments.joined(separator: " "))
        }
        XCTAssertTrue(StubHTTP.requests.isEmpty)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let commands = directory.appendingPathComponent(".claude/commands", isDirectory: true)
        try FileManager.default.createDirectory(at: commands, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("hello".utf8).write(to: commands.appendingPathComponent("body.txt"))
        let content = FileManager.default.temporaryDirectory.appendingPathComponent("ah-content-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: content) }
        try Data(#"{"kind":"prompt","description":null,"body":"hello","variables":[]}"#.utf8).write(to: content)

        let uploadID = "33333333-3333-4333-8333-333333333333"
        let jobID = "44444444-4444-4444-8444-444444444444"
        let userID = "11111111-1111-4111-8111-111111111111"
        let stamp = "2026-11-22T12:00:00.000Z"
        StubHTTP.enqueue { _ in
            let body = """
            {"upload":{"id":"\(uploadID)","userId":"\(userID)","state":"open","baseRevisionId":null,"contentDigest":"\(self.hex)","byteLength":2048,"fileCount":1,"expiresAt":"\(stamp)","createdAt":"\(stamp)"},"put":{"method":"PUT","url":"http://hub.test/staging","expiresAt":"\(stamp)","contentType":"application/octet-stream"}}
            """
            return .init(status: 201, body: Data(body.utf8))
        }
        StubHTTP.enqueue { _ in .init(status: 200, body: Data()) }
        StubHTTP.enqueue { _ in
            let body = """
            {"id":"\(jobID)","userId":"\(userID)","type":"verify_upload","status":"pending","payload":{},"attempts":0,"runAt":"\(stamp)","leaseId":null,"lastError":null,"createdAt":"\(stamp)","updatedAt":"\(stamp)"}
            """
            return .init(status: 202, body: Data(body.utf8))
        }

        let applied = await runCLI(base + token + [
            "import", "apply", "--root", directory.path, "--asset-id", asset, "--content-file", content.path,
        ])
        XCTAssertEqual(applied.code, 0, applied.stderr)
        XCTAssertTrue(applied.stdout.contains(jobID))
        XCTAssertTrue(applied.stdout.contains("not deployed"))
        XCTAssertFalse(applied.stdout.contains("已部署"))
        let urls = StubHTTP.requests.compactMap { $0.url?.absoluteString }
        XCTAssertFalse(urls.contains { $0.contains("deployment-plans") })
        let put = try XCTUnwrap(StubHTTP.requests.first { $0.httpMethod == "PUT" })
        XCTAssertNil(put.value(forHTTPHeaderField: "Authorization"))
    }

    private func runCLI(_ arguments: [String], environment: [String: String] = [:]) async -> CLIResult {
        await AgentHubCLI.run(
            arguments: arguments,
            environment: environment,
            session: HubAPIClient.ephemeralSession(protocolClasses: [StubHTTP.self])
        )
    }

    private func bindingArgs(generation: String) -> [String] {
        [
            "--asset-id", asset, "--scope", "user", "--generation", generation,
            "--product", "grok", "--surface", "user", "--native-entry", "skill",
        ]
    }

    private func planArgs() -> [String] {
        [
            "--device-id", device, "--local-instance-id", instance, "--target-group-id", "tg-claude-project",
            "--logical-root", "agentsProjectSkills", "--relative-path", "ah-review",
            "--local-mapping-generation", "8", "--root-identity-digest", hex,
        ]
    }

    private func writePlan() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ah-plan-\(UUID().uuidString).json")
        try fixture("deployment-plan").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func unreadablePlan() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ah-denied-\(UUID().uuidString).json")
        try Data("{}".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        return url
    }

    private func fixture(_ name: String) throws -> String {
        let url = repoRoot().appendingPathComponent("tests/fixtures/contract/\(name).json")
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let value = try XCTUnwrap(root?["value"])
        let data = try JSONSerialization.data(withJSONObject: value)
        return try XCTUnwrap(String(data: data, encoding: .utf8))
    }

    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func builtBinary() -> URL? {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let names = ["debug", "arm64-apple-macosx/debug"]
        for name in names {
            let url = root.appendingPathComponent(".build/\(name)/agent-hub")
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        return nil
    }

    private func spawn(_ binary: URL, _ arguments: [String]) throws -> CLIResult {
        let process = Process()
        process.executableURL = binary
        process.arguments = arguments
        process.environment = [:]
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        // Read both pipes before waiting. A full pipe buffer otherwise deadlocks --help.
        let outputQueue = DispatchQueue(label: "agent-hub-cli-test-spawn", attributes: .concurrent)
        let group = DispatchGroup()
        var outData = Data()
        var errData = Data()
        group.enter()
        outputQueue.async {
            outData = stdout.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        outputQueue.async {
            errData = stderr.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        process.waitUntilExit()
        group.wait()
        let out = String(data: outData, encoding: .utf8) ?? ""
        let err = String(data: errData, encoding: .utf8) ?? ""
        return CLIResult(code: process.terminationStatus, stdout: out, stderr: err)
    }

    private func json(status: Int, _ body: String) -> StubHTTP.Response {
        StubHTTP.Response(status: status, body: Data(body.utf8))
    }

    private func error(status: Int, code: String, message: String) -> StubHTTP.Response {
        json(status: status, #"{"error":{"code":"\#(code)","message":"\#(message)","details":null}}"#)
    }

    private func bodyObject(_ request: URLRequest) throws -> [String: Any]? {
        let data = bodyData(request)
        return try JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private func bodyData(_ request: URLRequest) -> Data {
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

    private func jsonObject(_ result: CLIResult) throws -> [String: Any] {
        XCTAssertEqual(result.stderr, "")
        let object = try JSONSerialization.jsonObject(with: Data(result.stdout.utf8))
        let envelope = try XCTUnwrap(object as? [String: Any])
        XCTAssertEqual(Set(envelope.keys), ["ok", "data", "error", "requestId"])
        return envelope
    }

    private func errorCode(_ result: CLIResult) throws -> String {
        let error = try XCTUnwrap(jsonObject(result)["error"] as? [String: Any])
        return try XCTUnwrap(error["code"] as? String)
    }

    private var assetPage: String {
        #"{"items":[\#(assetJSON)],"nextCursor":null}"#
    }

    private var assetJSON: String {
        """
        {"id":"\(asset)","kind":"prompt","slug":"ah-cli-probe","title":"CLI probe","description":null,"tags":["probe"],"favorite":false,"headRevisionId":null,"source":null,"createdAt":"2026-11-22T12:00:00.000Z","updatedAt":"2026-11-22T12:05:00.000Z"}
        """
    }

    private var binding: String {
        """
        {"id":"77777777-7777-4777-8777-777777777777","assetId":"\(asset)","scope":"user","projectId":null,"targets":[{"product":"grok","surface":"user","nativeEntry":"skill"}],"revisionSelector":{"kind":"followLatest","revisionId":null},"enabled":true,"generation":"1","requiredSemantics":null,"createdAt":"2026-11-22T12:00:00.000Z","updatedAt":"2026-11-22T12:05:00.000Z"}
        """
    }

    private var desiredState: String {
        """
        {"deviceId":"\(device)","cursor":"0","generatedAt":"2026-11-22T12:05:00.000Z","bindings":[],"subscriptions":[],"deviceProjects":[],"agentProfiles":[],"artifacts":[]}
        """
    }
}

final class StubHTTP: URLProtocol, @unchecked Sendable {
    struct Response: Sendable {
        var status: Int
        var body: Data
    }

    nonisolated(unsafe) static var queue: [(URLRequest) throws -> Response] = []
    nonisolated(unsafe) static var requests: [URLRequest] = []
    static let lock = NSLock()

    static func enqueue(_ handler: @escaping (URLRequest) throws -> Response) {
        lock.lock()
        queue.append(handler)
        lock.unlock()
    }

    static func reset() {
        lock.lock()
        queue.removeAll()
        requests.removeAll()
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let handler: ((URLRequest) throws -> Response)?
        Self.lock.lock()
        Self.requests.append(request)
        if Self.queue.isEmpty {
            handler = nil
        } else {
            handler = Self.queue.removeFirst()
        }
        Self.lock.unlock()
        guard let handler, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let stub = try handler(request)
            guard let http = HTTPURLResponse(
                url: url,
                statusCode: stub.status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: stub.body)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
