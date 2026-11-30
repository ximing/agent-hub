import AgentHubContract
import AgentHubCore
import AgentHubUI
import CryptoKit
import XCTest

@MainActor
final class AssetEditorModelTests: XCTestCase {
    func testSkillSaveUsesRawUTF8SHA256AndByteLength() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let asset = try ModelTestFixtures.asset(
            id: ModelTestIDs.skillAsset,
            kind: "skill",
            head: ModelTestIDs.revision1
        )
        let originalBody = "old"
        let original = try ModelTestFixtures.skillRevision(
            assetID: asset.id.raw,
            id: ModelTestIDs.revision1,
            body: originalBody
        )
        fake.assetResults[asset.id.raw] = .success(asset)
        fake.revisionResults["\(asset.id.raw)/\(ModelTestIDs.revision1)"] = .success(original)
        await app.editor.load(assetID: asset.id.raw)

        let body = "---\nname: review\ndescription: \"你好，Skill 🙂\"\n---\n\n{{topic}}\n"
        app.editor.body = body
        let saved = try ModelTestFixtures.skillRevision(
            assetID: asset.id.raw,
            id: ModelTestIDs.revision2,
            baseRevisionID: ModelTestIDs.revision1,
            body: body
        )
        fake.createRevisionResult = .success(saved)
        _ = await app.editor.saveRevision()

        let request = try XCTUnwrap(fake.revisionRequests.last)
        XCTAssertEqual(request.baseRevisionId, ModelTestIDs.revision1)
        guard case let .object(content) = request.content,
              case let .array(files)? = content["files"],
              case let .object(file) = files[0]
        else {
            return XCTFail("Skill content did not retain its files shape")
        }
        let expectedDigest = SHA256.hash(data: Data(body.utf8)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(file["text"], .string(body))
        XCTAssertEqual(file["byteLength"], .number(Double(body.utf8.count)))
        XCTAssertEqual(file["digest"], .string(expectedDigest))

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let jsonStringData = try encoder.encode(JSONValue.string(body))
        let oldJSONDigest = SHA256.hash(data: jsonStringData).map { String(format: "%02x", $0) }.joined()
        XCTAssertNotEqual(expectedDigest, oldJSONDigest)
        XCTAssertEqual(file["digest"], .string(expectedDigest))
    }

    func testOpeningSkillRevisionLoadsEveryFile() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let skill = "---\nname: review\ndescription: Debug skill\n---\n\nUse it.\n"
        let script = "echo ok\n"
        let asset = try ModelTestFixtures.asset(
            id: ModelTestIDs.skillAsset,
            kind: "skill",
            head: ModelTestIDs.revision1
        )
        let revision = try modelDecode(Revision.self, [
            "id": ModelTestIDs.revision1,
            "assetId": asset.id.raw,
            "kind": "skill",
            "baseRevisionId": NSNull(),
            "contentDigest": ModelTestFixtures.digest,
            "sourceObjectKey": NSNull(),
            "manifest": [],
            "content": [
                "kind": "skill",
                "description": "Debug skill",
                "requiredSemantics": [
                    "invocation": "userOnly",
                    "toolAuthorization": false,
                    "subAgent": false,
                    "dynamicPreprocess": false,
                ],
                "optionalExtensions": [],
                "files": [
                    [
                        "relativePath": "SKILL.md",
                        "byteLength": skill.utf8.count,
                        "digest": SHA256.hash(data: Data(skill.utf8)).map { String(format: "%02x", $0) }.joined(),
                        "mediaType": "text/markdown",
                        "executable": false,
                        "text": skill,
                    ],
                    [
                        "relativePath": "scripts/run.sh",
                        "byteLength": script.utf8.count,
                        "digest": SHA256.hash(data: Data(script.utf8)).map { String(format: "%02x", $0) }.joined(),
                        "mediaType": "text/x-shellscript",
                        "executable": true,
                        "text": script,
                    ],
                ],
            ],
            "createdAt": ModelTestFixtures.timestamp,
        ])
        fake.assetResults[asset.id.raw] = .success(asset)
        fake.revisionResults["\(asset.id.raw)/\(ModelTestIDs.revision1)"] = .success(revision)

        await app.editor.load(assetID: asset.id.raw)

        XCTAssertEqual(app.editor.body, skill)
        XCTAssertEqual(app.editor.skillFiles.map(\.relativePath), ["SKILL.md", "scripts/run.sh"])
        XCTAssertEqual(app.editor.skillFiles.first { $0.relativePath == "scripts/run.sh" }?.executable, true)
        XCTAssertEqual(app.editor.skillFiles.first { $0.relativePath == "scripts/run.sh" }?.text, script)
        XCTAssertTrue(app.editor.skillIssues.isEmpty)
    }

    func testRevisionConflictPreservesBodyContentAndBase() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        let asset = try ModelTestFixtures.asset()
        let revision = try ModelTestFixtures.promptRevision(
            assetID: asset.id.raw,
            id: ModelTestIDs.revision1,
            body: "server body"
        )
        fake.assetResults[asset.id.raw] = .success(asset)
        fake.revisionResults["\(asset.id.raw)/\(ModelTestIDs.revision1)"] = .success(revision)
        await app.editor.load(assetID: asset.id.raw)

        app.editor.body = "unsaved draft {{topic}}"
        let draftContent = app.editor.content
        fake.createRevisionResult = .failure(
            HubClientError.conflict(
                HubServerError(status: 409, code: "STALE_HEAD", message: "Head changed.", details: nil)
            )
        )
        let result = await app.editor.saveRevision()

        XCTAssertNil(result)
        XCTAssertTrue(app.editor.baseConflict)
        XCTAssertFalse(app.editor.revisionSaved)
        XCTAssertEqual(app.editor.failure?.status, 409)
        XCTAssertEqual(app.editor.body, "unsaved draft {{topic}}")
        XCTAssertEqual(app.editor.content, draftContent)
        XCTAssertEqual(app.editor.baseRevisionID, ModelTestIDs.revision1)
        XCTAssertEqual(app.editor.currentHeadRevisionID, ModelTestIDs.revision1)
        XCTAssertFalse(app.editor.isSaving)
    }
}

@MainActor
func makeModelTestApp(fake: FakeHub, runtime: RuntimeDependencies = .live,
                      checkSettings: BackgroundCheckSettings = .standard) async throws -> AppModel {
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
    let app = AppModel(runtime: runtime, checkSettings: checkSettings) { _ in fake }
    await app.session.signIn(displayName: "agent-hub", password: "secret")
    XCTAssertTrue(app.session.authenticated)
    return app
}

func modelDecode<T: Decodable>(_ type: T.Type, _ object: [String: Any]) throws -> T {
    let data = try JSONSerialization.data(withJSONObject: object)
    return try JSONDecoder().decode(type, from: data)
}

enum ModelTestIDs {
    static let promptAsset = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
    static let otherPromptAsset = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
    static let skillAsset = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
    static let revision1 = "11111111-1111-4111-8111-111111111111"
    static let revision2 = "22222222-2222-4222-8222-222222222222"
    static let revision3 = "33333333-3333-4333-8333-333333333333"
    static let binding = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
    static let device = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"
    static let project = "ffffffff-ffff-4fff-8fff-ffffffffffff"
    static let job = "99999999-9999-4999-8999-999999999999"
}

enum ModelTestFixtures {
    static let timestamp = "2026-11-22T12:00:00.000Z"
    static let digest = String(repeating: "0", count: 64)

    static func asset(
        id: String = ModelTestIDs.promptAsset,
        kind: String = "prompt",
        head: String? = ModelTestIDs.revision1
    ) throws -> Asset {
        try modelDecode(Asset.self, [
            "id": id,
            "kind": kind,
            "slug": "review",
            "title": "Review",
            "description": NSNull(),
            "tags": ["prompt"],
            "favorite": false,
            "headRevisionId": head ?? NSNull(),
            "source": NSNull(),
            "createdAt": timestamp,
            "updatedAt": timestamp,
        ])
    }

    static func promptRevision(
        assetID: String = ModelTestIDs.promptAsset,
        id: String = ModelTestIDs.revision1,
        baseRevisionID: String? = nil,
        body: String = "Review {{topic}}",
        variables: [(name: String, required: Bool, detail: String?)] = [("topic", true, nil)]
    ) throws -> Revision {
        try modelDecode(Revision.self, [
            "id": id,
            "assetId": assetID,
            "kind": "prompt",
            "baseRevisionId": baseRevisionID ?? NSNull(),
            "contentDigest": digest,
            "sourceObjectKey": NSNull(),
            "manifest": [],
            "content": [
                "kind": "prompt",
                "description": NSNull(),
                "body": body,
                "variables": variables.map {
                    [
                        "name": $0.name,
                        "description": $0.detail.map { value in value as Any } ?? NSNull(),
                        "required": $0.required,
                    ]
                },
            ],
            "createdAt": timestamp,
        ])
    }

    static func skillRevision(
        assetID: String = ModelTestIDs.skillAsset,
        id: String = ModelTestIDs.revision1,
        baseRevisionID: String? = nil,
        body: String,
        invocation: String = "userOnly"
    ) throws -> Revision {
        let digest = SHA256.hash(data: Data(body.utf8)).map { String(format: "%02x", $0) }.joined()
        return try modelDecode(Revision.self, [
            "id": id,
            "assetId": assetID,
            "kind": "skill",
            "baseRevisionId": baseRevisionID ?? NSNull(),
            "contentDigest": self.digest,
            "sourceObjectKey": NSNull(),
            "manifest": [],
            "content": [
                "kind": "skill",
                "description": "Debug skill",
                "requiredSemantics": [
                    "invocation": invocation,
                    "toolAuthorization": false,
                    "subAgent": false,
                    "dynamicPreprocess": false,
                ],
                "optionalExtensions": [],
                "files": [[
                    "relativePath": "SKILL.md",
                    "byteLength": body.utf8.count,
                    "digest": digest,
                    "mediaType": "text/markdown",
                    "executable": false,
                    "text": body,
                ]],
            ],
            "createdAt": timestamp,
        ])
    }

    static func revisionPage(revisions: [Revision], nextCursor: String? = nil) throws -> RevisionPage {
        let encoder = JSONEncoder()
        let items = try revisions.map {
            try JSONSerialization.jsonObject(with: encoder.encode($0))
        }
        return try modelDecode(RevisionPage.self, ["items": items, "nextCursor": nextCursor ?? NSNull()])
    }

    static func assetPage(assets: [Asset], nextCursor: String? = nil) throws -> AssetPage {
        let encoder = JSONEncoder()
        let items = try assets.map {
            try JSONSerialization.jsonObject(with: encoder.encode($0))
        }
        return try modelDecode(AssetPage.self, ["items": items, "nextCursor": nextCursor ?? NSNull()])
    }

    static func binding(generation: String = "1", enabled: Bool = true) throws -> Binding {
        try modelDecode(Binding.self, [
            "id": ModelTestIDs.binding,
            "assetId": ModelTestIDs.promptAsset,
            "scope": "user",
            "projectId": NSNull(),
            "targets": [["product": "claude", "surface": "user", "nativeEntry": "prompt-copy"]],
            "revisionSelector": ["kind": "pinned", "revisionId": ModelTestIDs.revision1],
            "enabled": enabled,
            "generation": generation,
            "requiredSemantics": NSNull(),
            "createdAt": timestamp,
            "updatedAt": timestamp,
        ])
    }

    static func deviceProject(generation: String) throws -> DeviceProject {
        try modelDecode(DeviceProject.self, [
            "id": ModelTestIDs.project,
            "deviceId": ModelTestIDs.device,
            "projectId": ModelTestIDs.project,
            "localInstanceId": ModelTestIDs.device,
            "generation": generation,
            "createdAt": timestamp,
            "updatedAt": timestamp,
        ])
    }

    static func project(id: String = ModelTestIDs.project, name: String) throws -> Project {
        try modelDecode(Project.self, [
            "id": id,
            "name": name,
            "repositoryHint": NSNull(),
            "createdAt": timestamp,
            "updatedAt": timestamp,
        ])
    }

    static func job(status: String = "succeeded", id: String = ModelTestIDs.job) throws -> Job {
        try modelDecode(Job.self, [
            "id": id,
            "userId": "11111111-1111-4111-8111-111111111111",
            "type": "compile",
            "status": status,
            "payload": [:],
            "attempts": 1,
            "runAt": timestamp,
            "leaseId": NSNull(),
            "lastError": NSNull(),
            "createdAt": timestamp,
            "updatedAt": timestamp,
        ])
    }
}
