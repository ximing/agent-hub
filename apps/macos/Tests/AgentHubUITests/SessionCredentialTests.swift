import AgentHubContract
import AgentHubCore
@testable import AgentHubUI
import Foundation
import XCTest

@MainActor
final class SessionCredentialTests: XCTestCase {
    private let service = URL(string: "https://hub.invalid/api")!
    private let account = "11111111-1111-4111-8111-111111111111"
    private let other = "22222222-2222-4222-8222-222222222222"

    private func key() throws -> CredentialKey { try CredentialKey(serviceURL: service, accountID: account) }
    private func hub(id: String? = nil, token: String = "test-new-pat-0123456789") throws -> FakeHub {
        let fake = FakeHub()
        fake.loginResult = .success(LoginResponse(token: "test-bootstrap"))
        fake.issueResult = .success(try JSONDecoder().decode(IssueAccessTokenResponse.self, from: Data("""
        {"accessToken":{"id":"12121212-1212-4121-8121-121212121212","userId":"\(account)","deviceId":null,"preview":"test","createdAt":"2026-11-22T12:00:00.000Z","revokedAt":null},"token":"\(token)"}
        """.utf8)))
        fake.meResult = .success(try profile(id: id ?? account))
        return fake
    }
    private func profile(id: String) throws -> Me {
        try JSONDecoder().decode(Me.self, from: Data("""
        {"account":{"id":"\(id)","displayName":"same display name","createdAt":"2026-11-22T12:00:00.000Z"},"devices":[]}
        """.utf8))
    }
    private func http(_ status: Int) -> Error {
        HubClientError.http(HubServerError(status: status, code: "HTTP_\(status)", message: "must not echo test-old-pat", details: nil))
    }
    private func config(_ store: any CredentialStore, _ preferences: any SessionAccountPreferences) throws -> SessionCredentialConfiguration {
        try SessionCredentialConfiguration(serviceURL: service, store: store, preferences: preferences)
    }
    private func seeded() throws -> (ControlledCredentialStore, MemorySessionAccountPreferences, StoredCredential) {
        let old = StoredCredential(token: "test-old-pat")
        let store = ControlledCredentialStore(items: [try key(): old])
        let prefs = MemorySessionAccountPreferences()
        prefs.didSignIn(try key())
        return (store, prefs, old)
    }

    func testNoSelectionNeverReadsOrGuessesAnAccount() async throws {
        let (store, _, _) = try seeded()
        let fake = try hub()
        let session = SessionModel(credentials: try config(store, MemorySessionAccountPreferences())) { _ in fake }
        await session.restoreIfNeeded()
        XCTAssertEqual(session.phase, .signedOut)
        let reads = await store.reads
        XCTAssertEqual(reads, 0)
        XCTAssertTrue(fake.loginRequests.isEmpty)
        XCTAssertTrue(fake.idempotencyKeys.isEmpty)
    }

    func testRestorePhasesAndReadyDoNotIssuePATOrLogin() async throws {
        let (store, prefs, old) = try seeded()
        let reading = CredentialGate<StoredCredential?>()
        await store.setReadGate(reading)
        let validating = CredentialGate<Me>()
        let fake = try hub()
        fake.meHandler = { try await validating.wait() }
        var usedTokens: [String?] = []
        let session = SessionModel(credentials: try config(store, prefs)) { token in usedTokens.append(token); return fake }
        let task = Task { await session.restoreIfNeeded() }
        await fulfillment(of: [reading.entered], timeout: 2)
        XCTAssertEqual(session.phase, .readingCredential)
        await reading.resolve(.success(old))
        await fulfillment(of: [validating.entered], timeout: 2)
        XCTAssertEqual(session.phase, .validatingMe)
        XCTAssertFalse(session.authenticated)
        await validating.resolve(.success(try profile(id: account)))
        await task.value
        XCTAssertEqual(session.phase, .ready)
        XCTAssertTrue(session.authenticated)
        XCTAssertEqual(session.accountID, account)
        XCTAssertEqual(usedTokens.compactMap { $0 }, [old.token])
        XCTAssertTrue(fake.loginRequests.isEmpty)
        XCTAssertTrue(fake.idempotencyKeys.isEmpty)
        await session.restoreIfNeeded()
        let reads = await store.reads
        XCTAssertEqual(reads, 1)
    }

    func testMissingLockedDeniedAndRetry() async throws {
        for error in [CredentialStoreError.locked, .denied] {
            let (store, prefs, _) = try seeded()
            await store.setReadError(error)
            let fake = try hub()
            let session = SessionModel(credentials: try config(store, prefs)) { _ in fake }
            await session.restore()
            XCTAssertFalse(session.authenticated)
            XCTAssertEqual(session.failure?.code, error == .locked ? "KEYCHAIN_LOCKED" : "KEYCHAIN_DENIED")
            await store.setReadError(nil)
            await session.restore()
            XCTAssertTrue(session.authenticated)
        }
        let store = ControlledCredentialStore()
        let prefs = MemorySessionAccountPreferences()
        prefs.didSignIn(try key())
        let fake = try hub()
        let session = SessionModel(credentials: try config(store, prefs)) { _ in fake }
        await session.restore()
        XCTAssertEqual(session.phase, .signedOut)
        XCTAssertNil(session.failure)
    }

    func testNewEndpointBasePathDoesNotReceivePreviousServicesPAT() async throws {
        let (store, prefs, _) = try seeded()
        let changed = try SessionCredentialConfiguration(serviceURL: URL(string: "https://hub.invalid/another-api")!, store: store, preferences: prefs)
        let fake = try hub()
        var tokens: [String?] = []
        let session = SessionModel(credentials: changed) { token in tokens.append(token); return fake }
        await session.restore()
        XCTAssertEqual(session.phase, .signedOut)
        XCTAssertTrue(tokens.isEmpty)
        let reads = await store.reads
        XCTAssertEqual(reads, 0)
        XCTAssertEqual(prefs.lastAccountID(service: try key().service), account)
    }

    func testOffline403AndOtherFailuresRetainCredential() async throws {
        for error in [URLError(.notConnectedToInternet) as Error, http(403), http(500)] {
            let (store, prefs, old) = try seeded()
            let fake = try hub()
            fake.meResult = .failure(error)
            let session = SessionModel(credentials: try config(store, prefs)) { _ in fake }
            await session.restore()
            XCTAssertEqual(session.phase, .failed)
            XCTAssertFalse(session.authenticated)
            let retained = try await store.read(try key())
            XCTAssertEqual(retained, old)
            XCTAssertEqual(prefs.lastAccountID(service: try key().service), account)
            XCTAssertFalse(session.failure?.message.contains(old.token) ?? true)
        }
    }

    func test401ConditionallyRemovesReadVersionAndDisablesAutomaticRestore() async throws {
        let (store, prefs, _) = try seeded()
        let fake = try hub()
        fake.meResult = .failure(http(401))
        let session = SessionModel(credentials: try config(store, prefs)) { _ in fake }
        await session.restore()
        XCTAssertFalse(session.authenticated)
        XCTAssertEqual(session.failure?.status, 401)
        let remaining = try await store.read(try key())
        XCTAssertNil(remaining)
        XCTAssertTrue(prefs.isAutomaticRestoreDisabled(try key()))
    }

    func testAccountMismatchStopsAutoRestoreWithoutRebindingOrDeleting() async throws {
        let (store, prefs, old) = try seeded()
        let fake = try hub(id: other)
        let session = SessionModel(credentials: try config(store, prefs)) { _ in fake }
        await session.restore()
        XCTAssertEqual(session.failure?.code, "ACCOUNT_MISMATCH")
        XCTAssertFalse(session.authenticated)
        XCTAssertNil(prefs.lastAccountID(service: try key().service))
        XCTAssertTrue(prefs.isAutomaticRestoreDisabled(try key()))
        let remaining = try await store.read(try key())
        XCTAssertEqual(remaining, old)
        let otherKey = try CredentialKey(serviceURL: service, accountID: other)
        let otherItem = try await store.read(otherKey)
        XCTAssertNil(otherItem)
    }

    func testSaveFailureKeepsVerifiedMemorySessionAndOldPAT() async throws {
        let (store, prefs, old) = try seeded()
        await store.setSaveError(.denied)
        let fake = try hub()
        let session = SessionModel(credentials: try config(store, prefs)) { _ in fake }
        await session.signIn(displayName: "same display name", password: "test-password")
        XCTAssertTrue(session.authenticated)
        XCTAssertNotNil(session.api)
        XCTAssertEqual(session.persistence, .notPersisted)
        XCTAssertEqual(session.failure?.code, "CREDENTIAL_NOT_SAVED")
        let remaining = try await store.read(try key())
        XCTAssertEqual(remaining, old)
    }

    func testExplicitRetrySavesSamePATWithoutLoginIssuanceOrDeviceRegistrationAndRestoresAfterRestart() async throws {
        let (store, prefs, _) = try seeded()
        await store.setSaveError(.denied)
        let fake = try hub()
        let session = SessionModel(credentials: try config(store, prefs)) { _ in fake }
        await session.signIn(displayName: "same display name", password: "test-password")
        let loginCount = fake.loginRequests.count
        let mutationKeys = fake.idempotencyKeys
        XCTAssertTrue(session.canRetryCredentialSave)
        await store.setSaveError(nil)
        await session.retryCredentialSave()
        XCTAssertEqual(session.persistence, .persisted)
        XCTAssertFalse(session.canRetryCredentialSave)
        XCTAssertNil(session.failure)
        XCTAssertEqual(fake.loginRequests.count, loginCount)
        XCTAssertEqual(fake.idempotencyKeys, mutationKeys)
        let saved = try await store.read(try key())
        XCTAssertEqual(saved?.token, "test-new-pat-0123456789")
        let restarted = SessionModel(credentials: try config(store, prefs)) { _ in fake }
        await restarted.restoreIfNeeded()
        XCTAssertTrue(restarted.authenticated)
        XCTAssertEqual(restarted.persistence, .persisted)
        XCTAssertEqual(fake.loginRequests.count, loginCount)
        XCTAssertEqual(fake.idempotencyKeys, mutationKeys)
    }

    func testRetryAfterInitialReadFailureEstablishesVersionWithoutReissuingPAT() async throws {
        let (store, prefs, _) = try seeded()
        await store.setReadError(.locked)
        let fake = try hub()
        let session = SessionModel(credentials: try config(store, prefs)) { _ in fake }
        await session.signIn(displayName: "same display name", password: "test-password")
        XCTAssertEqual(session.persistence, .notPersisted)
        await store.setReadError(nil)
        await session.retryCredentialSave()
        XCTAssertEqual(session.persistence, .persisted)
        XCTAssertEqual(fake.loginRequests.count, 1)
    }

    func testRetryDoesNotRebaseOverNewerCredentialVersion() async throws {
        let (store, prefs, old) = try seeded()
        await store.setSaveError(.denied)
        let fake = try hub()
        let session = SessionModel(credentials: try config(store, prefs)) { _ in fake }
        await session.signIn(displayName: "same display name", password: "test-password")
        await store.setSaveError(nil)
        let newer = StoredCredential(token: "test-newer-external")
        _ = try await store.save(newer, for: key(), epoch: session.sessionEpoch, expectedVersion: .equals(old.credentialVersion))
        await session.retryCredentialSave()
        XCTAssertEqual(session.failure?.code, "CREDENTIAL_SUPERSEDED")
        XCTAssertFalse(session.canRetryCredentialSave)
        let saved = try await store.read(try key())
        XCTAssertEqual(saved, newer)
        XCTAssertTrue(session.authenticated)
    }

    func testRepeatedRetryClicksCoalesceAndLogoutRejectsLateRetry() async throws {
        let (store, prefs, _) = try seeded()
        await store.setSaveError(.denied)
        let fake = try hub()
        let session = SessionModel(credentials: try config(store, prefs)) { _ in fake }
        await session.signIn(displayName: "same display name", password: "test-password")
        await store.setSaveError(nil)
        let gate = CredentialGate<Me>()
        fake.meHandler = { try await gate.wait() }
        let retry = Task { await session.retryCredentialSave() }
        await fulfillment(of: [gate.entered], timeout: 2)
        await session.retryCredentialSave()
        let savesBeforeLogout = await store.saves
        XCTAssertEqual(savesBeforeLogout, 1)
        await session.logout()
        await gate.resolve(.success(try profile(id: account)))
        await retry.value
        XCTAssertFalse(session.authenticated)
        XCTAssertFalse(session.canRetryCredentialSave)
        let saved = try await store.read(try key())
        XCTAssertNil(saved)
        let finalSaves = await store.saves
        XCTAssertEqual(finalSaves, 1)
        XCTAssertTrue(prefs.isAutomaticRestoreDisabled(try key()))
    }

    func testSwitchAccountWhileRetryIsSavingCannotWriteBackOrPublishOldState() async throws {
        let (store, prefs, _) = try seeded()
        await store.setSaveError(.denied)
        let first = try hub()
        let second = try hub(id: other, token: "test-other-pat-0123456789")
        let session = SessionModel(credentials: try config(store, prefs)) { _ in first }
        await session.signIn(displayName: "first", password: "test-password")
        await store.setSaveError(nil)
        let gate = CredentialGate<Void>()
        await store.setSaveGate(gate)
        let retry = Task { await session.retryCredentialSave() }
        await fulfillment(of: [gate.entered], timeout: 2)
        first.meResult = second.meResult
        first.issueResult = second.issueResult
        await session.signIn(displayName: "second", password: "test-password")
        await gate.resolve(.success(()))
        await retry.value
        XCTAssertEqual(session.accountID, other)
        XCTAssertEqual(session.persistence, .persisted)
        let old = try await store.read(try key())
        XCTAssertEqual(old?.token, "test-old-pat")
        let otherKey = try CredentialKey(serviceURL: service, accountID: other)
        let newer = try await store.read(otherKey)
        XCTAssertEqual(newer?.token, "test-other-pat-0123456789")
    }

    func testRetryExpiredSessionRequiresLoginWithoutIssuingAnotherToken() async throws {
        let (store, prefs, old) = try seeded()
        await store.setSaveError(.denied)
        let fake = try hub()
        let session = SessionModel(credentials: try config(store, prefs)) { _ in fake }
        await session.signIn(displayName: "first", password: "test-password")
        fake.meResult = .failure(http(401))
        await session.retryCredentialSave()
        XCTAssertFalse(session.authenticated)
        XCTAssertNil(session.api)
        XCTAssertEqual(session.phase, .failed)
        XCTAssertEqual(session.failure?.status, 401)
        XCTAssertFalse(session.canRetryCredentialSave)
        XCTAssertEqual(fake.loginRequests.count, 1)
        XCTAssertTrue(prefs.isAutomaticRestoreDisabled(try key()))
        let retained = try await store.read(try key())
        XCTAssertEqual(retained, old)
    }

    func testLegacyBackendChoiceRequestsExplicitLoginWithoutReadingOrDeletingOldBackend() async throws {
        let suite = "credential-migration-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set([try key().service: ["lastAccountID": account]], forKey: "fake.gui.session.accounts")
        let prefs = DefaultsSessionAccountPreferences(defaults: defaults, namespace: "fake")
        let store = ControlledCredentialStore()
        let fake = try hub()
        let session = SessionModel(credentials: try config(store, prefs)) { _ in fake }
        await session.restoreIfNeeded()
        XCTAssertEqual(session.failure?.code, "KEYCHAIN_BACKEND_LOGIN_REQUIRED")
        XCTAssertFalse(session.authenticated)
        XCTAssertTrue(fake.loginRequests.isEmpty)
        let saves = await store.saves
        XCTAssertEqual(saves, 0)
        await session.signIn(displayName: "first", password: "test-password")
        XCTAssertFalse(prefs.needsCredentialBackendLogin(service: try key().service))
    }

    func testLoginSavesOnlyAfterPATMeAndUsesStableID() async throws {
        let store = ControlledCredentialStore()
        let prefs = MemorySessionAccountPreferences()
        let fake = try hub()
        let gate = CredentialGate<Me>()
        fake.meHandler = { try await gate.wait() }
        let session = SessionModel(credentials: try config(store, prefs)) { _ in fake }
        let login = Task { await session.signIn(displayName: "display-name-is-not-identity", password: "test-password") }
        await fulfillment(of: [gate.entered], timeout: 2)
        let before = await store.saves
        XCTAssertEqual(before, 0)
        XCTAssertFalse(session.authenticated)
        await gate.resolve(.success(try profile(id: account)))
        await login.value
        let saved = try await store.read(try key())
        XCTAssertEqual(saved?.token, "test-new-pat-0123456789")
        XCTAssertEqual(prefs.lastAccountID(service: try key().service), account)

        let rejectedStore = ControlledCredentialStore()
        let rejectedPrefs = MemorySessionAccountPreferences()
        fake.meHandler = nil
        fake.meResult = .failure(http(403))
        let rejected = SessionModel(credentials: try config(rejectedStore, rejectedPrefs)) { _ in fake }
        await rejected.signIn(displayName: "explicit", password: "test-password")
        XCTAssertFalse(rejected.authenticated)
        let writes = await rejectedStore.saves
        XCTAssertEqual(writes, 0)
        XCTAssertNil(rejectedPrefs.lastAccountID(service: try key().service))
    }

    func testOldRestore401DeleteArrivingAfterNewLoginCannotRemoveNewPATOrMetadata() async throws {
        let (store, prefs, _) = try seeded()
        let deleting = CredentialGate<Void>()
        await store.setRemoveGate(deleting)
        let oldHub = try hub()
        oldHub.meResult = .failure(http(401))
        let newHub = try hub()
        let session = SessionModel(credentials: try config(store, prefs)) { token in token == "test-old-pat" ? oldHub : newHub }
        let oldRestore = Task { await session.restore() }
        await fulfillment(of: [deleting.entered], timeout: 2)
        await session.signIn(displayName: "new login", password: "test-password")
        XCTAssertTrue(session.authenticated)
        await deleting.resolve(.success(()))
        await oldRestore.value
        let remaining = try await store.read(try key())
        XCTAssertEqual(remaining?.token, "test-new-pat-0123456789")
        XCTAssertTrue(session.authenticated)
        XCTAssertFalse(prefs.isAutomaticRestoreDisabled(try key()))
        XCTAssertEqual(prefs.lastAccountID(service: try key().service), account)
    }

    func testOldSaveArrivingAfterNewLoginIsSupersededInsideStore() async throws {
        let (store, prefs, _) = try seeded()
        let saving = CredentialGate<Void>()
        await store.setSaveGate(saving)
        let first = try hub(token: "test-first-pat-0123456789")
        let second = try hub(token: "test-second-pat-0123456789")
        let session = SessionModel(credentials: try config(store, prefs)) { _ in first }
        let oldLogin = Task { await session.signIn(displayName: "old", password: "test-password") }
        await fulfillment(of: [saving.entered], timeout: 2)
        first.issueResult = second.issueResult
        await session.signIn(displayName: "new", password: "test-password")
        await saving.resolve(.success(()))
        await oldLogin.value
        XCTAssertTrue(session.authenticated)
        let remaining = try await store.read(try key())
        XCTAssertEqual(remaining?.token, "test-second-pat-0123456789")
    }

    func testOldLogoutDeleteCannotDeleteNewLogin() async throws {
        let (store, prefs, _) = try seeded()
        let fake = try hub()
        let session = SessionModel(credentials: try config(store, prefs)) { _ in fake }
        await session.restore()
        let deleting = CredentialGate<Void>()
        await store.setRemoveGate(deleting)
        let logout = Task { await session.logout() }
        await fulfillment(of: [deleting.entered], timeout: 2)
        XCTAssertFalse(session.authenticated)
        XCTAssertTrue(prefs.isAutomaticRestoreDisabled(try key()))
        await session.signIn(displayName: "new", password: "test-password")
        await deleting.resolve(.success(()))
        await logout.value
        let remaining = try await store.read(try key())
        XCTAssertEqual(remaining?.token, "test-new-pat-0123456789")
        XCTAssertTrue(session.authenticated)
        XCTAssertFalse(prefs.isAutomaticRestoreDisabled(try key()))
    }

    func testLogoutFailurePersistsNoRestoreIntentAcrossRestartAndExplicitLoginClearsIt() async throws {
        let suite = "rr13-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = DefaultsSessionAccountPreferences(defaults: defaults, namespace: "fake")
        let (store, _, old) = try seeded()
        prefs.didSignIn(try key())
        let fake = try hub()
        let session = SessionModel(credentials: try config(store, prefs)) { _ in fake }
        await session.restore()
        await store.setRemoveError(.denied)
        await session.logout()
        XCTAssertNil(session.api)
        XCTAssertFalse(session.authenticated)
        XCTAssertEqual(session.persistence, .cleanupIncomplete)
        let freshPrefs = DefaultsSessionAccountPreferences(defaults: defaults, namespace: "fake")
        let restartedStore = ControlledCredentialStore(items: [try key(): old])
        let restarted = SessionModel(credentials: try config(restartedStore, freshPrefs)) { _ in fake }
        await restarted.restoreIfNeeded()
        XCTAssertEqual(restarted.phase, .signedOut)
        let reads = await restartedStore.reads
        XCTAssertEqual(reads, 0)
        await restarted.signIn(displayName: "explicit", password: "test-password")
        XCTAssertTrue(restarted.authenticated)
        XCTAssertFalse(freshPrefs.isAutomaticRestoreDisabled(try key()))
        let metadata = String(describing: defaults.dictionaryRepresentation())
        for secret in ["test-old-pat", "test-new-pat-0123456789", "test-password", "test-bootstrap"] { XCTAssertFalse(metadata.contains(secret)) }
        await restarted.logout()
        let removed = try await restartedStore.read(try key())
        XCTAssertNil(removed)
        XCTAssertFalse(restarted.authenticated)
        XCTAssertTrue(freshPrefs.isAutomaticRestoreDisabled(try key()))
    }

    func testCancelRestoreAndLoginDoNotStayLoadingOrPersistAfterCancellation() async throws {
        let (store, prefs, _) = try seeded()
        let fake = try hub()
        let gate = CredentialGate<Me>()
        fake.meHandler = { try await gate.wait() }
        let session = SessionModel(credentials: try config(store, prefs)) { _ in fake }
        let restoring = Task { await session.restore() }
        await fulfillment(of: [gate.entered], timeout: 2)
        restoring.cancel()
        await gate.resolve(.failure(URLError(.cancelled)))
        await restoring.value
        XCTAssertFalse(session.isBusy)
        XCTAssertFalse(session.authenticated)
        XCTAssertNil(session.failure)
        let loginGate = CredentialGate<Me>()
        fake.meHandler = { try await loginGate.wait() }
        let login = Task { await session.signIn(displayName: "explicit", password: "test-password") }
        await fulfillment(of: [loginGate.entered], timeout: 2)
        login.cancel()
        await loginGate.resolve(.success(try profile(id: account)))
        await login.value
        XCTAssertFalse(session.isBusy)
        XCTAssertFalse(session.authenticated)
        let saves = await store.saves
        XCTAssertEqual(saves, 0)

        let reading = CredentialGate<StoredCredential?>()
        await store.setReadGate(reading)
        let read = Task { await session.restore() }
        await fulfillment(of: [reading.entered], timeout: 2)
        read.cancel()
        await reading.resolve(.success(StoredCredential(token: "test-old-pat")))
        await read.value
        XCTAssertFalse(session.isBusy)
        XCTAssertEqual(session.phase, .signedOut)
        XCTAssertNil(session.failure)
    }

    func testAccountChangeReplacesModelsAndRejectsOldReadsAndDiffBodies() async throws {
        let fake = try hub()
        let model = AppModel { _ in fake }
        await model.session.signIn(displayName: "first", password: "test-password")
        let oldEditor = model.editor
        let oldBrowser = model.browser
        let gate = CredentialGate<AssetPage>()
        fake.listAssetsHandler = { _ in try await gate.wait() }
        let load = Task { await oldBrowser.load() }
        await fulfillment(of: [gate.entered], timeout: 2)
        oldEditor.body = "account-specific dirty body already admitted by GUI"
        await model.session.logout()
        XCTAssertFalse(model.editor === oldEditor)
        XCTAssertFalse(model.browser === oldBrowser)
        XCTAssertNotEqual(model.editor.body, oldEditor.body)
        await gate.resolve(.success(try JSONDecoder().decode(AssetPage.self, from: Data(#"{"items":[],"nextCursor":null}"#.utf8))))
        await load.value
        XCTAssertTrue(model.browser.assets.isEmpty)
        XCTAssertTrue(model.activity.events.isEmpty)
    }

    func testOldConfirmedProjectMutationCannotPublishIntoNewAccount() async throws {
        let fake = try hub()
        let model = AppModel { _ in fake }
        await model.session.signIn(displayName: "first", password: "test-password")
        let oldProjects = model.projects
        let gate = CredentialGate<Project>()
        fake.createProjectHandler = { _ in try await gate.wait() }
        let create = Task { await oldProjects.createProject(name: "old account project") }
        await fulfillment(of: [gate.entered], timeout: 2)
        fake.meResult = .success(try profile(id: other))
        await model.session.signIn(displayName: "second", password: "test-password")
        await gate.resolve(.success(try ModelTestFixtures.project(name: "old account project")))
        let result = await create.value
        XCTAssertNil(result)
        XCTAssertEqual(model.session.accountID, other)
        XCTAssertTrue(oldProjects.projects.isEmpty)
        XCTAssertTrue(model.projects.projects.isEmpty)
        XCTAssertTrue(model.activity.events.isEmpty)
    }
}

private actor CredentialGate<Value: Sendable> {
    nonisolated let entered = XCTestExpectation(description: "credential operation entered")
    private var continuation: CheckedContinuation<Value, Error>?
    func wait() async throws -> Value {
        try await withCheckedThrowingContinuation { continuation = $0; entered.fulfill() }
    }
    func resolve(_ result: Result<Value, Error>) { continuation?.resume(with: result); continuation = nil }
}

/// Delays occur before the backing store's atomic critical path, so tests can
/// control arrival order without weakening the actual epoch/version guarantee.
private actor ControlledCredentialStore: CredentialStore {
    private let backing: InMemoryCredentialStore
    private var readError: CredentialStoreError?
    private var saveError: CredentialStoreError?
    private var removeError: CredentialStoreError?
    private var readGate: CredentialGate<StoredCredential?>?
    private var saveGate: CredentialGate<Void>?
    private var removeGate: CredentialGate<Void>?
    private(set) var reads = 0
    private(set) var saves = 0
    init(items: [CredentialKey: StoredCredential] = [:]) { backing = InMemoryCredentialStore(items: items) }
    func setReadError(_ error: CredentialStoreError?) { readError = error }
    func setSaveError(_ error: CredentialStoreError?) { saveError = error }
    func setRemoveError(_ error: CredentialStoreError?) { removeError = error }
    func setReadGate(_ gate: CredentialGate<StoredCredential?>) { readGate = gate }
    func setSaveGate(_ gate: CredentialGate<Void>) { saveGate = gate }
    func setRemoveGate(_ gate: CredentialGate<Void>) { removeGate = gate }
    func activateEpoch(_ epoch: UInt64) async { await backing.activateEpoch(epoch) }
    func read(_ key: CredentialKey) async throws -> StoredCredential? {
        reads += 1
        if let readError { throw readError }
        if let gate = readGate { readGate = nil; return try await gate.wait() }
        return await backing.read(key)
    }
    func save(_ credential: StoredCredential, for key: CredentialKey, epoch: UInt64,
              expectedVersion: ExpectedCredentialVersion) async throws -> CredentialMutationResult {
        saves += 1
        if let gate = saveGate { saveGate = nil; try await gate.wait() }
        if let saveError { throw saveError }
        return await backing.save(credential, for: key, epoch: epoch, expectedVersion: expectedVersion)
    }
    func remove(_ key: CredentialKey, epoch: UInt64,
                expectedVersion: ExpectedCredentialVersion) async throws -> CredentialMutationResult {
        if let gate = removeGate { removeGate = nil; try await gate.wait() }
        if let removeError { throw removeError }
        return await backing.remove(key, epoch: epoch, expectedVersion: expectedVersion)
    }
}
