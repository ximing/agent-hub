import AgentHubContract
import AgentHubCore
import AgentHubUI
import CryptoKit
import Foundation
import XCTest

@MainActor
final class TypedAssetCreationTests: XCTestCase {
    func testNewSkillCreatesSkillWithValidDefaultMarkdownAndRawUTF8Digest() async throws {
        let (app, hub, fake) = try await makeTypedCreationApp()
        let assetID = ModelTestIDs.skillAsset
        let expectedBody = SkillPackageEditor.manualTemplate(slug: "review-skill", description: "Review code 🙂")
        let saved = try ModelTestFixtures.skillRevision(
            assetID: assetID,
            id: ModelTestIDs.revision2,
            body: expectedBody
        )
        fake.createAssetResult = .success(try ModelTestFixtures.asset(id: assetID, kind: "skill", head: nil))
        fake.createRevisionResult = .success(saved)
        fake.assetResults[assetID] = .success(
            try ModelTestFixtures.asset(id: assetID, kind: "skill", head: ModelTestIDs.revision2)
        )
        fake.revisionResults["\(assetID)/\(ModelTestIDs.revision2)"] = .success(saved)

        app.editor.beginNewDraft(kind: .skill)
        app.editor.title = "Review Skill"
        app.editor.slug = "review-skill"
        app.editor.summary = "Review code 🙂"
        let revision = await app.editor.createAssetAndRevision()

        XCTAssertEqual(revision, saved)
        XCTAssertEqual(hub.createAssetRequests.map(\.kind), ["skill"])
        XCTAssertEqual(fake.revisionRequests.count, 1)
        let content = try requestContent(SkillContentRequest.self, from: fake.revisionRequests[0]).content
        XCTAssertEqual(content.description, "Review code 🙂")
        XCTAssertEqual(content.requiredSemantics.invocation.raw, "modelSelectable")
        XCTAssertFalse(content.requiredSemantics.toolAuthorization)
        XCTAssertFalse(content.requiredSemantics.subAgent)
        XCTAssertFalse(content.requiredSemantics.dynamicPreprocess)
        XCTAssertTrue(content.optionalExtensions.isEmpty)
        let file = try XCTUnwrap(content.files.first)
        XCTAssertEqual(content.files.count, 1)
        XCTAssertEqual(file.relativePath, "SKILL.md")
        XCTAssertEqual(file.text, expectedBody)
        XCTAssertEqual(file.byteLength, expectedBody.utf8.count)
        XCTAssertEqual(file.digest.raw, sha256(expectedBody))
        XCTAssertTrue(expectedBody.contains("name: review-skill\n"))
        XCTAssertFalse(expectedBody.contains("disable-model-invocation"))
        guard case let .object(rawContent) = fake.revisionRequests[0].content else {
            return XCTFail("Skill content must be an object")
        }
        XCTAssertEqual(rawContent["kind"], .string("skill"))
        XCTAssertNil(rawContent["variables"])
        XCTAssertEqual(app.editor.headRevision, saved)
        XCTAssertEqual(app.editor.asset?.headRevisionId?.raw, ModelTestIDs.revision2)
        XCTAssertTrue(app.editor.revisionSaved)
    }

    func testSkillDraftSavesMarkdownAndExecutableScriptWithIndependentDigests() async throws {
        let (app, hub, fake) = try await makeTypedCreationApp()
        let assetID = ModelTestIDs.skillAsset
        let script = "#!/bin/sh\necho run\n"
        let expectedSkill = SkillPackageEditor.manualTemplate(slug: "review-skill", description: "Review code")
        let saved = try skillPackageRevision(
            assetID: assetID,
            id: ModelTestIDs.revision2,
            files: [
                (path: "SKILL.md", text: expectedSkill, mediaType: "text/markdown", executable: false),
                (path: "scripts/run.sh", text: script, mediaType: "text/x-shellscript", executable: true),
            ]
        )
        try stubSuccessfulCreate(fake: fake, assetID: assetID, kind: "skill", saved: saved)

        app.editor.beginNewDraft(kind: .skill)
        app.editor.title = "Review Skill"
        app.editor.slug = "review-skill"
        app.editor.summary = "Review code"
        app.editor.addSkillFile(relativePath: "scripts/run.sh", text: script, executable: false)
        app.editor.setSkillExecutable(relativePath: "scripts/run.sh", executable: true)
        let revision = await app.editor.createAssetAndRevision()

        XCTAssertEqual(revision, saved)
        XCTAssertEqual(hub.createAssetRequests.map(\.kind), ["skill"])
        XCTAssertNil(app.editor.skillIntakeMessage)
        let content = try requestContent(SkillContentRequest.self, from: fake.revisionRequests[0]).content
        XCTAssertEqual(content.description, "Review code")
        XCTAssertEqual(content.requiredSemantics.invocation.raw, "modelSelectable")
        XCTAssertEqual(content.files.count, 2)
        let skillFile = try XCTUnwrap(content.files.first { $0.relativePath == "SKILL.md" })
        let scriptFile = try XCTUnwrap(content.files.first { $0.relativePath == "scripts/run.sh" })
        XCTAssertEqual(skillFile.text, expectedSkill)
        XCTAssertEqual(skillFile.byteLength, expectedSkill.utf8.count)
        XCTAssertEqual(skillFile.digest.raw, sha256(expectedSkill))
        XCTAssertEqual(skillFile.mediaType, "text/markdown")
        XCTAssertFalse(skillFile.executable)
        XCTAssertEqual(scriptFile.text, script)
        XCTAssertEqual(scriptFile.byteLength, script.utf8.count)
        XCTAssertEqual(scriptFile.digest.raw, sha256(script))
        XCTAssertEqual(scriptFile.mediaType, "text/x-shellscript")
        XCTAssertTrue(scriptFile.executable)
        XCTAssertNotEqual(skillFile.digest, scriptFile.digest)
        XCTAssertFalse(expectedSkill.contains("disable-model-invocation"))
    }

    func testSkillPreviewRejectsNameMismatchAndDoesNotSave() async throws {
        let (app, hub, fake) = try await makeTypedCreationApp()
        app.editor.beginNewDraft(kind: .skill)
        app.editor.title = "Review Skill"
        app.editor.slug = "review-skill"
        app.editor.body = "---\nname: other-name\ndescription: >\n  Operate the Inwit learning app over HTTP\n  from the draft.\n---\n\nUse the folder.\n"
        let description = try XCTUnwrap(app.editor.skillFrontmatter.description)
        XCTAssertEqual(app.editor.skillFrontmatter.name, "other-name")
        XCTAssertTrue(description.contains("Operate the Inwit learning app over HTTP from the draft."))
        XCTAssertFalse(description.contains("HTTP\n"))
        XCTAssertTrue(app.editor.skillFrontmatter.body.contains("Use the folder."))
        XCTAssertNil(app.editor.skillFrontmatter.disableModelInvocation)
        XCTAssertTrue(app.editor.skillIssues.contains { $0.contains("other-name") && $0.contains("review-skill") })

        let revision = await app.editor.createAssetAndRevision()

        XCTAssertNil(revision)
        XCTAssertEqual(hub.createAssetRequests.count, 0)
        XCTAssertTrue(fake.revisionRequests.isEmpty)
        XCTAssertEqual(app.editor.body.contains("other-name"), true)
    }

    func testEmptySkillDescriptionDoesNotSave() async throws {
        let (app, hub, fake) = try await makeTypedCreationApp()
        app.editor.beginNewDraft(kind: .skill)
        app.editor.title = "Review Skill"
        app.editor.slug = "review-skill"
        app.editor.body = "---\nname: review-skill\ndescription: \"\"\n---\n\nText.\n"

        let revision = await app.editor.createAssetAndRevision()

        XCTAssertNil(revision)
        XCTAssertTrue(app.editor.skillIssues.contains { $0.contains("description") })
        XCTAssertEqual(hub.createAssetRequests.count, 0)
        XCTAssertTrue(fake.revisionRequests.isEmpty)
    }

    func testRemovingSkillMarkdownKeepsTheFile() async throws {
        let (app, _, _) = try await makeTypedCreationApp()
        app.editor.beginNewDraft(kind: .skill)
        app.editor.removeSkillFile(relativePath: "SKILL.md")

        XCTAssertEqual(app.editor.skillIntakeMessage, SkillIntakeError.cannotRemoveSkillMarkdown.errorDescription)
        XCTAssertNotNil(app.editor.skillFiles.first { $0.relativePath == "SKILL.md" })
    }

    func testInjectedImporterAdoptsLocalPackageAndReportsGitHubFailure() async throws {
        let (app, hub, fake) = try await makeTypedCreationApp()
        let skill = "---\nname: review-skill\ndescription: \"Imported\"\n---\n\nImported body.\n"
        let note = "see also\n"
        let draft = SkillPackageDraft(
            suggestedSlug: "review-skill",
            description: "Imported",
            files: [
                SkillPackageFile(relativePath: "SKILL.md", text: skill, mediaType: "text/markdown", executable: false),
                SkillPackageFile(relativePath: "references/open.md", text: note, mediaType: "text/markdown", executable: false),
                SkillPackageFile(relativePath: "scripts/run.sh", text: "echo imported\n", mediaType: "text/x-shellscript", executable: true),
            ]
        )
        app.editor.skillImporter = StubSkillPackageImporter(
            directory: .success(draft),
            github: .failure(.transport("404 Not Found"))
        )
        app.editor.beginNewDraft(kind: .skill)
        let template = app.editor.body
        app.editor.githubSkillURL = "https://github.com/ximing/inwit/tree/master/skills/inwit"
        await app.editor.importGitHubSkill()

        XCTAssertEqual(app.editor.skillIntakeMessage, "404 Not Found")
        XCTAssertEqual(app.editor.body, template)
        XCTAssertTrue(fake.revisionRequests.isEmpty)

        app.editor.importLocalSkillDirectory(url: URL(fileURLWithPath: "/tmp/skill-package-test", isDirectory: true))
        XCTAssertNil(app.editor.skillIntakeMessage)
        XCTAssertEqual(app.editor.skillFiles.map(\.relativePath), ["SKILL.md", "references/open.md", "scripts/run.sh"])
        XCTAssertEqual(app.editor.skillFiles.first { $0.relativePath == "scripts/run.sh" }?.executable, true)
        XCTAssertEqual(app.editor.body, skill)

        app.editor.title = "Imported Skill"
        app.editor.slug = "review-skill"
        let saved = try skillPackageRevision(
            assetID: ModelTestIDs.skillAsset,
            id: ModelTestIDs.revision2,
            files: [
                (path: "SKILL.md", text: skill, mediaType: "text/markdown", executable: false),
                (path: "references/open.md", text: note, mediaType: "text/markdown", executable: false),
                (path: "scripts/run.sh", text: "echo imported\n", mediaType: "text/x-shellscript", executable: true),
            ]
        )
        try stubSuccessfulCreate(fake: fake, assetID: ModelTestIDs.skillAsset, kind: "skill", saved: saved)
        let revision = await app.editor.createAssetAndRevision()

        XCTAssertEqual(revision, saved)
        XCTAssertEqual(hub.createAssetRequests.count, 1)
        let content = try requestContent(SkillContentRequest.self, from: fake.revisionRequests[0]).content
        XCTAssertEqual(content.description, "Imported")
        XCTAssertEqual(content.files.map(\.relativePath), ["SKILL.md", "references/open.md", "scripts/run.sh"])
        XCTAssertEqual(content.files.map(\.text), [skill, note, "echo imported\n"])
        XCTAssertEqual(content.files.map(\.executable), [false, false, true])
        XCTAssertEqual(content.files.map { $0.digest.raw }, [sha256(skill), sha256(note), sha256("echo imported\n")])
    }

    func testNewCommandPreservesCommandSemanticsAndNativeEntry() async throws {
        let (app, hub, fake) = try await makeTypedCreationApp()
        let assetID = ModelTestIDs.promptAsset
        let content = commandContent(callName: "run-checks", body: "Run all checks.\n")
        let saved = try typedRevision(
            assetID: assetID,
            id: ModelTestIDs.revision2,
            kind: "command",
            content: content
        )
        try stubSuccessfulCreate(fake: fake, assetID: assetID, kind: "command", saved: saved)

        app.editor.beginNewDraft(kind: .command)
        app.editor.title = "Run Checks"
        app.editor.slug = "run-checks"
        app.editor.summary = "Run repository checks"
        app.editor.body = "Run all checks.\n"
        let revision = await app.editor.createAssetAndRevision()

        XCTAssertEqual(revision, saved)
        XCTAssertEqual(hub.createAssetRequests.map(\.kind), ["command"])
        let decoded = try requestContent(CommandContentRequest.self, from: fake.revisionRequests[0]).content
        XCTAssertEqual(decoded.callName, "run-checks")
        XCTAssertEqual(decoded.body, "Run all checks.\n")
        XCTAssertEqual(decoded.invocation, "userOnly")
        XCTAssertTrue(decoded.disableModelInvocation)
        XCTAssertTrue(decoded.nativeEntry.claudeCommand)
        XCTAssertFalse(decoded.nativeEntry.grokCommand)
        XCTAssertFalse(decoded.nativeEntry.codexPreset)
        XCTAssertNil(decoded.codexPreset)
        guard case let .object(rawContent) = fake.revisionRequests[0].content else {
            return XCTFail("Command content must be an object")
        }
        XCTAssertEqual(rawContent["kind"], .string("command"))
        XCTAssertNil(rawContent["variables"])
    }

    func testNewRulePreservesConditionalFieldsAndTargets() async throws {
        let (app, hub, fake) = try await makeTypedCreationApp()
        let assetID = ModelTestIDs.otherPromptAsset
        let content = ruleContent()
        let saved = try typedRevision(
            assetID: assetID,
            id: ModelTestIDs.revision2,
            kind: "rule",
            content: content
        )
        try stubSuccessfulCreate(fake: fake, assetID: assetID, kind: "rule", saved: saved)

        app.editor.beginNewDraft(kind: .rule)
        app.editor.title = "Review Rule"
        app.editor.slug = "review-rule"
        let revision = await app.editor.createAssetAndRevision()

        XCTAssertEqual(revision, saved)
        XCTAssertEqual(hub.createAssetRequests.map(\.kind), ["rule"])
        let decoded = try requestContent(RuleContentRequest.self, from: fake.revisionRequests[0]).content
        XCTAssertEqual(decoded.body, "Prefer small, reviewable changes.\n")
        XCTAssertEqual(decoded.pathPatterns, ["**/*"])
        XCTAssertEqual(decoded.matchBase.raw, "project")
        XCTAssertEqual(decoded.triggerEvents.map(\.raw), ["read", "write"])
        XCTAssertEqual(decoded.scope.raw, "project")
        XCTAssertEqual(decoded.targets.count, 1)
        XCTAssertEqual(decoded.targets[0].product.raw, "claude")
        XCTAssertEqual(decoded.targets[0].nativeEntry, "paths")
        XCTAssertTrue(decoded.perTargetOptions.isEmpty)
        guard case let .object(rawContent) = fake.revisionRequests[0].content else {
            return XCTFail("Rule content must be an object")
        }
        XCTAssertEqual(rawContent["kind"], .string("rule"))
        XCTAssertNil(rawContent["variables"])
    }

    func testSkillRevisionConflictRetainsDraftAndExplicitRetryOnlyCreatesRevision() async throws {
        let (app, hub, fake) = try await makeTypedCreationApp()
        let assetID = ModelTestIDs.skillAsset
        let body = "---\nname: retry-skill\ndescription: Retry\n---\n\n你好，Skill 🙂\n"
        let conflict = HubClientError.conflict(
            HubServerError(status: 409, code: "STALE_HEAD", message: "Head changed.", details: nil)
        )
        fake.createAssetResult = .success(try ModelTestFixtures.asset(id: assetID, kind: "skill", head: nil))
        fake.createRevisionResult = .failure(conflict)

        app.editor.beginNewDraft(kind: .skill)
        app.editor.title = "Retry Skill"
        app.editor.slug = "retry-skill"
        app.editor.summary = "Retry"
        app.editor.body = body
        let first = await app.editor.createAssetAndRevision()

        XCTAssertNil(first)
        XCTAssertEqual(hub.createAssetRequests.count, 1)
        XCTAssertEqual(fake.revisionRequests.count, 1)
        XCTAssertEqual(app.editor.assetID, assetID)
        XCTAssertEqual(app.editor.body, body)
        guard case let .object(preservedContent)? = app.editor.content else {
            return XCTFail("Skill draft content was not preserved")
        }
        XCTAssertEqual(preservedContent["kind"], .string("skill"))
        XCTAssertEqual(preservedContent["description"], .string("Retry"))
        XCTAssertNotNil(preservedContent["requiredSemantics"])
        XCTAssertNotNil(preservedContent["optionalExtensions"])
        XCTAssertNotNil(preservedContent["files"])
        XCTAssertNil(preservedContent["variables"])
        XCTAssertNil(app.editor.baseRevisionID)
        XCTAssertTrue(app.editor.baseConflict)
        XCTAssertEqual(app.editor.failure?.status, 409)
        XCTAssertFalse(app.editor.revisionSaved)

        let saved = try ModelTestFixtures.skillRevision(
            assetID: assetID,
            id: ModelTestIDs.revision2,
            body: body
        )
        fake.createRevisionResult = .success(saved)
        fake.assetResults[assetID] = .success(
            try ModelTestFixtures.asset(id: assetID, kind: "skill", head: ModelTestIDs.revision2)
        )
        fake.revisionResults["\(assetID)/\(ModelTestIDs.revision2)"] = .success(saved)
        let second = await app.editor.createAssetAndRevision()

        XCTAssertEqual(second, saved)
        XCTAssertEqual(hub.createAssetRequests.count, 1)
        XCTAssertEqual(fake.revisionRequests.count, 2)
        XCTAssertTrue(app.editor.revisionSaved)
        XCTAssertEqual(app.editor.headRevision, saved)
        guard case let .object(content) = fake.revisionRequests[0].content,
              case let .array(files)? = content["files"],
              case let .object(file)? = files.first
        else {
            return XCTFail("Skill file shape was not preserved after conflict")
        }
        XCTAssertEqual(file["text"], .string(body))
        XCTAssertEqual(file["byteLength"], .number(Double(body.utf8.count)))
        XCTAssertEqual(file["digest"], .string(sha256(body)))
    }
}

@MainActor
private func makeTypedCreationApp() async throws -> (AppModel, TypedCreationHub, FakeHub) {
    let fake = FakeHub()
    fake.loginResult = .success(LoginResponse(token: "session-bearer"))
    fake.issueResult = .success(try modelDecode(IssueAccessTokenResponse.self, [
        "accessToken": [
            "id": "12121212-1212-4121-8121-121212121212",
            "userId": "11111111-1111-4111-8111-111111111111",
            "deviceId": NSNull(),
            "preview": "ah_pat_abcd",
            "createdAt": ModelTestFixtures.timestamp,
            "revokedAt": NSNull(),
        ],
        "token": "ah_pat_plaintext_0123456789",
    ]))
    fake.meResult = .success(try modelDecode(Me.self, [
        "account": [
            "id": "11111111-1111-4111-8111-111111111111",
            "displayName": "agent-hub",
            "createdAt": ModelTestFixtures.timestamp,
        ],
        "devices": [],
    ]))
    let hub = TypedCreationHub(base: fake)
    let app = AppModel { _ in hub }
    await app.session.signIn(displayName: "agent-hub", password: "secret")
    XCTAssertTrue(app.session.authenticated)
    return (app, hub, fake)
}

@MainActor
private func stubSuccessfulCreate(fake: FakeHub, assetID: String, kind: String, saved: Revision) throws {
    fake.createAssetResult = .success(try ModelTestFixtures.asset(id: assetID, kind: kind, head: nil))
    fake.createRevisionResult = .success(saved)
    fake.assetResults[assetID] = .success(
        try ModelTestFixtures.asset(id: assetID, kind: kind, head: saved.id.raw)
    )
    fake.revisionResults["\(assetID)/\(saved.id.raw)"] = .success(saved)
}

private func requestContent<T: Decodable>(
    _ type: T.Type,
    from request: CreateRevisionRequest
) throws -> T {
    let data = try JSONEncoder().encode(request.content)
    return try JSONDecoder().decode(type, from: data)
}

private func typedRevision(
    assetID: String,
    id: String,
    kind: String,
    content: JSONValue
) throws -> Revision {
    let contentObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(content))
    return try modelDecode(Revision.self, [
        "id": id,
        "assetId": assetID,
        "kind": kind,
        "baseRevisionId": NSNull(),
        "contentDigest": ModelTestFixtures.digest,
        "sourceObjectKey": NSNull(),
        "manifest": [],
        "content": contentObject,
        "createdAt": ModelTestFixtures.timestamp,
    ])
}

private func commandContent(callName: String, body: String) -> JSONValue {
    .object([
        "kind": .string("command"),
        "callName": .string(callName),
        "description": .string("Run repository checks"),
        "argumentHint": .null,
        "body": .string(body),
        "parameters": .array([]),
        "invocation": .string("userOnly"),
        "disableModelInvocation": .bool(true),
        "nativeEntry": .object([
            "claudeCommand": .bool(true),
            "grokCommand": .bool(false),
            "codexPreset": .bool(false),
        ]),
        "codexPreset": .null,
    ])
}

private func ruleContent() -> JSONValue {
    .object([
        "kind": .string("rule"),
        "body": .string("Prefer small, reviewable changes.\n"),
        "pathPatterns": .array([.string("**/*")]),
        "matchBase": .string("project"),
        "triggerEvents": .array([.string("read"), .string("write")]),
        "scope": .string("project"),
        "targets": .array([
            .object(["product": .string("claude"), "nativeEntry": .string("paths")]),
        ]),
        "perTargetOptions": .array([]),
    ])
}

private func sha256(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
}

private func skillPackageRevision(
    assetID: String,
    id: String,
    files: [(path: String, text: String, mediaType: String, executable: Bool)]
) throws -> Revision {
    let fileObjects: [[String: Any]] = files.map { file in
        [
            "relativePath": file.path,
            "byteLength": file.text.utf8.count,
            "digest": sha256(file.text),
            "mediaType": file.mediaType,
            "executable": file.executable,
            "text": file.text,
        ]
    }
    return try modelDecode(Revision.self, [
        "id": id,
        "assetId": assetID,
        "kind": "skill",
        "baseRevisionId": NSNull(),
        "contentDigest": ModelTestFixtures.digest,
        "sourceObjectKey": NSNull(),
        "manifest": [],
        "content": [
            "kind": "skill",
            "description": "Imported",
            "requiredSemantics": [
                "invocation": "userOnly",
                "toolAuthorization": false,
                "subAgent": false,
                "dynamicPreprocess": false,
            ],
            "optionalExtensions": [],
            "files": fileObjects,
        ],
        "createdAt": ModelTestFixtures.timestamp,
    ])
}

private struct StubSkillPackageImporter: SkillPackageImporting {
    var directory: Result<SkillPackageDraft, SkillIntakeError>
    var github: Result<SkillPackageDraft, SkillIntakeError>

    func readLocalDirectory(url: URL) throws -> SkillPackageDraft {
        _ = url
        return try directory.get()
    }

    func importGitHub(urlString: String) async throws -> SkillPackageDraft {
        _ = urlString
        return try github.get()
    }
}

@MainActor
private final class TypedCreationHub: HubAPI {
    let base: FakeHub
    var createAssetRequests: [CreateAssetRequest] = []

    init(base: FakeHub) {
        self.base = base
    }

    func login(_ request: LoginRequest) async throws -> LoginResponse {
        try await base.login(request)
    }

    func issueAccessToken(_ request: IssueAccessTokenBody, idempotencyKey: String?) async throws -> IssueAccessTokenResponse {
        try await base.issueAccessToken(request, idempotencyKey: idempotencyKey)
    }

    func me() async throws -> Me {
        try await base.me()
    }

    func createDevice(_ request: CreateDeviceRequest, idempotencyKey: String?) async throws -> Device {
        try await base.createDevice(request, idempotencyKey: idempotencyKey)
    }

    func createProject(_ request: CreateProjectRequest, idempotencyKey: String?) async throws -> Project {
        try await base.createProject(request, idempotencyKey: idempotencyKey)
    }

    func putDeviceProject(
        id: String,
        request: PutDeviceProjectRequest,
        idempotencyKey: String?
    ) async throws -> DeviceProject {
        try await base.putDeviceProject(id: id, request: request, idempotencyKey: idempotencyKey)
    }

    func putAgentProfile(
        deviceId: String,
        profileId: String,
        request: PutAgentProfileRequest,
        idempotencyKey: String?
    ) async throws -> AgentProfile {
        try await base.putAgentProfile(
            deviceId: deviceId,
            profileId: profileId,
            request: request,
            idempotencyKey: idempotencyKey
        )
    }

    func listAssets(_ query: AssetListQuery) async throws -> AssetPage {
        try await base.listAssets(query)
    }

    func asset(id: String) async throws -> Asset {
        try await base.asset(id: id)
    }

    func updateAsset(id: String, request: UpdateAssetRequest, idempotencyKey: String?) async throws -> Asset {
        try await base.updateAsset(id: id, request: request, idempotencyKey: idempotencyKey)
    }

    func listRevisions(assetId: String, query: PageQuery) async throws -> RevisionPage {
        try await base.listRevisions(assetId: assetId, query: query)
    }

    func revision(assetId: String, revisionId: String) async throws -> Revision {
        try await base.revision(assetId: assetId, revisionId: revisionId)
    }

    func createAsset(_ request: CreateAssetRequest, idempotencyKey: String?) async throws -> Asset {
        createAssetRequests.append(request)
        return try await base.createAsset(request, idempotencyKey: idempotencyKey)
    }

    func createRevision(
        assetId: String,
        request: CreateRevisionRequest,
        idempotencyKey: String?
    ) async throws -> Revision {
        try await base.createRevision(assetId: assetId, request: request, idempotencyKey: idempotencyKey)
    }

    func createBinding(_ request: BindingCreateRequest, idempotencyKey: String?) async throws -> Binding {
        try await base.createBinding(request, idempotencyKey: idempotencyKey)
    }

    func binding(id: String) async throws -> Binding {
        try await base.binding(id: id)
    }

    func patchBinding(id: String, request: PatchBindingRequest, idempotencyKey: String?) async throws -> Binding {
        try await base.patchBinding(id: id, request: request, idempotencyKey: idempotencyKey)
    }

    func deleteBinding(id: String, idempotencyKey: String?) async throws -> Binding {
        try await base.deleteBinding(id: id, idempotencyKey: idempotencyKey)
    }

    func job(id: String) async throws -> Job {
        try await base.job(id: id)
    }

    func createDeploymentPlan(
        _ request: CreateDeploymentPlanBody,
        idempotencyKey: String?
    ) async throws -> DeploymentPlan {
        try await base.createDeploymentPlan(request, idempotencyKey: idempotencyKey)
    }

    func beginDeployment(
        planId: String,
        request: BeginDeploymentBody,
        idempotencyKey: String?
    ) async throws -> BeginDeploymentResponse {
        try await base.beginDeployment(planId: planId, request: request, idempotencyKey: idempotencyKey)
    }
}
