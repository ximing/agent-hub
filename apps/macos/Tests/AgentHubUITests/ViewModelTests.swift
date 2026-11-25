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

    func testRegisterUsesTheRegisterRouteAndSignsIn() async throws {
        let fake = FakeHub()
        fake.loginResult = .success(LoginResponse(token: "session-bearer"))
        fake.issueResult = .success(try decode(IssueAccessTokenResponse.self, Self.issuedToken))
        fake.meResult = .success(try decode(Me.self, Self.meJSON))
        let session = SessionModel { _ in fake }
        await session.register(displayName: "new-user", password: "long-secret")
        XCTAssertEqual(fake.registerRequests.map(\.displayName), ["new-user"])
        XCTAssertTrue(fake.loginRequests.isEmpty)
        XCTAssertTrue(session.authenticated)
    }

    func testRegisterShortPasswordDoesNotCallTheServer() async {
        let fake = FakeHub()
        let session = SessionModel { _ in fake }
        await session.register(displayName: "new-user", password: "short")
        XCTAssertFalse(session.authenticated)
        XCTAssertEqual(session.failure?.message, "密码至少 8 位。")
        XCTAssertTrue(fake.registerRequests.isEmpty)
        XCTAssertTrue(fake.loginRequests.isEmpty)
    }

    func testOneClickUsesKeychainPasswordBeforeTheLocalFile() {
        let service = URL(string: "https://hub.aimo.plus")!
        let other = URL(string: "http://127.0.0.1:3040")!
        XCTAssertEqual(
            SavedLoginResolver.password(
                displayName: "agent-hub",
                serviceURL: service,
                keychainPassword: "saved-secret",
                fileServiceURL: service,
                fileDisplayName: "agent-hub",
                filePassword: "file-secret"
            ),
            "saved-secret"
        )
        XCTAssertEqual(
            SavedLoginResolver.password(
                displayName: " agent-hub ",
                serviceURL: service,
                keychainPassword: nil,
                fileServiceURL: URL(string: "https://hub.aimo.plus/"),
                fileDisplayName: "agent-hub",
                filePassword: "file-secret"
            ),
            "file-secret"
        )
        XCTAssertNil(
            SavedLoginResolver.password(
                displayName: "other",
                serviceURL: service,
                keychainPassword: nil,
                fileServiceURL: service,
                fileDisplayName: "agent-hub",
                filePassword: "file-secret"
            )
        )
        XCTAssertNil(
            SavedLoginResolver.password(
                displayName: "agent-hub",
                serviceURL: other,
                keychainPassword: nil,
                fileServiceURL: service,
                fileDisplayName: "agent-hub",
                filePassword: "file-secret"
            )
        )
    }

    func testLoginWithoutPasswordDoesNotCallTheServer() async {
        let fake = FakeHub()
        let session = SessionModel { _ in fake }
        await session.signIn(displayName: "agent-hub", password: "")
        XCTAssertFalse(session.authenticated)
        XCTAssertEqual(session.failure?.code, "INVALID_REQUEST")
        XCTAssertEqual(session.failure?.message, "请输入密码。")
        XCTAssertTrue(fake.loginRequests.isEmpty)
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
                VariableDraft(name: "topic", value: "x; rm -rf", required: true, detail: nil),
                VariableDraft(name: "other", value: "{{topic}}", required: false, detail: nil),
            ]
        )
        XCTAssertEqual(rendered.text, "echo x; rm -rf and {{topic}}")
        XCTAssertTrue(rendered.missingRequired.isEmpty)
        let blocked = PromptText.render(
            body: "Review {{topic}}",
            variables: [VariableDraft(name: "topic", value: "", required: true, detail: nil)]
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
        app.model.binding.revisionMode = .followLatest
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
        XCTAssertEqual(app.model.deploy.localGateTitle, "技能已开放")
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
        XCTAssertEqual(app.model.deploy.localGateTitle, "技能已开放")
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
        app.model.binding.revisionMode = .followLatest
        await app.model.binding.submit(assetID: "24242424-2424-4242-8242-242424242424")
        XCTAssertEqual(app.model.binding.failure?.code, "CONFLICT")
        XCTAssertFalse(app.model.binding.installed)
        XCTAssertFalse(app.model.binding.accepted)
    }

    func testBrowserRefreshAndPaginationFailuresRetainLoadedAssets() async throws {
        let app = try await signedInApp()
        let asset = try ModelTestFixtures.asset()
        app.fake.pages["prompt"] = try ModelTestFixtures.assetPage(assets: [asset], nextCursor: "2")
        await app.model.browser.load()
        XCTAssertEqual(app.model.browser.assets, [asset])
        app.fake.listError = HubClientError.http(
            HubServerError(status: 503, code: "UNAVAILABLE", message: "Later.", details: nil)
        )

        await app.model.browser.refresh()
        XCTAssertEqual(app.model.browser.assets, [asset])
        XCTAssertEqual(app.model.browser.nextCursor, "2")
        XCTAssertEqual(app.model.browser.phase, .ready)
        XCTAssertEqual(app.model.browser.failure?.code, "UNAVAILABLE")

        await app.model.browser.loadMore()
        XCTAssertEqual(app.model.browser.assets, [asset])
        XCTAssertEqual(app.model.browser.nextCursor, "2")
        XCTAssertEqual(app.model.browser.phase, .failed)
        XCTAssertEqual(app.model.browser.failure?.code, "UNAVAILABLE")
        XCTAssertEqual(app.fake.assetQueries.map(\.cursor), [nil, nil, "2"])
    }

    func testBindingPinnedFallbacksAndFollowLatestNullSelector() async throws {
        let app = try await signedInApp()
        app.model.binding.scope = "user"
        app.fake.bindingResult = .success(try ModelTestFixtures.binding())
        app.model.binding.pinnedRevisionID = ModelTestIDs.revision3

        await app.model.binding.submit(
            assetID: ModelTestIDs.promptAsset,
            headRevisionID: ModelTestIDs.revision2
        )
        XCTAssertEqual(app.fake.bindingRequests.last?.revisionSelector.kind, "pinned")
        XCTAssertEqual(app.fake.bindingRequests.last?.revisionSelector.revisionId, ModelTestIDs.revision3)

        app.model.binding.pinnedRevisionID = nil
        await app.model.binding.submit(
            assetID: ModelTestIDs.promptAsset,
            headRevisionID: ModelTestIDs.revision2
        )
        XCTAssertEqual(app.fake.bindingRequests.last?.revisionSelector.revisionId, ModelTestIDs.revision2)

        app.fake.assetResults[ModelTestIDs.promptAsset] = .success(
            try ModelTestFixtures.asset(head: ModelTestIDs.revision3)
        )
        await app.model.binding.submit(assetID: ModelTestIDs.promptAsset, headRevisionID: nil)
        XCTAssertEqual(app.fake.bindingRequests.last?.revisionSelector.revisionId, ModelTestIDs.revision3)

        app.model.binding.revisionMode = .followLatest
        await app.model.binding.submit(assetID: ModelTestIDs.promptAsset, headRevisionID: nil)
        XCTAssertEqual(app.fake.bindingRequests.last?.revisionSelector.kind, "followLatest")
        XCTAssertNil(app.fake.bindingRequests.last?.revisionSelector.revisionId)
    }

    func testBindingPatchUsesLatestReturnedGeneration() async throws {
        let app = try await signedInApp()
        app.model.binding.scope = "user"
        app.model.binding.pinnedRevisionID = ModelTestIDs.revision1
        app.fake.bindingResult = .success(try ModelTestFixtures.binding(generation: "4"))
        await app.model.binding.submit(assetID: ModelTestIDs.promptAsset)

        app.fake.patchBindingResult = .success(try ModelTestFixtures.binding(generation: "5", enabled: false))
        _ = await app.model.binding.setEnabled(false)
        XCTAssertEqual(app.fake.patchBindingRequests.last?.baseGeneration, "4")
        XCTAssertEqual(app.model.binding.generation, "5")

        app.fake.patchBindingResult = .success(try ModelTestFixtures.binding(generation: "6"))
        _ = await app.model.binding.updateRevisionSelector(.followLatest)
        XCTAssertEqual(app.fake.patchBindingRequests.last?.baseGeneration, "5")
        XCTAssertEqual(app.fake.patchBindingRequests.last?.revisionSelector?.kind, "followLatest")
        XCTAssertNil(app.fake.patchBindingRequests.last?.revisionSelector?.revisionId)
        XCTAssertEqual(app.model.binding.generation, "6")
    }

    func testFavoriteUpdatesOnlyFavoriteAndPreservesSelection() async throws {
        let app = try await signedInApp()
        app.fake.pages["prompt"] = try decode(AssetPage.self, Self.promptPage)
        await app.model.browser.load()
        let original = try XCTUnwrap(app.model.browser.assets.first)
        app.model.browser.selectedID = original.id.raw
        let data = try JSONEncoder().encode(original)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["favorite"] = true
        app.fake.updateAssetResult = .success(try JSONDecoder().decode(Asset.self, from: JSONSerialization.data(withJSONObject: object)))
        let succeeded = await app.model.browser.setFavorite(assetID: original.id.raw, favorite: true)
        XCTAssertTrue(succeeded)
        XCTAssertEqual(app.fake.updateAssetRequests, [UpdateAssetRequest(favorite: true)])
        XCTAssertEqual(app.model.browser.assets.first?.favorite, true)
        XCTAssertEqual(app.model.browser.selectedID, original.id.raw)
        XCTAssertTrue(app.model.browser.updatingFavoriteIDs.isEmpty)
    }

    func testFavoriteFailurePreservesServerState() async throws {
        let app = try await signedInApp()
        app.fake.pages["prompt"] = try decode(AssetPage.self, Self.promptPage)
        await app.model.browser.load()
        let original = try XCTUnwrap(app.model.browser.assets.first)
        let succeeded = await app.model.browser.setFavorite(assetID: original.id.raw, favorite: !original.favorite)
        XCTAssertFalse(succeeded)
        XCTAssertEqual(app.model.browser.assets.first, original)
        XCTAssertNotNil(app.model.browser.failure)
        XCTAssertTrue(app.model.browser.updatingFavoriteIDs.isEmpty)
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
    var uploadSessionHandler: ((String) async throws -> UploadSession)?
    var uploadHandler: ((CreateUploadRequest, String?) async throws -> CreateUploadResponse)?
    var finalizeUploadHandler: ((String, String?) async throws -> Job)?
    var putUploadHandler: ((Data, String) async throws -> Void)?
    var desiredStateHandler: ((String) async throws -> DesiredState)?
    var installationReadinessCalls = 0
    var installationReadinessResult: Result<InstallationReadiness, Error> = .failure(HubClientError.invalidRequest("test server is not installation ready"))
    var loginResult: Result<LoginResponse, Error> = .failure(HubClientError.transport("login not stubbed"))
    var issueResult: Result<IssueAccessTokenResponse, Error> = .failure(HubClientError.transport("issue not stubbed"))
    var meResult: Result<Me, Error> = .failure(HubClientError.transport("me not stubbed"))
    var listError: Error?
    var pages: [String: AssetPage] = [:]
    var assetQueries: [AssetListQuery] = []
    var listAssetsHandler: ((AssetListQuery) async throws -> AssetPage)?
    var assetResults: [String: Result<Asset, Error>] = [:]
    var assetHandler: ((String) async throws -> Asset)?
    var revisionResults: [String: Result<Revision, Error>] = [:]
    var revisionPages: [String: RevisionPage] = [:]
    var revisionPageQueries: [PageQuery] = []
    var listRevisionsHandler: ((String, PageQuery) async throws -> RevisionPage)?
    var revisionListError: Error?
    var updateAssetResult: Result<Asset, Error> = .failure(HubClientError.transport("update asset not stubbed"))
    var updateAssetRequests: [UpdateAssetRequest] = []
    var createDeviceResult: Result<Device, Error> = .failure(HubClientError.transport("create device not stubbed"))
    var createProjectResult: Result<Project, Error> = .failure(HubClientError.transport("create project not stubbed"))
    var createProjectHandler: ((CreateProjectRequest) async throws -> Project)?
    var deviceProjectResult: Result<DeviceProject, Error> = .failure(HubClientError.transport("device project not stubbed"))
    var deviceProjectRequests: [PutDeviceProjectRequest] = []
    var profileResult: Result<AgentProfile, Error> = .failure(HubClientError.transport("profile not stubbed"))
    var profileRequests: [PutAgentProfileRequest] = []
    var jobResult: Result<Job, Error> = .failure(HubClientError.transport("job not stubbed"))
    var loginRequests: [LoginRequest] = []
    var registerRequests: [LoginRequest] = []
    var createAssetResult: Result<Asset, Error> = .failure(HubClientError.transport("create asset not stubbed"))
    var createAssetHandler: ((CreateAssetRequest) async throws -> Asset)?
    var createRevisionResult: Result<Revision, Error> = .failure(HubClientError.transport("create revision not stubbed"))
    var revisionRequests: [CreateRevisionRequest] = []
    var bindingResult: Result<Binding, Error> = .failure(HubClientError.transport("binding not stubbed"))
    var bindingRequests: [BindingCreateRequest] = []
    var bindingCreateKeys: [String?] = []
    var bindingListQueries: [BindingListQuery] = []
    var syncHandler: ((String) async throws -> SyncPage)?
    var syncQueries: [String] = []
    var bindingListHandler: ((BindingListQuery) async throws -> BindingManagementPage)?
    var conditionalDeleteGenerations: [String] = []
    var subscriptionRequests: [SubscriptionBody] = []
    var subscriptionResult: Result<DeviceSubscription, Error> = .failure(HubClientError.transport("subscription not stubbed"))
    var subscriptionIdentityHandler: ((String, String, SubscriptionBody) async throws -> DeviceSubscription)?
    var subscriptionHandler: ((SubscriptionBody) async throws -> DeviceSubscription)?
    var patchBindingResult: Result<Binding, Error> = .failure(HubClientError.transport("patch binding not stubbed"))
    var patchBindingRequests: [PatchBindingRequest] = []
    var deleteBindingResult: Result<Binding, Error> = .failure(HubClientError.transport("delete binding not stubbed"))
    var planResult: Result<DeploymentPlan, Error> = .failure(HubClientError.transport("plan not stubbed"))
    var beginResult: Result<BeginDeploymentResponse, Error> = .failure(HubClientError.transport("begin not stubbed"))
    var meHandler: (() async throws -> Me)?
    var jobHandler: ((String) async throws -> Job)?
    var updateAssetHandler: ((UpdateAssetRequest) async throws -> Asset)?
    var createRevisionHandler: ((CreateRevisionRequest) async throws -> Revision)?
    var bindingHandler: ((String) async throws -> Binding)?
    var idempotencyKeys: [String?] = []

    func uploadSession(id: String) async throws -> UploadSession {
        guard let uploadSessionHandler else { throw HubClientError.invalidRequest("upload state not stubbed") }
        return try await uploadSessionHandler(id)
    }
    func createUpload(_ request: CreateUploadRequest, idempotencyKey: String?) async throws -> CreateUploadResponse {
        guard let uploadHandler else { throw HubClientError.invalidRequest("upload not stubbed") }
        return try await uploadHandler(request, idempotencyKey)
    }
    func finalizeUpload(id: String, idempotencyKey: String?) async throws -> Job {
        guard let finalizeUploadHandler else { throw HubClientError.invalidRequest("finalize not stubbed") }
        return try await finalizeUploadHandler(id, idempotencyKey)
    }
    func putUploadBytes(_ body: Data, to urlString: String) async throws {
        guard let putUploadHandler else { throw HubClientError.invalidRequest("PUT not stubbed") }
        try await putUploadHandler(body, urlString)
    }

    func login(_ request: LoginRequest) async throws -> LoginResponse {
        loginRequests.append(request)
        return try loginResult.get()
    }

    func register(_ request: LoginRequest) async throws -> LoginResponse {
        registerRequests.append(request)
        return try loginResult.get()
    }

    func issueAccessToken(
        _ request: IssueAccessTokenBody,
        idempotencyKey: String?
    ) async throws -> IssueAccessTokenResponse {
        _ = request
        idempotencyKeys.append(idempotencyKey)
        return try issueResult.get()
    }

    func me() async throws -> Me {
        if let meHandler { return try await meHandler() }
        return try meResult.get()
    }

    func desiredState(deviceId: String) async throws -> DesiredState {
        guard let desiredStateHandler else { throw HubClientError.invalidRequest("desired state not stubbed") }
        return try await desiredStateHandler(deviceId)
    }

    func installationReadiness() async throws -> InstallationReadiness { installationReadinessCalls += 1; return try installationReadinessResult.get() }

    func createDevice(_ request: CreateDeviceRequest, idempotencyKey: String?) async throws -> Device {
        _ = request
        _ = idempotencyKey
        return try createDeviceResult.get()
    }

    func createProject(_ request: CreateProjectRequest, idempotencyKey: String?) async throws -> Project {
        idempotencyKeys.append(idempotencyKey)
        if let createProjectHandler { return try await createProjectHandler(request) }
        return try createProjectResult.get()
    }

    func putDeviceProject(
        id: String,
        request: PutDeviceProjectRequest,
        idempotencyKey: String?
    ) async throws -> DeviceProject {
        _ = id
        _ = idempotencyKey
        deviceProjectRequests.append(request)
        return try deviceProjectResult.get()
    }

    func putAgentProfile(
        deviceId: String,
        profileId: String,
        request: PutAgentProfileRequest,
        idempotencyKey: String?
    ) async throws -> AgentProfile {
        _ = deviceId
        _ = profileId
        _ = idempotencyKey
        profileRequests.append(request)
        return try profileResult.get()
    }

    func asset(id: String) async throws -> Asset {
        if let assetHandler { return try await assetHandler(id) }
        if let result = assetResults[id] { return try result.get() }
        throw HubClientError.transport("asset not stubbed")
    }

    func updateAsset(id: String, request: UpdateAssetRequest, idempotencyKey: String?) async throws -> Asset {
        _ = id
        idempotencyKeys.append(idempotencyKey)
        updateAssetRequests.append(request)
        if let updateAssetHandler { return try await updateAssetHandler(request) }
        return try updateAssetResult.get()
    }

    func listRevisions(assetId: String, query: PageQuery) async throws -> RevisionPage {
        revisionPageQueries.append(query)
        if let listRevisionsHandler { return try await listRevisionsHandler(assetId, query) }
        if let revisionListError { throw revisionListError }
        if let page = revisionPages[assetId] { return page }
        throw HubClientError.transport("revision page not stubbed")
    }

    func revision(assetId: String, revisionId: String) async throws -> Revision {
        if let result = revisionResults["\(assetId)/\(revisionId)"] { return try result.get() }
        throw HubClientError.transport("revision not stubbed")
    }

    func job(id: String) async throws -> Job {
        if let jobHandler { return try await jobHandler(id) }
        return try jobResult.get()
    }

    func binding(id: String) async throws -> Binding {
        if let bindingHandler { return try await bindingHandler(id) }
        return try bindingResult.get()
    }

    func patchBinding(id: String, request: PatchBindingRequest, idempotencyKey: String?) async throws -> Binding {
        _ = id
        _ = idempotencyKey
        patchBindingRequests.append(request)
        return try patchBindingResult.get()
    }

    func sync(since cursor: String) async throws -> SyncPage {
        syncQueries.append(cursor)
        guard let syncHandler else { throw HubClientError.invalidRequest("sync not stubbed") }
        return try await syncHandler(cursor)
    }

    func listBindings(_ query: BindingListQuery) async throws -> BindingManagementPage {
        bindingListQueries.append(query)
        guard let bindingListHandler else { throw HubClientError.invalidRequest("binding list not stubbed") }
        return try await bindingListHandler(query)
    }
    func deleteBinding(id: String, baseGeneration: String) async throws -> Binding {
        conditionalDeleteGenerations.append(baseGeneration)
        return try deleteBindingResult.get()
    }
    func deleteBinding(id: String, idempotencyKey: String?) async throws -> Binding {
        _ = id
        _ = idempotencyKey
        return try deleteBindingResult.get()
    }

    func listAssets(_ query: AssetListQuery) async throws -> AssetPage {
        assetQueries.append(query)
        if let listAssetsHandler { return try await listAssetsHandler(query) }
        if let listError { throw listError }
        if let page = pages[query.kind ?? ""] { return page }
        throw HubClientError.transport("missing page for \(query.kind ?? "all")")
    }

    func createAsset(_ request: CreateAssetRequest, idempotencyKey: String?) async throws -> Asset {
        _ = idempotencyKey
        if let createAssetHandler { return try await createAssetHandler(request) }
        return try createAssetResult.get()
    }

    func createRevision(
        assetId: String,
        request: CreateRevisionRequest,
        idempotencyKey: String?
    ) async throws -> Revision {
        _ = assetId
        idempotencyKeys.append(idempotencyKey)
        revisionRequests.append(request)
        if let createRevisionHandler { return try await createRevisionHandler(request) }
        return try createRevisionResult.get()
    }

    func createBinding(_ request: BindingCreateRequest, idempotencyKey: String?) async throws -> Binding {
        bindingCreateKeys.append(idempotencyKey)
        bindingRequests.append(request)
        return try bindingResult.get()
    }

    func putSubscription(
        deviceId: String,
        bindingId: String,
        request: SubscriptionBody,
        idempotencyKey: String?
    ) async throws -> DeviceSubscription {
        _ = deviceId
        _ = bindingId
        idempotencyKeys.append(idempotencyKey)
        subscriptionRequests.append(request)
        if let subscriptionIdentityHandler { return try await subscriptionIdentityHandler(deviceId, bindingId, request) }
        if let subscriptionHandler { return try await subscriptionHandler(request) }
        return try subscriptionResult.get()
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
