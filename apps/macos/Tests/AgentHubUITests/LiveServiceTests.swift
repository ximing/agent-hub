import AgentHubContract
import AgentHubCore
import AgentHubUI
import CryptoKit
import XCTest

@MainActor
final class LiveServiceTests: XCTestCase {
    func testViewModelAgainst3040() async throws {
        guard ProcessInfo.processInfo.environment["AGENT_HUB_LIVE"] == "1" else {
            throw XCTSkip("Set AGENT_HUB_LIVE=1 to exercise http://127.0.0.1:3040")
        }
        let password = ProcessInfo.processInfo.environment["AGENT_HUB_PASSWORD"] ?? ""
        try XCTSkipIf(password.isEmpty, "AGENT_HUB_PASSWORD is not set")
        let base = URL(string: "http://127.0.0.1:3040")!
        let model = AppModel { token in
            LiveHubAPI(baseURL: base, bearerToken: token)
        }
        await model.session.signIn(displayName: "agent-hub", password: password)
        XCTAssertEqual(model.session.lastLoginFieldNames, ["displayName", "password"])
        if let failure = model.session.failure {
            XCTFail("login failed \(failure.code) \(failure.message)")
            return
        }
        XCTAssertTrue(model.session.authenticated)
        XCTAssertTrue(model.session.presentsSuccess)

        var counts: [String] = []
        for kind in AssetKind.allCases {
            await model.reloadKind(kind)
            if let failure = model.browser.failure {
                XCTFail("list \(kind.rawValue) failed \(failure.code) \(failure.message)")
                return
            }
            XCTAssertTrue(model.browser.phase == .empty || model.browser.phase == .ready)
            if model.browser.assets.isEmpty {
                XCTAssertFalse(model.browser.presentsSuccess)
            }
            counts.append("\(kind.rawValue)=\(model.browser.assets.count)")
        }

        model.browser.kind = .prompt
        model.browser.query = "zzzz-no-such-t09"
        await model.browser.load()
        if let failure = model.browser.failure {
            XCTFail("empty search failed \(failure.code) \(failure.message)")
            return
        }
        XCTAssertEqual(model.browser.phase, .empty)
        XCTAssertFalse(model.browser.presentsSuccess)

        let slug = "t09-ui-\(Int(Date().timeIntervalSince1970))"
        model.prompt.title = "T09 UI probe"
        model.prompt.slug = slug
        model.prompt.slugTouched = true
        model.prompt.body = "Summarize {{topic}}."
        model.prompt.syncVariablesFromBody()
        model.prompt.updateValue(name: "topic", value: "macOS")
        await model.createPrompt()
        let assetID = try XCTUnwrap(model.prompt.assetID)
        if !model.prompt.revisionSaved {
            let code = try XCTUnwrap(model.prompt.failure?.code)
            print("LIVE revision=\(code)")
            XCTAssertFalse(code.isEmpty)
            XCTAssertFalse(model.prompt.presentsSuccess)
        } else {
            print("LIVE revision=saved")
        }
        model.revisions.open(assetID: assetID)
        XCTAssertFalse(model.revisions.presentsSuccess)
        print("LIVE revisions=\(model.revisions.visible.count) listed=\(model.browser.assets.contains(where: { $0.slug == slug }))")
        XCTAssertTrue(model.browser.assets.contains(where: { $0.slug == slug }))

        model.browser.kind = .prompt
        model.browser.query = "T09 UI probe"
        await model.browser.load()
        if let failure = model.browser.failure {
            XCTFail("search created prompt failed \(failure.code) \(failure.message)")
            return
        }
        XCTAssertTrue(model.browser.assets.contains(where: { $0.slug == slug }))
        XCTAssertTrue(model.browser.presentsSuccess)

        model.prompt.requestCopy()
        XCTAssertEqual(model.prompt.copyText, "Summarize macOS.")
        XCTAssertEqual(model.prompt.copyBlocked, [])

        model.binding.scope = "project"
        model.binding.projectID = ""
        await model.binding.submit(assetID: assetID)
        XCTAssertFalse(model.binding.installed)
        XCTAssertEqual(model.binding.statusTitle, "未安装")
        if model.binding.accepted {
            print("LIVE binding=accepted \(model.binding.bindingID ?? "")")
        } else {
            let code = try XCTUnwrap(model.binding.failure?.code)
            print("LIVE binding=\(code)")
            XCTAssertFalse(code.isEmpty)
        }

        await model.deploy.attempt()
        XCTAssertFalse(model.deploy.installed)
        XCTAssertEqual(model.deploy.statusTitle, "未安装")
        XCTAssertEqual(model.deploy.localGateCode, "PRECONDITION_FAILED")
        let serverCode = try XCTUnwrap(model.deploy.serverCode)
        XCTAssertFalse(serverCode.isEmpty)
        print("LIVE kinds=\(counts.joined(separator: ",")) asset=\(assetID) deploy=\(serverCode) begin=\(model.deploy.beginAttempted) installed=\(model.deploy.installed)")

        let live = try XCTUnwrap(model.session.api as? LiveHubAPI)
        let commandSlug = "t09-cmd-\(Int(Date().timeIntervalSince1970))"
        let command = try await live.createAsset(
            CreateAssetRequest(
                kind: "command",
                slug: commandSlug,
                title: "本机调试命令",
                description: nil,
                tags: [],
                favorite: false,
                source: nil
            ),
            idempotencyKey: UUID().uuidString
        )
        _ = try await live.createRevision(
            assetId: command.id.raw,
            request: CreateRevisionRequest(
                baseRevisionId: nil,
                content: .object([
                    "kind": .string("command"),
                    "callName": .string(commandSlug),
                    "description": .string("debug"),
                    "argumentHint": .null,
                    "body": .string("Say debug."),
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
            ),
            idempotencyKey: UUID().uuidString
        )
        await model.deploy.attempt(asset: command)
        print("LIVE command deploy=\(model.deploy.serverCode ?? "") installed=\(model.deploy.installed) message=\(model.deploy.serverMessage) path=\(model.deploy.sandboxPath)")
        XCTAssertTrue(model.deploy.installed, model.deploy.serverMessage)

        let skillSlug = "t09-skill-\(Int(Date().timeIntervalSince1970))"
        let skillText = "---\nname: \(skillSlug)\ndescription: Debug skill\ndisable-model-invocation: true\n---\n\nUse this skill.\n"
        let skillDigest = SHA256.hash(data: Data(skillText.utf8)).map { String(format: "%02x", $0) }.joined()
        let skill = try await live.createAsset(
            CreateAssetRequest(
                kind: "skill",
                slug: skillSlug,
                title: "本机调试技能",
                description: "Debug skill",
                tags: [],
                favorite: false,
                source: nil
            ),
            idempotencyKey: UUID().uuidString
        )
        _ = try await live.createRevision(
            assetId: skill.id.raw,
            request: CreateRevisionRequest(
                baseRevisionId: nil,
                content: .object([
                    "kind": .string("skill"),
                    "description": .string("Debug skill"),
                    "requiredSemantics": .object([
                        "invocation": .string("userOnly"),
                        "toolAuthorization": .bool(false),
                        "subAgent": .bool(false),
                        "dynamicPreprocess": .bool(false),
                    ]),
                    "optionalExtensions": .array([]),
                    "files": .array([
                        .object([
                            "relativePath": .string("SKILL.md"),
                            "byteLength": .number(Double(skillText.utf8.count)),
                            "digest": .string(skillDigest),
                            "mediaType": .string("text/markdown"),
                            "executable": .bool(false),
                            "text": .string(skillText),
                        ]),
                    ]),
                ])
            ),
            idempotencyKey: UUID().uuidString
        )
        await model.deploy.attempt(asset: skill)
        print("LIVE skill deploy=\(model.deploy.serverCode ?? "") installed=\(model.deploy.installed) message=\(model.deploy.serverMessage)")
        XCTAssertTrue(model.deploy.installed, model.deploy.serverMessage)
    }
}
