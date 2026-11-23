import AgentHubContract
import AgentHubCore
import AgentHubUI
import XCTest

@MainActor
final class ViewModelTests: XCTestCase {
    func testLoginRequestFieldIsDisplayName() async throws {
        let fake = FakeHub()
        fake.loginResult = .success(LoginResponse(token: "session-bearer"))
        fake.issueResult = .success(try decode(IssueAccessTokenResponse.self, Self.issuedToken))
        fake.meResult = .success(try decode(Me.self, Self.meJSON))
        let session = SessionModel { _ in fake }
        await session.signIn(displayName: "agent-hub", password: "secret")
        XCTAssertEqual(session.lastLoginDisplayName, "agent-hub")
        XCTAssertEqual(session.lastLoginFieldNames, ["displayName", "password"])
        XCTAssertFalse(session.lastLoginFieldNames.contains("username"))
        XCTAssertEqual(fake.loginRequests.map(\.displayName), ["agent-hub"])
        XCTAssertTrue(session.authenticated)
        XCTAssertTrue(session.presentsSuccess)
    }

    func testLogin401IsNotSuccessAndKeepsCode() async {
        let fake = FakeHub()
        fake.loginResult = .failure(
            HubClientError.http(
                HubServerError(status: 401, code: "UNAUTHENTICATED", message: "Authentication is required.", details: nil)
            )
        )
        let session = SessionModel { _ in fake }
        await session.signIn(displayName: "agent-hub", password: "secret")
        XCTAssertEqual(session.lastLoginFieldNames, ["displayName", "password"])
        XCTAssertFalse(session.authenticated)
        XCTAssertFalse(session.presentsSuccess)
        XCTAssertEqual(session.phase, .failed)
        XCTAssertEqual(session.failure?.code, "UNAUTHENTICATED")
        XCTAssertEqual(session.failure?.status, 401)
        XCTAssertNil(session.api)
    }

    func testUnknownErrorCodeIsNotRemapped() async throws {
        let app = try await signedInApp()
        app.fake.listError = HubClientError.http(
            HubServerError(status: 404, code: "FUTURE_CODE", message: "Reserved.", details: nil)
        )
        await app.model.browser.load()
        XCTAssertEqual(app.model.browser.failure?.code, "FUTURE_CODE")
        XCTAssertFalse(app.model.browser.presentsSuccess)
        XCTAssertEqual(app.model.browser.phase, .failed)
        XCTAssertTrue(app.model.browser.assets.isEmpty)
    }

    func testEmptyAssetListIsNotSuccess() async throws {
        let app = try await signedInApp()
        app.fake.pages["prompt"] = try decode(AssetPage.self, #"{"items":[],"nextCursor":null}"#)
        app.model.browser.kind = .prompt
        await app.model.browser.load()
        XCTAssertEqual(app.model.browser.phase, .empty)
        XCTAssertFalse(app.model.browser.presentsSuccess)
        XCTAssertNil(app.model.browser.failure)
        XCTAssertTrue(app.model.browser.assets.isEmpty)
        XCTAssertEqual(app.model.browser.lastQuery?.kind, "prompt")
        XCTAssertNil(app.model.browser.lastQuery?.q)
    }

    func testAssetList401IsNotSuccess() async throws {
        let app = try await signedInApp()
        app.fake.pages["command"] = try decode(AssetPage.self, Self.promptPage)
        app.model.browser.kind = .command
        await app.model.browser.load()
        XCTAssertTrue(app.model.browser.presentsSuccess)
        app.fake.listError = HubClientError.http(
            HubServerError(status: 401, code: "UNAUTHENTICATED", message: "Authentication is required.", details: nil)
        )
        await app.model.browser.load()
        XCTAssertFalse(app.model.browser.presentsSuccess)
        XCTAssertEqual(app.model.browser.failure?.code, "UNAUTHENTICATED")
        XCTAssertEqual(app.model.browser.phase, .failed)
        XCTAssertTrue(app.model.browser.assets.isEmpty)
    }

    func testFourKindsPassKindQuery() async throws {
        let app = try await signedInApp()
        for kind in AssetKind.allCases {
            app.fake.pages[kind.rawValue] = try decode(AssetPage.self, #"{"items":[],"nextCursor":null}"#)
            await app.model.reloadKind(kind)
            XCTAssertEqual(app.model.browser.lastQuery?.kind, kind.rawValue)
            XCTAssertFalse(app.model.browser.presentsSuccess)
        }
        XCTAssertEqual(app.fake.assetQueries.map(\.kind), AssetKind.allCases.map(\.rawValue))
    }

    func testSearchQueryIsPassedThrough() async throws {
        let app = try await signedInApp()
        app.fake.pages["skill"] = try decode(AssetPage.self, #"{"items":[],"nextCursor":null}"#)
        app.model.browser.kind = .skill
        app.model.browser.query = "review"
        await app.model.browser.load()
        XCTAssertEqual(app.model.browser.lastQuery?.q, "review")
        XCTAssertEqual(app.model.browser.lastQuery?.kind, "skill")
        XCTAssertFalse(app.model.browser.presentsSuccess)
    }

    func testPromptRevisionValidationIsNotSaved() async throws {
        let app = try await signedInApp()
        app.fake.createAssetResult = .success(try decode(Asset.self, Self.promptAsset))
        app.fake.createRevisionResult = .failure(
            HubClientError.http(
                HubServerError(status: 400, code: "VALIDATION", message: "Request validation failed.", details: nil)
            )
        )
        app.model.prompt.title = "Review"
        app.model.prompt.slug = "t09-review"
        app.model.prompt.body = "Review {{topic}}"
        let outcome = await app.model.prompt.create()
        XCTAssertEqual(outcome.assetID, "24242424-2424-4242-8242-242424242424")
        XCTAssertNil(outcome.revision)
        XCTAssertEqual(outcome.failure?.code, "VALIDATION")
        XCTAssertFalse(app.model.prompt.revisionSaved)
        XCTAssertFalse(app.model.prompt.presentsSuccess)
        let content = try XCTUnwrap(app.fake.revisionRequests.first?.content)
        guard case let .object(object) = content else {
            return XCTFail("prompt content was not an object")
        }
        XCTAssertEqual(object["kind"], .string("prompt"))
        XCTAssertEqual(object["body"], .string("Review {{topic}}"))
        app.model.revisions.open(assetID: outcome.assetID)
        XCTAssertTrue(app.model.revisions.opened)
        XCTAssertTrue(app.model.revisions.visible.isEmpty)
        XCTAssertFalse(app.model.revisions.presentsSuccess)
    }

    func testPromptFillCopiesLiteralText() {
        let rendered = PromptText.render(
            body: "echo {{topic}} and {{other}}",
            variables: [
                VariableDraft(name: "topic", value: "x; rm -rf", required: true, detail: nil, manual: false),
                VariableDraft(name: "other", value: "{{topic}}", required: false, detail: nil, manual: false),
            ]
        )
        XCTAssertEqual(rendered.text, "echo x; rm -rf and {{topic}}")
        XCTAssertTrue(rendered.missingRequired.isEmpty)
        let blocked = PromptText.render(
            body: "Review {{topic}}",
            variables: [VariableDraft(name: "topic", value: "", required: true, detail: nil, manual: false)]
        )
        XCTAssertEqual(blocked.missingRequired, ["topic"])
        XCTAssertEqual(blocked.text, "Review {{topic}}")
    }

    func testCopyDoesNotPublishWhenRequiredIsEmpty() async throws {
        let app = try await signedInApp()
        app.model.prompt.body = "Review {{topic}}"
        app.model.prompt.syncVariablesFromBody()
        app.model.prompt.requestCopy()
        XCTAssertNil(app.model.prompt.copyText)
        XCTAssertEqual(app.model.prompt.copyCount, 0)
        XCTAssertEqual(app.model.prompt.copyBlocked, ["topic"])
        app.model.prompt.updateValue(name: "topic", value: "SwiftUI")
        app.model.prompt.requestCopy()
        XCTAssertEqual(app.model.prompt.copyText, "Review SwiftUI")
        XCTAssertEqual(app.model.prompt.copyCount, 1)
    }

    func testBindingRejectionKeepsCodeAndIsNotInstalled() async throws {
        let app = try await signedInApp()
        app.fake.bindingResult = .failure(
            HubClientError.http(
                HubServerError(status: 400, code: "VALIDATION", message: "project scope requires projectId", details: nil)
            )
        )
        await app.model.binding.submit(assetID: "24242424-2424-4242-8242-242424242424")
        XCTAssertFalse(app.model.binding.installed)
        XCTAssertFalse(app.model.binding.accepted)
        XCTAssertEqual(app.model.binding.statusTitle, "未安装")
        XCTAssertEqual(app.model.binding.failure?.code, "VALIDATION")
        XCTAssertEqual(app.fake.bindingRequests.first?.scope, "project")
        XCTAssertNil(app.fake.bindingRequests.first?.projectId)
    }

    func testDeployPreconditionFailedIsNotInstalled() async throws {
        let app = try await signedInApp()
        app.fake.planResult = .failure(
            HubClientError.conflict(
                HubServerError(
                    status: 409,
                    code: "PRECONDITION_FAILED",
                    message: "Deployment is disabled for this profile.",
                    details: nil
                )
            )
        )
        await app.model.deploy.attempt()
        XCTAssertFalse(app.model.deploy.installed)
        XCTAssertEqual(app.model.deploy.statusTitle, "未安装")
        XCTAssertEqual(app.model.deploy.localGateCode, "PRECONDITION_FAILED")
        XCTAssertEqual(app.model.deploy.serverCode, "PRECONDITION_FAILED")
        XCTAssertEqual(app.model.deploy.phase, .refused)
        XCTAssertFalse(app.model.deploy.beginAttempted)
    }

    func testBeginSuccessIsStillNotInstalled() async throws {
        let app = try await signedInApp()
        app.fake.planResult = .success(try fixture(DeploymentPlan.self, "deployment-plan.json"))
        app.fake.beginResult = .success(try fixture(BeginDeploymentResponse.self, "begin-deployment-response.json"))
        await app.model.deploy.attempt()
        XCTAssertTrue(app.model.deploy.beginAttempted)
        XCTAssertFalse(app.model.deploy.installed)
        XCTAssertEqual(app.model.deploy.statusTitle, "未安装")
        XCTAssertEqual(app.model.deploy.localGateCode, "PRECONDITION_FAILED")
        XCTAssertNil(app.model.deploy.serverCode)
        XCTAssertEqual(app.model.deploy.phase, .notExecuted)
        XCTAssertFalse(app.model.deploy.serverMessage.isEmpty)
    }

    func testConflictCodeStaysConflictNotSuccess() async throws {
        let app = try await signedInApp()
        app.fake.bindingResult = .failure(
            HubClientError.conflict(
                HubServerError(status: 409, code: "CONFLICT", message: "baseGeneration does not match.", details: nil)
            )
        )
        await app.model.binding.submit(assetID: "24242424-2424-4242-8242-242424242424")
        XCTAssertEqual(app.model.binding.failure?.code, "CONFLICT")
        XCTAssertFalse(app.model.binding.installed)
        XCTAssertFalse(app.model.binding.accepted)
    }

    private func signedInApp() async throws -> (model: AppModel, fake: FakeHub) {
        let fake = FakeHub()
        fake.loginResult = .success(LoginResponse(token: "session-bearer"))
        fake.issueResult = .success(try decode(IssueAccessTokenResponse.self, Self.issuedToken))
        fake.meResult = .success(try decode(Me.self, Self.meJSON))
        let model = AppModel { _ in fake }
        await model.session.signIn(displayName: "agent-hub", password: "secret")
        XCTAssertTrue(model.session.authenticated)
        return (model, fake)
    }

    private func fixture<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("tests/fixtures/contract/\(name)")
        let wrapper = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let data = try JSONSerialization.data(withJSONObject: try XCTUnwrap(wrapper?["value"]))
        return try JSONDecoder().decode(type, from: data)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    private static let issuedToken = """
    {"accessToken":{"id":"12121212-1212-4121-8121-121212121212","userId":"11111111-1111-4111-8111-111111111111","deviceId":null,"preview":"ah_pat_abcd","createdAt":"2026-11-22T12:00:00.000Z","revokedAt":null},"token":"ah_pat_plaintext_0123456789"}
    """

    private static let meJSON = """
    {"account":{"id":"11111111-1111-4111-8111-111111111111","displayName":"agent-hub","createdAt":"2026-11-22T12:00:00.000Z"},"devices":[]}
    """

    private static let promptAsset = """
    {"id":"24242424-2424-4242-8242-242424242424","kind":"prompt","slug":"t09-review","title":"Review","description":null,"tags":["prompt"],"favorite":false,"headRevisionId":null,"source":null,"createdAt":"2026-11-22T12:00:00.000Z","updatedAt":"2026-11-22T12:05:00.000Z"}
    """

    private static let promptPage = """
    {"items":[\(promptAsset)],"nextCursor":null}
    """
}

@MainActor
final class FakeHub: HubAPI {
    var loginResult: Result<LoginResponse, Error> = .failure(HubClientError.transport("login not stubbed"))
    var issueResult: Result<IssueAccessTokenResponse, Error> = .failure(HubClientError.transport("issue not stubbed"))
    var meResult: Result<Me, Error> = .failure(HubClientError.transport("me not stubbed"))
    var listError: Error?
    var pages: [String: AssetPage] = [:]
    var assetQueries: [AssetListQuery] = []
    var loginRequests: [LoginRequest] = []
    var createAssetResult: Result<Asset, Error> = .failure(HubClientError.transport("create asset not stubbed"))
    var createRevisionResult: Result<Revision, Error> = .failure(HubClientError.transport("create revision not stubbed"))
    var revisionRequests: [CreateRevisionRequest] = []
    var bindingResult: Result<Binding, Error> = .failure(HubClientError.transport("binding not stubbed"))
    var bindingRequests: [BindingCreateRequest] = []
    var planResult: Result<DeploymentPlan, Error> = .failure(HubClientError.transport("plan not stubbed"))
    var beginResult: Result<BeginDeploymentResponse, Error> = .failure(HubClientError.transport("begin not stubbed"))

    func login(_ request: LoginRequest) async throws -> LoginResponse {
        loginRequests.append(request)
        return try loginResult.get()
    }

    func issueAccessToken(
        _ request: IssueAccessTokenBody,
        idempotencyKey: String?
    ) async throws -> IssueAccessTokenResponse {
        _ = request
        _ = idempotencyKey
        return try issueResult.get()
    }

    func me() async throws -> Me {
        try meResult.get()
    }

    func listAssets(_ query: AssetListQuery) async throws -> AssetPage {
        assetQueries.append(query)
        if let listError { throw listError }
        if let page = pages[query.kind ?? ""] { return page }
        throw HubClientError.transport("missing page for \(query.kind ?? "all")")
    }

    func createAsset(_ request: CreateAssetRequest, idempotencyKey: String?) async throws -> Asset {
        _ = request
        _ = idempotencyKey
        return try createAssetResult.get()
    }

    func createRevision(
        assetId: String,
        request: CreateRevisionRequest,
        idempotencyKey: String?
    ) async throws -> Revision {
        _ = assetId
        _ = idempotencyKey
        revisionRequests.append(request)
        return try createRevisionResult.get()
    }

    func createBinding(_ request: BindingCreateRequest, idempotencyKey: String?) async throws -> Binding {
        _ = idempotencyKey
        bindingRequests.append(request)
        return try bindingResult.get()
    }

    func createDeploymentPlan(
        _ request: CreateDeploymentPlanBody,
        idempotencyKey: String?
    ) async throws -> DeploymentPlan {
        _ = request
        _ = idempotencyKey
        return try planResult.get()
    }

    func beginDeployment(
        planId: String,
        request: BeginDeploymentBody,
        idempotencyKey: String?
    ) async throws -> BeginDeploymentResponse {
        _ = planId
        _ = request
        _ = idempotencyKey
        return try beginResult.get()
    }
}
