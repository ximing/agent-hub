import AgentHubContract
import AgentHubCore
@testable import AgentHubUI
import Foundation
import XCTest

@MainActor
final class InstallationStateTests: XCTestCase {
    func testSuccessfulRecordRefreshClearsOnlyPreviousRecordReadFailure() async throws {
        let test = try await setup()
        defer { try? FileManager.default.removeItem(at: test.root) }
        let state = test.root.appendingPathComponent("state")
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        let ledger = state.appendingPathComponent("managed-installations.json")
        try Data("invalid json".utf8).write(to: ledger)
        await test.model.refreshRecords()
        XCTAssertEqual(test.model.failure?.code, "LOCAL_RECORD_UNAVAILABLE")
        try FileManager.default.removeItem(at: ledger)
        await test.model.refreshRecords()
        XCTAssertNil(test.model.failure)
        test.model.failure = PresentedFailure(code: "EXTERNAL_WRITE_CONFLICT", message: "Preserve this operation failure", status: nil)
        await test.model.refreshRecords()
        XCTAssertEqual(test.model.failure?.code, "EXTERNAL_WRITE_CONFLICT")
    }

    func testBusyIsWaitingRatherThanFailureAndSuccessFeedbackIsIdentityGated() async throws {
        let test = try await setup()
        defer { try? FileManager.default.removeItem(at: test.root) }

        test.model.presentInstallationFailure(ManagedInstallationError.busy)
        XCTAssertEqual(test.model.phase, .idle)
        XCTAssertNil(test.model.failure)
        XCTAssertTrue(test.model.waitingStatus?.contains("另一个安装任务") == true)
        await test.model.refreshRecords()
        XCTAssertNil(test.model.waitingStatus)

        test.model.presentInstallationFailure(ManagedInstallationError.corruptState)
        XCTAssertEqual(test.model.phase, .failed)
        XCTAssertEqual(test.model.failure?.code, "PRECONDITION_FAILED")
        XCTAssertNil(test.model.waitingStatus)
        await test.model.refreshRecords()
        XCTAssertEqual(test.model.failure?.code, "PRECONDITION_FAILED", "A record refresh must not hide corruption")
        test.model.presentInstallationFailure(ManagedInstallationError.busy)
        XCTAssertEqual(test.model.failure?.code, "PRECONDITION_FAILED", "A later busy signal must not hide the real failure")
        XCTAssertNotNil(test.model.waitingStatus)
        test.model.waitingStatus = nil

        test.model.showSuccess("第一次检查完成")
        let first = try XCTUnwrap(test.model.successStatus)
        test.model.showSuccess("第二次检查完成")
        let second = try XCTUnwrap(test.model.successStatus)
        XCTAssertNotEqual(first.id, second.id)
        test.model.dismissSuccess(id: first.id)
        XCTAssertEqual(test.model.successStatus, second)
        test.model.dismissSuccess(id: second.id)
        XCTAssertNil(test.model.successStatus)
    }

    func testAutomaticPollClearsUnchangedWaitingAndPreservesRealFailure() async throws {
        let test = try await setup()
        defer { try? FileManager.default.removeItem(at: test.root) }
        test.model.resolvedDeviceID = ModelTestIDs.device
        test.model.waitingStatus = "上一个安装任务仍在执行"
        test.model.failure = PresentedFailure(code: "EXTERNAL_WRITE_CONFLICT", message: "保留真实修改冲突", status: nil)

        await test.model.checkForUpdates()

        XCTAssertNil(test.model.waitingStatus, "A successful automatic poll must clear its unchanged stale wait even while isChecking was true")
        XCTAssertEqual(test.model.failure?.code, "EXTERNAL_WRITE_CONFLICT")
    }

    func testManualCheckWithMissingDeviceDoesNotReportLatestButCompleteEmptyCheckCanSucceed() async throws {
        let test = try await setup()
        defer { try? FileManager.default.removeItem(at: test.root) }

        await test.model.checkForUpdates(reportSuccess: true)
        XCTAssertNil(test.model.successStatus)
        XCTAssertEqual(test.model.status, "无法确认此 Mac 的安装身份，更新检查未完成。")
        XCTAssertEqual(test.model.checkIncompleteNotice, "无法确认此 Mac 的安装身份，更新检查未完成。")

        test.model.resolvedDeviceID = ModelTestIDs.device
        await test.model.checkForUpdates(reportSuccess: true)
        XCTAssertEqual(test.model.successStatus?.message, "已是最新版本。")
        XCTAssertNil(test.model.checkIncompleteNotice, "A completed check must clear its unfinished explanation")
    }

    func testManualCheckReportsModifiedInstallationAsSkippedInsteadOfLatest() async throws {
        let test = try await setup()
        defer { try? FileManager.default.removeItem(at: test.root) }
        let state = test.root.appendingPathComponent("state")
        let identity = ManagedInstallationIdentity(serviceURL: "https://install-test.invalid",
            accountID: "11111111-1111-4111-8111-111111111111", deviceID: ModelTestIDs.device)
        let asset = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill")
        let body = "---\nname: review\ndescription: Review\n---\nfirst\n"
        let revision = try ModelTestFixtures.skillRevision(body: body, invocation: "modelSelectable")
        let checkout = try LocalSkillCheckoutStore(home: test.home).apply(accountID: identity.accountID, assetID: asset.id.raw,
            slug: asset.slug, revisionID: revision.id.raw, files: [.init(relativePath: "SKILL.md", text: body, executable: false)],
            serviceURL: identity.serviceURL).deletingLastPathComponent()
        let authorization = try ManagedInstallationAuthorization(home: test.home, product: .claude, useNativeGlobalDirectory: true)
        try FileManager.default.createDirectory(at: authorization.rootURL, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: authorization.rootURL.appendingPathComponent(asset.slug), withDestinationURL: checkout)
        _ = try await HubCheckoutInstaller(stateDirectory: state).adopt(identity: identity, asset: asset, revision: revision, authorization: authorization)
        test.model.resolvedDeviceID = ModelTestIDs.device
        await test.model.refreshRecords()
        let record = try XCTUnwrap(test.model.records.first)
        try "user edit".write(to: record.entityURL.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

        await test.model.checkForUpdates(reportSuccess: true)

        XCTAssertEqual(test.model.localStates[record.id], .modified)
        let message = try XCTUnwrap(test.model.successStatus?.message)
        XCTAssertTrue(message.contains("1 项因本机文件状态未更新"))
        XCTAssertFalse(message.contains("已是最新版本"))
        XCTAssertTrue(test.fake.assetQueries.isEmpty, "A modified installation must be skipped before reading an update candidate")
    }

    func testManualCheckReportsFailedUpdateInsteadOfLatest() async throws {
        let test = try await setup()
        defer { try? FileManager.default.removeItem(at: test.root) }
        let state = test.root.appendingPathComponent("state")
        let identity = ManagedInstallationIdentity(serviceURL: "https://install-test.invalid",
            accountID: "11111111-1111-4111-8111-111111111111", deviceID: ModelTestIDs.device)
        let asset = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill")
        let body = "---\nname: review\ndescription: Review\n---\nfirst\n"
        let revision = try ModelTestFixtures.skillRevision(body: body, invocation: "modelSelectable")
        let checkout = try LocalSkillCheckoutStore(home: test.home).apply(accountID: identity.accountID, assetID: asset.id.raw,
            slug: asset.slug, revisionID: revision.id.raw, files: [.init(relativePath: "SKILL.md", text: body, executable: false)],
            serviceURL: identity.serviceURL).deletingLastPathComponent()
        let authorization = try ManagedInstallationAuthorization(home: test.home, product: .claude, useNativeGlobalDirectory: true)
        try FileManager.default.createDirectory(at: authorization.rootURL, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: authorization.rootURL.appendingPathComponent(asset.slug), withDestinationURL: checkout)
        _ = try await HubCheckoutInstaller(stateDirectory: state).adopt(identity: identity, asset: asset, revision: revision, authorization: authorization)
        test.model.resolvedDeviceID = ModelTestIDs.device
        let updated = try ModelTestFixtures.asset(id: asset.id.raw, kind: "skill", head: ModelTestIDs.revision2)
        test.fake.assetResults[asset.id.raw] = .success(updated)
        test.fake.revisionResults["\(asset.id.raw)/\(ModelTestIDs.revision2)"] = .failure(HubClientError.transport("offline"))

        await test.model.checkForUpdates(reportSuccess: true)

        let message = try XCTUnwrap(test.model.successStatus?.message)
        XCTAssertTrue(message.contains("1 项更新失败"))
        XCTAssertFalse(message.contains("已是最新版本"))
        let record = try XCTUnwrap(test.model.records.first)
        XCTAssertTrue(test.model.recordStatuses[record.id]?.contains("等待更新") == true)
    }

    func testAutomaticPollingUpdatesAdoptedNativeLinksWithoutCreatingServerPlans() async throws {
        let test = try await setup()
        defer { try? FileManager.default.removeItem(at: test.root) }
        let state = test.root.appendingPathComponent("state")
        let identity = ManagedInstallationIdentity(serviceURL: "https://install-test.invalid",
            accountID: "11111111-1111-4111-8111-111111111111", deviceID: ModelTestIDs.device)
        let asset = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill")
        let initial = "---\nname: review\ndescription: Review\n---\nfirst\n"
        let revision = try ModelTestFixtures.skillRevision(body: initial, invocation: "modelSelectable")
        let checkout = try LocalSkillCheckoutStore(home: test.home).apply(accountID: identity.accountID, assetID: asset.id.raw,
            slug: asset.slug, revisionID: revision.id.raw, files: [.init(relativePath: "SKILL.md", text: initial, executable: false)],
            serviceURL: identity.serviceURL).deletingLastPathComponent()
        for product in [LocalAgentProduct.claude, .codex] {
            let authorization = try ManagedInstallationAuthorization(home: test.home, product: product, useNativeGlobalDirectory: true)
            try FileManager.default.createDirectory(at: authorization.rootURL, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: authorization.rootURL.appendingPathComponent(asset.slug), withDestinationURL: checkout)
            _ = try await HubCheckoutInstaller(stateDirectory: state).adopt(identity: identity, asset: asset, revision: revision, authorization: authorization)
        }
        let next = "---\nname: review\ndescription: Review\n---\nsecond\n"
        let updated = try ModelTestFixtures.asset(id: asset.id.raw, kind: "skill", head: ModelTestIDs.revision2)
        test.fake.assetResults[asset.id.raw] = .success(updated)
        test.fake.revisionResults["\(asset.id.raw)/\(ModelTestIDs.revision2)"] = .success(try ModelTestFixtures.skillRevision(id: ModelTestIDs.revision2, body: next, invocation: "modelSelectable"))
        test.model.resolvedDeviceID = ModelTestIDs.device
        await test.model.checkForUpdates()
        XCTAssertEqual(test.model.records.count, 2)
        for record in test.model.records {
            XCTAssertEqual(record.revisionID, ModelTestIDs.revision2)
            XCTAssertEqual(test.model.localStates[record.id], .present)
            XCTAssertEqual(try String(contentsOf: record.entityURL.appendingPathComponent("SKILL.md"), encoding: .utf8), next)
        }
        XCTAssertTrue(test.fake.bindingRequests.isEmpty)
        XCTAssertEqual(test.fake.installationReadinessCalls, 0)
    }
    func testCloudFailureNeverBecomesInstalledOrWritesNativeDirectory() async throws {
        let test = try await setup()
        defer { try? FileManager.default.removeItem(at: test.root) }
        let asset = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill")
        test.fake.assetResults[asset.id.raw] = .success(asset)
        test.fake.revisionResults["\(asset.id.raw)/\(asset.headRevisionId!.raw)"] = .failure(HubClientError.transport("revision read offline"))
        await test.model.install(asset: asset, product: .claude)
        XCTAssertEqual(test.model.phase, .waitingForNetwork)
        XCTAssertEqual(test.model.failure?.code, "TRANSPORT")
        XCTAssertNotNil(test.model.failure)
        XCTAssertTrue(test.model.records.isEmpty)
        XCTAssertEqual(test.model.installedCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: test.home.appendingPathComponent(".claude/skills/review/SKILL.md").path))
        XCTAssertTrue(test.fake.bindingRequests.isEmpty)
    }

    func testEmptyInventoryAutomaticPollDoesNotCallReadinessOrCreateRelations() async throws {
        let test = try await setup()
        defer { try? FileManager.default.removeItem(at: test.root) }
        await test.model.checkForUpdates()
        XCTAssertEqual(test.fake.installationReadinessCalls, 0)
        XCTAssertTrue(test.fake.bindingRequests.isEmpty)
        XCTAssertEqual(test.model.phase, .idle)
    }

    func testEmptyAgentSelectionFailsBeforeAnyRemoteMutation() async throws {
        let test = try await setup()
        defer { try? FileManager.default.removeItem(at: test.root) }
        let asset = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill")
        await test.model.install(asset: asset, products: [])
        XCTAssertEqual(test.model.failure?.code, "INVALID_REQUEST")
        XCTAssertEqual(test.model.failure?.message, "请至少选择一个 Agent。")
        XCTAssertEqual(test.fake.installationReadinessCalls, 0)
        XCTAssertTrue(test.fake.assetQueries.isEmpty)
        XCTAssertNil(test.model.installConfirmationProduct)
    }

    func testBatchReusesCloudAssetAndDefersBackgroundChecks() async throws {
        let test = try await setup()
        defer { try? FileManager.default.removeItem(at: test.root) }
        let asset = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill")
        test.model.pendingAgentInstall = PendingAgentInstallBatch(assetID: asset.id.raw,
            remaining: [.cursor], pausedProduct: nil, completed: [],
            projectDirectory: nil, automaticUpdates: true, replacePolicy: .preserveUnmanaged, destinations: [])
        test.model.batchAssetSnapshot = asset
        await test.model.checkForUpdates()
        XCTAssertEqual(test.fake.installationReadinessCalls, 0)
        XCTAssertTrue(test.fake.assetQueries.isEmpty)
        test.fake.revisionResults["\(asset.id.raw)/\(asset.headRevisionId!.raw)"] = .failure(HubClientError.transport("revision read offline"))
        await test.model.install(asset: asset, product: .claude)
        XCTAssertTrue(test.fake.assetQueries.isEmpty, "A later target must reuse the batch cloud version")
        XCTAssertEqual(test.model.failure?.code, "TRANSPORT")
        test.model.cancelReadsOrOperations()
        XCTAssertNil(test.model.batchAssetSnapshot)
        XCTAssertNil(test.model.activeInstallationTarget)
        XCTAssertNil(test.model.pendingAgentInstall)
    }

    func testFailedAgentStopsTheRestOfTheSelection() async throws {
        let test = try await setup()
        defer { try? FileManager.default.removeItem(at: test.root) }
        let asset = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill")
        test.fake.assetResults[asset.id.raw] = .success(asset)
        test.fake.revisionResults["\(asset.id.raw)/\(asset.headRevisionId!.raw)"] = .failure(HubClientError.transport("revision read offline"))
        await test.model.install(asset: asset, products: [.cursor, .claude])
        XCTAssertEqual(test.model.phase, .waitingForNetwork)
        XCTAssertEqual(test.model.failure?.code, "TRANSPORT")
        XCTAssertEqual(test.fake.installationReadinessCalls, 1, "Cursor must not start after Claude fails")
        XCTAssertNil(test.model.installConfirmationProduct)
        XCTAssertTrue(test.model.records.isEmpty)
    }

    func testUnsupportedTypeFailsBeforeAnyRemoteMutation() async throws {
        let test = try await setup()
        defer { try? FileManager.default.removeItem(at: test.root) }
        let prompt = try ModelTestFixtures.asset()
        await test.model.install(asset: prompt, product: .claude)
        XCTAssertEqual(test.model.failure?.code, "UNSUPPORTED")
        XCTAssertTrue(test.fake.bindingRequests.isEmpty)
        XCTAssertTrue(test.fake.assetQueries.isEmpty)
    }

    func testInvalidationRejectsLateAssetResponseAndRevokesWriteAdmission() async throws {
        let test = try await setup()
        defer { try? FileManager.default.removeItem(at: test.root) }
        let asset = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill")
        let entered = expectation(description: "asset read entered")
        var continuation: CheckedContinuation<Asset, Error>?
        test.fake.assetHandler = { _ in try await withCheckedThrowingContinuation { continuation = $0; entered.fulfill() } }
        let oldAccess = test.model.installationWriteAccess
        let request = Task { await test.model.install(asset: asset, product: .claude) }
        await fulfillment(of: [entered], timeout: 1)
        test.model.invalidateAccountScope()
        continuation?.resume(returning: asset)
        await request.value
        XCTAssertFalse(oldAccess.isActive)
        XCTAssertEqual(test.model.phase, .idle)
        XCTAssertTrue(test.model.records.isEmpty)
        XCTAssertTrue(test.fake.bindingRequests.isEmpty)
    }

    func testConcurrentInstallIsCoalescedWhilePreparing() async throws {
        let test = try await setup()
        defer { try? FileManager.default.removeItem(at: test.root) }
        let asset = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill")
        let entered = expectation(description: "first asset")
        var continuation: CheckedContinuation<Asset, Error>?
        var reads = 0
        test.fake.assetHandler = { _ in
            reads += 1
            return try await withCheckedThrowingContinuation { continuation = $0; entered.fulfill() }
        }
        let request = Task { await test.model.install(asset: asset, product: .claude) }
        await fulfillment(of: [entered], timeout: 1)
        await test.model.install(asset: asset, product: .codex)
        XCTAssertEqual(reads, 1)
        continuation?.resume(returning: asset)
        await request.value
    }

    func testReplaceSelectedReachesPreflightAndDefaultLeavesTheDirectory() async throws {
        let test = try await setup()
        defer { try? FileManager.default.removeItem(at: test.root) }
        let asset = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill")
        let revision = try ModelTestFixtures.skillRevision(assetID: asset.id.raw, id: ModelTestIDs.revision1,
            body: "---\nname: review\ndescription: Test\ndisable-model-invocation: true\n---\nBody\n")
        test.fake.assetResults[asset.id.raw] = .success(asset)
        test.fake.revisionResults["\(asset.id.raw)/\(ModelTestIDs.revision1)"] = .success(revision)
        let skills = test.home.appendingPathComponent(".claude/skills")
        let selected = skills.appendingPathComponent("review")
        try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: true)
        let skillFile = selected.appendingPathComponent("SKILL.md")
        try Data("old local skill".utf8).write(to: skillFile)
        let sibling = skills.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        try Data("keep sibling".utf8).write(to: sibling.appendingPathComponent("SKILL.md"))

        await test.model.install(asset: asset, products: [.claude])
        XCTAssertEqual(test.model.failure?.code, "TARGET_EXISTS")
        XCTAssertEqual(try String(contentsOf: skillFile, encoding: .utf8), "old local skill")
        XCTAssertTrue(test.fake.bindingRequests.isEmpty)
        XCTAssertNil(try? FileManager.default.destinationOfSymbolicLink(atPath: selected.path))

        await test.model.install(asset: asset, products: [.claude], replacePolicy: .replaceSelectedDirectory)
        XCTAssertNotEqual(test.model.failure?.code, "TARGET_EXISTS")
        XCTAssertEqual(test.model.failure?.message, "desired state not stubbed")
        XCTAssertEqual(try String(contentsOf: skillFile, encoding: .utf8), "old local skill")
        XCTAssertEqual(try String(contentsOf: sibling.appendingPathComponent("SKILL.md"), encoding: .utf8), "keep sibling")
        XCTAssertTrue(test.fake.bindingRequests.isEmpty)
    }

    func testAutomaticUpdateTogglePreemptsBackgroundCheck() async throws {
        let test = try await setup()
        defer { try? FileManager.default.removeItem(at: test.root) }
        let identity = ManagedInstallationIdentity(serviceURL: "https://install-test.invalid",
            accountID: "11111111-1111-4111-8111-111111111111", deviceID: ModelTestIDs.device)
        let asset = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill")
        let body = "---\nname: review\ndescription: Review\n---\nfirst\n"
        let revision = try ModelTestFixtures.skillRevision(body: body, invocation: "modelSelectable")
        let checkout = try LocalSkillCheckoutStore(home: test.home).apply(accountID: identity.accountID, assetID: asset.id.raw,
            slug: asset.slug, revisionID: revision.id.raw, files: [.init(relativePath: "SKILL.md", text: body, executable: false)],
            serviceURL: identity.serviceURL).deletingLastPathComponent()
        let authorization = try ManagedInstallationAuthorization(home: test.home, product: .claude, useNativeGlobalDirectory: true)
        try FileManager.default.createDirectory(at: authorization.rootURL, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: authorization.rootURL.appendingPathComponent(asset.slug), withDestinationURL: checkout)
        _ = try await HubCheckoutInstaller(stateDirectory: test.root.appendingPathComponent("state")).adopt(
            identity: identity, asset: asset, revision: revision, authorization: authorization)
        test.model.resolvedDeviceID = ModelTestIDs.device
        await test.model.refreshRecords()
        let record = try XCTUnwrap(test.model.records.first)
        test.model.isChecking = true
        test.model.phase = .preparing

        await test.model.setAutomaticUpdates(recordID: record.id, enabled: false)

        XCTAssertFalse(test.model.isChecking)
        XCTAssertFalse(try XCTUnwrap(test.model.records.first).automaticUpdates)
        XCTAssertEqual(test.model.successStatus?.message, "已固定当前版本。")
        XCTAssertEqual(test.fake.installationReadinessCalls, 0)
    }

    func testForegroundInstallPreemptsBackgroundCheckAndKeepsControlsAvailable() async throws {
        let test = try await setup()
        defer { try? FileManager.default.removeItem(at: test.root) }
        let asset = try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill")
        test.fake.assetResults[asset.id.raw] = .success(asset)
        test.fake.revisionResults["\(asset.id.raw)/\(asset.headRevisionId!.raw)"] = .failure(HubClientError.transport("offline"))
        test.model.isChecking = true
        test.model.phase = .preparing
        let previousGeneration = test.model.operationGeneration
        let previousAccess = test.model.installationWriteAccess

        XCTAssertTrue(test.model.isBusy)
        XCTAssertFalse(test.model.isUserOperationInProgress, "A background check must not disable the installation sheet")

        await test.model.install(asset: asset, product: .claude)

        XCTAssertGreaterThan(test.model.operationGeneration, previousGeneration)
        XCTAssertFalse(previousAccess.isActive, "The cancelled background round must lose write admission")
        XCTAssertEqual(test.fake.installationReadinessCalls, 1, "The explicit install must start instead of returning while a check is busy")
        XCTAssertEqual(test.model.failure?.code, "TRANSPORT")
        XCTAssertFalse(test.model.isChecking)
        XCTAssertFalse(test.model.isUserOperationInProgress)
    }

    private func setup() async throws -> (model: InstallationModel, fake: FakeHub, root: URL, home: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("installation-state-\(UUID().uuidString)")
        let home = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let fake = FakeHub()
        _ = try await makeModelTestApp(fake: fake)
        fake.installationReadinessResult = .success(try modelDecode(InstallationReadiness.self, [
            "protocolVersion":1,"adapterVersion":"2026-11-22","exactRevisionCompile":true,"nativeSkillEntry":"native-skill-directory",
            "nativeSkillTargets":[["product":"claude","scope":"user","logicalRoot":"claudeUserSkills","deploymentEnabled":true,"profileVersion":"fixture"],
                                  ["product":"codex","scope":"user","logicalRoot":"agentsUserSkills","deploymentEnabled":true,"profileVersion":"fixture"]],
        ]))
        let base = URL(string: "https://install-test.invalid")!
        let credentials = try SessionCredentialConfiguration(serviceURL: base, store: InMemoryCredentialStore(), preferences: MemorySessionAccountPreferences())
        let session = SessionModel(credentials: credentials) { _ in fake }
        await session.signIn(displayName: "test", password: "test-password")
        // The installation coordinator resolves an existing local identity without registering another device.
        try LocalInstallationStore(directory: root.appendingPathComponent("state")).record(serviceURL: base.absoluteString,
            accountID: "11111111-1111-4111-8111-111111111111", deviceID: ModelTestIDs.device)
        return (InstallationModel(session: session, stateDirectory: root.appendingPathComponent("state"), homeDirectory: home), fake, root, home)
    }
}
