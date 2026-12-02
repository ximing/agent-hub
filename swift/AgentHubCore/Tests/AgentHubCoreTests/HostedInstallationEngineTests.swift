import AgentHubContract
import Darwin
import Foundation
import XCTest
@testable import AgentHubCore

@MainActor
final class HostedInstallationEngineTests: XCTestCase {
    private let instant = Date(timeIntervalSince1970: 1_893_456_000)
    private let device = "66666666-6666-4666-8666-666666666666"
    private let account = "11111111-1111-4111-8111-111111111111"
    private let assetID = "22222222-2222-4222-8222-222222222222"
    private let revision = "33333333-3333-4333-8333-333333333333"
    private let otherRevision = "44444444-4444-4444-8444-444444444444"
    private let binding = "77777777-7777-4777-8777-777777777777"
    private let stamp = "2026-11-22T12:00:00.000Z"

    func testReviewDocumentsKeepLegacyShapeAndRoundTripOptionalBatch() throws {
        let invocation = InvocationRepairDocument(service: "https://hub.example", accountID: account, deviceID: device,
            assetID: assetID, baseHeadID: revision, product: "claude", projectPath: nil, automaticUpdates: true,
            archiveDigest: String(repeating: "a", count: 64), findings: [])
        let legacy = LegacySubscriptionDocument(service: "https://hub.example", accountID: account, deviceID: device,
            assetID: assetID, product: "codex", localInstanceID: device, logicalRoot: "agentsUserSkills", slug: "review",
            scope: "user", bindingID: binding, projectPath: nil, projectID: nil,
            fingerprint: String(repeating: "b", count: 64), automaticUpdates: false, candidates: [])
        let oldInvocation = try JSONEncoder().encode(invocation)
        let oldLegacy = try JSONEncoder().encode(legacy)
        XCTAssertFalse(String(decoding: oldInvocation, as: UTF8.self).contains("\"batch\""))
        XCTAssertFalse(String(decoding: oldLegacy, as: UTF8.self).contains("\"batch\""))
        XCTAssertNil(try JSONDecoder().decode(InvocationRepairDocument.self, from: oldInvocation).batch)
        XCTAssertNil(try JSONDecoder().decode(LegacySubscriptionDocument.self, from: oldLegacy).batch)

        let batch = HostedInstallationBatchDocument(products: ["claude", "codex", "grok"],
            completed: [HostedAgentInstallItem(agents: ["claude"], status: "completed", installed: true,
                installationID: UUID().uuidString)], replacePolicy: "preserveUnmanaged")
        var resumedInvocation = invocation
        resumedInvocation.batch = batch
        var resumedLegacy = legacy
        resumedLegacy.batch = batch
        XCTAssertEqual(try JSONDecoder().decode(InvocationRepairDocument.self,
            from: JSONEncoder().encode(resumedInvocation)).batch, batch)
        XCTAssertEqual(try JSONDecoder().decode(LegacySubscriptionDocument.self,
            from: JSONEncoder().encode(resumedLegacy)).batch, batch)
    }

    func testFormalInstallWritesFilesReceiptAndDoesNotStoreReplacePolicy() async throws {
        var fixture = try makeFixture()
        let result = try await HostedInstallationEngine.perform(intent: &fixture.intent, asset: fixture.asset, client: fixture.client,
            identity: fixture.identity, homeDirectory: fixture.home, replacePolicy: .preserveUnmanaged, services: fixture.services, hooks: fixture.hooks)
        XCTAssertTrue(result.installed)
        XCTAssertFalse(result.receiptPending)
        XCTAssertEqual(fixture.client.compileCount, 1)
        XCTAssertEqual(fixture.client.receiptCount, 1)
        let skill: String = try XCTUnwrap(result.entityPath)
        XCTAssertEqual(try String(contentsOfFile: skill + "/references/note.txt"), "first")
        let records = try await fixture.services.managedStore.records()
        XCTAssertEqual(records.count, 1)
        XCTAssertFalse(records[0].receiptPending)
        XCTAssertTrue(records[0].automaticUpdates)
        let workflow = try Data(contentsOf: fixture.state.appendingPathComponent("installation-workflows.json"))
        XCTAssertFalse(String(decoding: workflow, as: UTF8.self).contains("replace"))
        let fileMode = try mode(fixture.state.appendingPathComponent("installation-workflows.json"))
        let directoryMode = try mode(fixture.state)
        XCTAssertEqual(fileMode & 0o077, 0)
        XCTAssertEqual(directoryMode & 0o077, 0)
    }

    func testReceiptFailureStaysInstalledAndRetryDoesNotRecompile() async throws {
        var fixture = try makeFixture()
        fixture.client.failReceipt = true
        let first = try await HostedInstallationEngine.perform(intent: &fixture.intent, asset: fixture.asset, client: fixture.client,
            identity: fixture.identity, homeDirectory: fixture.home, replacePolicy: .preserveUnmanaged, services: fixture.services, hooks: fixture.hooks)
        XCTAssertTrue(first.installed)
        XCTAssertTrue(first.receiptPending)
        let pendingRecords = try await fixture.services.managedStore.records()
        XCTAssertEqual(pendingRecords.first?.receiptPending, true)
        let installedPath: String = try XCTUnwrap(first.entityPath)
        XCTAssertEqual(try String(contentsOfFile: installedPath + "/references/note.txt"), "first")
        let compiles = fixture.client.compileCount
        fixture.client.failReceipt = false
        let second = try await HostedInstallationEngine.perform(intent: &fixture.intent, asset: fixture.asset, client: fixture.client,
            identity: fixture.identity, homeDirectory: fixture.home, replacePolicy: .preserveUnmanaged, services: fixture.services, hooks: fixture.hooks)
        XCTAssertFalse(second.receiptPending)
        XCTAssertEqual(fixture.client.compileCount, compiles)
        let delivered = try await fixture.services.managedStore.records()
        XCTAssertEqual(delivered.first?.receiptPending, false)
    }

    func testPlanRevisionMismatchWritesNothing() async throws {
        var fixture = try makeFixture()
        fixture.client.resolvedRevision = otherRevision
        do {
            _ = try await HostedInstallationEngine.perform(intent: &fixture.intent, asset: fixture.asset, client: fixture.client,
                identity: fixture.identity, homeDirectory: fixture.home, replacePolicy: .preserveUnmanaged, services: fixture.services, hooks: fixture.hooks)
            XCTFail("mismatched plan must not apply")
        } catch let error as HubClientError {
            guard case .invalidRequest = error else { XCTFail("unexpected \(error)"); return }
        }
        XCTAssertEqual(fixture.client.receiptCount, 0)
        let mismatched = try await fixture.services.managedStore.records()
        XCTAssertTrue(mismatched.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent(".claude/skills/review/SKILL.md").path))
    }

    func testCorruptArtifactWritesNothing() async throws {
        var fixture = try makeFixture(payload: Data("not-an-artifact".utf8))
        do {
            _ = try await HostedInstallationEngine.perform(intent: &fixture.intent, asset: fixture.asset, client: fixture.client,
                identity: fixture.identity, homeDirectory: fixture.home, replacePolicy: .preserveUnmanaged, services: fixture.services, hooks: fixture.hooks)
            XCTFail("corrupt artifact must not apply")
        } catch { }
        let corruptRecords = try await fixture.services.managedStore.records()
        XCTAssertTrue(corruptRecords.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent(".claude/skills/review").path))
    }

    func testOtherAccountDoesNotAdoptAndExternalEditIsKept() async throws {
        var fixture = try makeFixture()
        let installed = try await HostedInstallationEngine.perform(intent: &fixture.intent, asset: fixture.asset, client: fixture.client,
            identity: fixture.identity, homeDirectory: fixture.home, replacePolicy: .preserveUnmanaged, services: fixture.services, hooks: fixture.hooks)
        let path = try XCTUnwrap(installed.entityPath) + "/references/note.txt"
        let other = ManagedInstallationIdentity(serviceURL: "https://other.example", accountID: account, deviceID: device)
        var foreign = fixture.intent
        foreign.accountID = other.accountID
        foreign.service = other.serviceURL
        foreign.id = UUID().uuidString
        foreign.installationID = installed.installationID
        do {
            _ = try await HostedInstallationEngine.perform(intent: &foreign, asset: fixture.asset, client: fixture.client, identity: other,
                homeDirectory: fixture.home, replacePolicy: .preserveUnmanaged, services: fixture.services, hooks: fixture.hooks)
            XCTFail("other account must not adopt")
        } catch let error as ManagedInstallationError {
            XCTAssertEqual(error, .ownershipMismatch)
        }
        XCTAssertEqual(try String(contentsOfFile: path), "first")
        try Data("user edit".utf8).write(to: URL(fileURLWithPath: path))
        fixture.client.resolvedRevision = otherRevision
        fixture.asset = try asset(head: otherRevision)
        do {
            _ = try await HostedInstallationEngine.perform(intent: &fixture.intent, asset: fixture.asset, client: fixture.client,
                identity: fixture.identity, homeDirectory: fixture.home, replacePolicy: .preserveUnmanaged, services: fixture.services, hooks: fixture.hooks)
            XCTFail("external edit must stop the update")
        } catch let error as ManagedInstallationError {
            XCTAssertEqual(error, .modifiedTarget)
        }
        XCTAssertEqual(try String(contentsOfFile: path), "user edit")
    }

    func testReplaceSelectedDoesNotFollowASkillSymlink() async throws {
        var fixture = try makeFixture()
        let outside = fixture.root.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("keep-outside".utf8).write(to: outside.appendingPathComponent("SKILL.md"))
        let skills = fixture.home.appendingPathComponent(".claude/skills")
        try FileManager.default.createDirectory(at: skills, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: skills.appendingPathComponent("review"), withDestinationURL: outside)
        do {
            _ = try await HostedInstallationEngine.perform(intent: &fixture.intent, asset: fixture.asset, client: fixture.client,
                identity: fixture.identity, homeDirectory: fixture.home, replacePolicy: .replaceSelectedDirectory, services: fixture.services, hooks: fixture.hooks)
        } catch { }
        XCTAssertEqual(try String(contentsOf: outside.appendingPathComponent("SKILL.md"), encoding: .utf8), "keep-outside")
        let sibling = skills.appendingPathComponent("other")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sibling.path))
    }

    func testSharedRootGroupsAndAmbiguousReplaceIsRejected() throws {
        let home = URL(fileURLWithPath: "/tmp/agent-hub-hosted-\(UUID().uuidString)", isDirectory: true)
        let groups = try HostedInstallationEngine.destinations(products: [.codex, .grok, .claude], home: home, projectDirectory: nil, replacePolicy: .preserveUnmanaged)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups.first { $0.products.contains(.codex) }?.products, [.codex, .grok])
        XCTAssertThrowsError(try HostedInstallationEngine.destinations(products: [.claude, .codex], home: home, projectDirectory: nil, replacePolicy: .replaceSelectedDirectory)) { error in
            XCTAssertEqual(error as? HostedInstallationRejection, .ambiguousReplace)
        }
    }

    func testWorkflowLockBlocksTheOtherSaveAndCorruptJsonIsNotEmpty() async throws {
        let root = temporary()
        let store = InstallationWorkflowStore(directory: root)
        let first = intent(id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa")
        let second = intent(id: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb")
        try await store.save(first)
        let lock = root.appendingPathComponent(".installation-workflows.lock")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", "import fcntl,os,sys; fd=os.open(sys.argv[1], os.O_RDWR); fcntl.flock(fd, fcntl.LOCK_EX); print('locked', flush=True); sys.stdin.readline()", lock.path]
        let output = Pipe()
        let input = Pipe()
        process.standardOutput = output
        process.standardInput = input
        try process.run()
        defer { process.terminate() }
        _ = output.fileHandleForReading.readData(ofLength: 6)
        let blocked = Task.detached { try await store.save(second) }
        try await Task.sleep(nanoseconds: 200_000_000)
        let during = try String(contentsOf: root.appendingPathComponent("installation-workflows.json"), encoding: .utf8)
        XCTAssertTrue(during.contains(first.id))
        XCTAssertFalse(during.contains(second.id))
        input.fileHandleForWriting.write(Data("\n".utf8))
        try await blocked.value
        let after = try await store.intents(service: first.service, accountID: first.accountID, deviceID: first.deviceID)
        XCTAssertEqual(Set(after.map(\.id)), [first.id, second.id])
        try Data("{".utf8).write(to: root.appendingPathComponent("installation-workflows.json"))
        do {
            _ = try await store.intents(service: first.service, accountID: first.accountID, deviceID: first.deviceID)
            XCTFail("corrupt ledger must not decode as empty")
        } catch let error as ManagedInstallationError {
            XCTAssertEqual(error, .corruptState)
        }
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("installation-workflows.json"), encoding: .utf8), "{")
    }

    func testInvocationOfferAndHeadChangeDoesNotUpload() async throws {
        let mismatched = try revision(invocation: "userOnly", markdown: "---\nname: review\ndescription: 中文正式安装\n---\nbody\n")
        let offer = try HostedRepairWorkflow.offer(revision: mismatched, expectedRevisionID: revision, assetID: assetID, service: "https://hub.example", accountID: account)
        XCTAssertEqual(offer?.0.baseHeadID, revision)
        let matched = try revision(invocation: "modelSelectable", markdown: "---\nname: review\ndescription: 中文正式安装\n---\nbody\n")
        XCTAssertNil(try HostedRepairWorkflow.offer(revision: matched, expectedRevisionID: revision, assetID: assetID, service: "https://hub.example", accountID: account))
        var fixture = try makeFixture()
        fixture.client.head = otherRevision
        let review = InvocationRepairReview(service: fixture.identity.serviceURL, accountID: account, assetID: assetID, baseHeadID: revision)
        do {
            _ = try await HostedRepairWorkflow.publish(review: review, product: .claude, projectPath: nil, client: fixture.client,
                store: InvocationRepairStore(directory: fixture.state), workflowStore: fixture.services.workflowStore, deviceID: device,
                makeUUID: { UUID() }, sleep: { _ in }, check: {})
            XCTFail("moved head must not publish")
        } catch let error as HubClientError {
            guard case .conflict = error else { XCTFail("unexpected \(error)"); return }
        }
        XCTAssertEqual(fixture.client.uploadCount, 0)
    }

    func testResolveDoesNotMutateWhenTheFingerprintChanged() async throws {
        var fixture = try makeFixture()
        let document = LegacySubscriptionDocument(service: fixture.identity.serviceURL, accountID: account, deviceID: device, assetID: assetID,
            product: "claude", localInstanceID: device, logicalRoot: "claudeUserSkills", slug: "review", scope: "user", bindingID: binding,
            projectPath: nil, projectID: nil, fingerprint: String(repeating: "ab", count: 32), automaticUpdates: true, candidates: [])
        do {
            try await HostedRepairWorkflow.resolveConfirmed(document: document, client: fixture.client, validate: {}, check: {})
            XCTFail("changed fingerprint must stop")
        } catch is LegacySkillSubscriptionConflict.ReviewError { }
        XCTAssertEqual(fixture.client.subscriptionWrites, 0)
    }

    func testBackgroundUpdateDoesNotReenableADisabledRelation() async throws {
        var fixture = try makeFixture()
        let installed = try await HostedInstallationEngine.perform(intent: &fixture.intent, asset: fixture.asset, client: fixture.client,
            identity: fixture.identity, homeDirectory: fixture.home, replacePolicy: .preserveUnmanaged, services: fixture.services, hooks: fixture.hooks)
        XCTAssertNotNil(fixture.intent.bindingID)
        let compiles = fixture.client.compileCount
        let writes = fixture.client.subscriptionWrites
        let patches = fixture.client.patchBindingCount
        fixture.client.relationsEnabled = false
        fixture.client.head = otherRevision
        fixture.asset = try asset(head: otherRevision)
        let skill = try XCTUnwrap(installed.entityPath) + "/references/note.txt"
        let before = try String(contentsOfFile: skill, encoding: .utf8)
        do {
            _ = try await HostedInstallationEngine.perform(intent: &fixture.intent, asset: fixture.asset, client: fixture.client,
                identity: fixture.identity, homeDirectory: fixture.home, replacePolicy: .preserveUnmanaged, services: fixture.services,
                hooks: fixture.hooks, relationPolicy: .background)
            XCTFail("a disabled binding must not be updated")
        } catch HostedInstallationRejection.disabledRelation {}
        XCTAssertEqual(fixture.client.patchBindingCount, patches)
        XCTAssertEqual(fixture.client.subscriptionWrites, writes)
        XCTAssertEqual(fixture.client.compileCount, compiles)
        XCTAssertEqual(try String(contentsOfFile: skill, encoding: .utf8), before)
    }

    func testFinishPendingConfirmsPinnedReceiptWithoutCompileOrDownload() async throws {
        var fixture = try makeFixture()
        fixture.client.failReceipt = true
        let installed = try await HostedInstallationEngine.perform(intent: &fixture.intent, asset: fixture.asset, client: fixture.client,
            identity: fixture.identity, homeDirectory: fixture.home, replacePolicy: .preserveUnmanaged, services: fixture.services, hooks: fixture.hooks)
        XCTAssertTrue(installed.receiptPending)
        let saved = try await fixture.services.managedStore.records()
        let record = try XCTUnwrap(saved.first)
        try await fixture.services.managedStore.setAutomaticUpdates(id: record.id, identity: fixture.identity, enabled: false)
        let compiles = fixture.client.compileCount
        fixture.client.failReceipt = false
        let report = try await InstallationMaintenance.finishPending(identity: fixture.identity, services: fixture.services, client: fixture.client,
            hooks: fixture.hooks, authorization: nil)
        XCTAssertFalse(report.closed)
        XCTAssertEqual(report.items.first?.outcome, "updated")
        XCTAssertEqual(report.items.first?.message, InstallationMaintenance.receiptDeliveredMessage)
        XCTAssertEqual(fixture.client.compileCount, compiles)
        XCTAssertEqual(fixture.client.receiptCount, 1)
        let afterReceipt = try await fixture.services.managedStore.records()
        XCTAssertEqual(afterReceipt.first?.receiptPending, false)

        var blocked = try makeFixture()
        blocked.client.failReceipt = true
        let pending = try await HostedInstallationEngine.perform(intent: &blocked.intent, asset: blocked.asset, client: blocked.client,
            identity: blocked.identity, homeDirectory: blocked.home, replacePolicy: .preserveUnmanaged, services: blocked.services, hooks: blocked.hooks)
        XCTAssertTrue(pending.receiptPending)
        let pendingCompiles = blocked.client.compileCount
        let access = LocalInstallationAccess()
        let captured = TrustedSessionIdentity(serviceURL: blocked.identity.serviceURL, accountID: blocked.identity.accountID, deviceID: blocked.identity.deviceID)
        let switched = OperationAuthorization(captured: captured, current: { nil }, access: access)
        do {
            _ = try await InstallationMaintenance.finishPending(identity: blocked.identity, services: blocked.services, client: blocked.client,
                hooks: blocked.hooks, authorization: switched)
            XCTFail("an account change must not confirm the receipt")
        } catch is CancellationError {}
        XCTAssertEqual(blocked.client.compileCount, pendingCompiles)
        XCTAssertEqual(blocked.client.receiptCount, 0)
        let cancelled = OperationAuthorization(captured: nil, current: { nil }, access: LocalInstallationAccess())
        cancelled.cancel()
        do {
            _ = try await InstallationMaintenance.finishPending(identity: blocked.identity, services: blocked.services, client: blocked.client,
                hooks: blocked.hooks, authorization: cancelled)
            XCTFail("cancellation must not confirm the receipt")
        } catch is CancellationError {}
        XCTAssertEqual(blocked.client.receiptCount, 0)
        XCTAssertEqual(blocked.client.compileCount, pendingCompiles)
    }

    func testAdmittedCommitIsRecoveredWithoutCallingAfterCommitOrCompilingAgain() async throws {
        var fixture = try makeFixture()
        let clock = instant
        let commits = CommitCounter()
        fixture.services.installer = ManagedAssetInstaller(stateDirectory: fixture.state, now: { clock }, afterCommit: {
            commits.value += 1
            throw ManagedInstallationError.recoveryRequired
        })
        fixture.intent.homePath = fixture.home.path
        do {
            _ = try await HostedInstallationEngine.perform(intent: &fixture.intent, asset: fixture.asset, client: fixture.client,
                identity: fixture.identity, homeDirectory: fixture.home, replacePolicy: .preserveUnmanaged, services: fixture.services, hooks: fixture.hooks)
            XCTFail("an admitted commit must not look installed")
        } catch ManagedInstallationError.recoveryRequired {}
        XCTAssertEqual(commits.value, 1)
        let compiles = fixture.client.compileCount
        let downloads = fixture.client.desiredStateCalls
        XCTAssertGreaterThan(compiles, 0)
        let store = fixture.services.managedStore
        let pendingRecords = try await store.records()
        let pendingRecovery = try await store.hasPendingRecovery(identity: fixture.identity)
        XCTAssertTrue(pendingRecords.isEmpty)
        XCTAssertTrue(pendingRecovery)
        let ledger = try String(contentsOf: fixture.state.appendingPathComponent("managed-installations.json"), encoding: .utf8)
        XCTAssertTrue(ledger.contains("commitAdmitted"))
        let report = try await InstallationMaintenance.finishPending(identity: fixture.identity, services: fixture.services, client: fixture.client,
            hooks: fixture.hooks, authorization: nil)
        XCTAssertFalse(report.closed)
        XCTAssertEqual(report.items.first?.message, InstallationMaintenance.receiptDeliveredMessage)
        XCTAssertEqual(commits.value, 1)
        XCTAssertEqual(fixture.client.compileCount, compiles)
        XCTAssertEqual(fixture.client.desiredStateCalls, downloads)
        let recovered = try await store.records()
        let stillPending = try await store.hasPendingRecovery(identity: fixture.identity)
        XCTAssertEqual(recovered.count, 1)
        XCTAssertEqual(recovered.first?.identity, fixture.identity)
        XCTAssertFalse(recovered.first?.receiptPending ?? true)
        XCTAssertFalse(stillPending)
    }

    func testPendingRecoveryWithoutHomeOrWorkflowFailsClosed() async throws {
        var missingHome = try await admittedCrash()
        var intents = try await missingHome.services.workflowStore.intents(service: missingHome.identity.serviceURL, accountID: missingHome.identity.accountID, deviceID: missingHome.identity.deviceID)
        XCTAssertEqual(intents.count, 1)
        XCTAssertNotNil(intents[0].homePath)
        intents[0].homePath = nil
        try await missingHome.services.workflowStore.save(intents[0])
        let refused = try await InstallationMaintenance.finishPending(identity: missingHome.identity, services: missingHome.services, client: missingHome.client,
            hooks: missingHome.hooks, authorization: nil)
        XCTAssertTrue(refused.closed)
        XCTAssertEqual(refused.items.last?.errorCode, "RECOVERY_REQUIRED")
        XCTAssertEqual(refused.items.last?.message, "恢复未完成。")
        let refusedRecords = try await missingHome.services.managedStore.records()
        let refusedPending = try await missingHome.services.managedStore.hasPendingRecovery(identity: missingHome.identity)
        XCTAssertTrue(refusedRecords.isEmpty)
        XCTAssertTrue(refusedPending)
        XCTAssertTrue(try String(contentsOf: missingHome.state.appendingPathComponent("managed-installations.json"), encoding: .utf8).contains("commitAdmitted"))

        let missingWorkflow = try await admittedCrash()
        try FileManager.default.removeItem(at: missingWorkflow.state.appendingPathComponent("installation-workflows.json"))
        let closed = try await InstallationMaintenance.finishPending(identity: missingWorkflow.identity, services: missingWorkflow.services, client: missingWorkflow.client,
            hooks: missingWorkflow.hooks, authorization: nil)
        XCTAssertTrue(closed.closed)
        XCTAssertEqual(closed.items.last?.errorCode, "RECOVERY_REQUIRED")
        let closedRecords = try await missingWorkflow.services.managedStore.records()
        let closedPending = try await missingWorkflow.services.managedStore.hasPendingRecovery(identity: missingWorkflow.identity)
        XCTAssertTrue(closedRecords.isEmpty)
        XCTAssertTrue(closedPending)
    }

    func testBackgroundSecondDesiredStateDoesNotPatchPutOrCompile() async throws {
        let otherInstance = "12121212-1212-4121-8121-121212121212"
        let seconds = [
            DesiredScript(bindingEnabled: false, subscriptionEnabled: true, tombstonedAt: nil, localInstanceIDs: [device], generation: "2"),
            DesiredScript(bindingEnabled: true, subscriptionEnabled: false, tombstonedAt: stamp, localInstanceIDs: [device], generation: "3"),
            DesiredScript(bindingEnabled: true, subscriptionEnabled: true, tombstonedAt: nil, localInstanceIDs: [], generation: "4"),
            DesiredScript(bindingEnabled: true, subscriptionEnabled: true, tombstonedAt: nil, localInstanceIDs: [otherInstance], generation: "5"),
        ]
        for second in seconds {
            var fixture = try makeFixture()
            let installed = try await HostedInstallationEngine.perform(intent: &fixture.intent, asset: fixture.asset, client: fixture.client,
                identity: fixture.identity, homeDirectory: fixture.home, replacePolicy: .preserveUnmanaged, services: fixture.services, hooks: fixture.hooks)
            let compiles = fixture.client.compileCount
            let writes = fixture.client.subscriptionWrites
            let patches = fixture.client.patchBindingCount
            let profiles = fixture.client.profileWrites
            let calls = fixture.client.desiredStateCalls
            XCTAssertTrue(fixture.client.createdBinding)
            XCTAssertGreaterThan(compiles, 0)
            fixture.client.enqueue(DesiredScript(bindingEnabled: true, subscriptionEnabled: true, tombstonedAt: nil, localInstanceIDs: [device], generation: "1"))
            fixture.client.enqueue(second)
            fixture.client.head = otherRevision
            fixture.asset = try asset(head: otherRevision)
            let skill = try XCTUnwrap(installed.entityPath) + "/references/note.txt"
            let before = try String(contentsOfFile: skill, encoding: .utf8)
            do {
                _ = try await HostedInstallationEngine.perform(intent: &fixture.intent, asset: fixture.asset, client: fixture.client,
                    identity: fixture.identity, homeDirectory: fixture.home, replacePolicy: .preserveUnmanaged, services: fixture.services,
                    hooks: fixture.hooks, relationPolicy: .background)
                XCTFail("generation \(second.generation) must not update")
            } catch HostedInstallationRejection.disabledRelation {}
            XCTAssertEqual(fixture.client.patchBindingCount, patches, second.generation)
            XCTAssertEqual(fixture.client.subscriptionWrites, writes, second.generation)
            XCTAssertEqual(fixture.client.profileWrites, profiles, second.generation)
            XCTAssertEqual(fixture.client.compileCount, compiles, second.generation)
            XCTAssertEqual(fixture.client.desiredStateCalls, calls + 2, second.generation)
            XCTAssertEqual(try String(contentsOfFile: skill, encoding: .utf8), before)
        }
    }

    private func admittedCrash() async throws -> Fixture {
        var fixture = try makeFixture()
        let clock = instant
        fixture.services.installer = ManagedAssetInstaller(stateDirectory: fixture.state, now: { clock }, afterCommit: {
            throw ManagedInstallationError.recoveryRequired
        })
        fixture.intent.homePath = fixture.home.path
        do {
            _ = try await HostedInstallationEngine.perform(intent: &fixture.intent, asset: fixture.asset, client: fixture.client,
                identity: fixture.identity, homeDirectory: fixture.home, replacePolicy: .preserveUnmanaged, services: fixture.services, hooks: fixture.hooks)
            XCTFail("an admitted commit must not look installed")
        } catch ManagedInstallationError.recoveryRequired {}
        return fixture
    }

    private func makeFixture(payload: Data? = nil) throws -> Fixture {
        let root = temporary()
        let state = root.appendingPathComponent("state")
        let home = root.appendingPathComponent("home")
        let texts = ["SKILL.md": "---\nname: review\ndescription: 中文正式安装\n---\nfirst\n", "references/note.txt": "first"]
        let digest = ContractCanonical.artifactTreeDigestV1(texts.map { ArtifactTreeDigestEntry(path: $0.key, text: $0.value) })
        let envelope = try JSONSerialization.data(withJSONObject: ["layout": "tree", "files": texts])
        let clock = instant
        let client = ScriptedInstallationClient(digest: digest, binding: binding, revision: revision, device: device, asset: assetID, account: account, stamp: stamp, instant: clock)
        let installer = ManagedAssetInstaller(stateDirectory: state, now: { clock })
        let store = ManagedInstallationStore(directory: state)
        let memory = Memory(installer: installer, store: store)
        let services = HostedInstallationServices(stateDirectory: state, installer: installer, managedStore: store,
            workflowStore: InstallationWorkflowStore(directory: state), transport: PayloadTransport(bytes: payload ?? envelope),
            access: { LocalInstallationAccess() }, now: { clock }, makeUUID: { UUID() }, sleep: { _ in }, idempotencyKey: { UUID().uuidString })
        let hooks = HostedInstallationHooks(check: {}, progress: { _, _ in }, refresh: { await memory.refresh() }, isPresent: { memory.present.contains($0) },
            changed: {}, noteStatus: { _, _ in }, reviewLegacy: { _, _ in }, receiptCleared: { _, _ in })
        return Fixture(root: root, state: state, home: home, identity: .init(serviceURL: "https://hub.example", accountID: account, deviceID: device),
            asset: try asset(head: revision), intent: intent(id: UUID().uuidString), client: client, services: services, hooks: hooks)
    }

    private func asset(head: String) throws -> Asset {
        try decode(Asset.self, #"{"id":"\#(assetID)","kind":"skill","slug":"review","title":"Review","description":null,"tags":["review"],"favorite":false,"headRevisionId":"\#(head)","source":null,"createdAt":"\#(stamp)","updatedAt":"\#(stamp)"}"#)
    }

    private func revision(invocation: String, markdown: String) throws -> Revision {
        let bytes = Data(markdown.utf8)
        let fileDigest = HubDigest.sha256Hex(bytes)
        let content: [String: Any] = ["kind": "skill", "description": "中文正式安装",
            "requiredSemantics": ["invocation": invocation, "toolAuthorization": false, "subAgent": false, "dynamicPreprocess": false],
            "optionalExtensions": [], "files": [["relativePath": "SKILL.md", "byteLength": bytes.count, "digest": fileDigest, "mediaType": "text/markdown", "executable": false, "text": markdown]]]
        let object: [String: Any] = ["id": revision, "assetId": assetID, "kind": "skill", "baseRevisionId": NSNull(), "contentDigest": fileDigest,
            "sourceObjectKey": NSNull(), "manifest": [], "content": content, "createdAt": stamp]
        return try decode(Revision.self, object)
    }

    private func intent(id: String) -> InstallationIntent {
        InstallationIntent(id: id, service: "https://hub.example", accountID: account, deviceID: device, assetID: assetID, assetName: "Review",
            slug: "review", product: .claude, projectPath: nil, automaticUpdates: true, pinnedRevisionID: revision, projectID: nil,
            localInstanceID: device, deviceProjectID: nil, mappingGeneration: "0", profileID: UUID().uuidString, bindingID: nil,
            createKey: UUID().uuidString, installationID: nil, subscriptionUncertain: false, pendingReceipt: nil)
    }

    private func temporary() -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hosted-engine-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func mode(_ url: URL) throws -> mode_t {
        var info = stat()
        XCTAssertEqual(lstat(url.path, &info), 0)
        return info.st_mode
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    private func decode<T: Decodable>(_ type: T.Type, _ object: Any) throws -> T {
        try JSONDecoder().decode(T.self, from: try JSONSerialization.data(withJSONObject: object))
    }

    private struct Fixture {
        var root: URL
        var state: URL
        var home: URL
        var identity: ManagedInstallationIdentity
        var asset: Asset
        var intent: InstallationIntent
        var client: ScriptedInstallationClient
        var services: HostedInstallationServices
        var hooks: HostedInstallationHooks
    }
}

private struct DesiredScript {
    var bindingEnabled: Bool
    var subscriptionEnabled: Bool
    var tombstonedAt: String?
    var localInstanceIDs: [String]
    var generation: String
}

private final class CommitCounter: @unchecked Sendable {
    var value = 0
}

@MainActor
private final class Memory {
    let installer: ManagedAssetInstaller
    let store: ManagedInstallationStore
    var present: Set<String> = []
    init(installer: ManagedAssetInstaller, store: ManagedInstallationStore) {
        self.installer = installer
        self.store = store
    }
    func refresh() async {
        let records = (try? await store.records()) ?? []
        var intact: Set<String> = []
        for record in records where await installer.status(record: record) == .intact { intact.insert(record.id) }
        present = intact
    }
}

private struct PayloadTransport: BoundedHTTPTransport {
    let bytes: Data
    func read(_ request: URLRequest, budget: HTTPReadBudget) async throws -> BoundedHTTPResponse {
        .init(data: bytes, response: HTTPURLResponse(url: request.url ?? URL(string: "https://objects.example/verified")!, statusCode: 200, httpVersion: nil, headerFields: nil)!, receivedBytes: bytes.count)
    }
}

@MainActor
private final class ScriptedInstallationClient: HostedInstallationClient {
    let digest: String
    let binding: String
    var revision: String
    var resolvedRevision: String
    var head: String
    let device: String
    let assetID: String
    let account: String
    let stamp: String
    let instant: Date
    var createdBinding = false
    var failReceipt = false
    var compileCount = 0
    var receiptCount = 0
    var uploadCount = 0
    var subscriptionWrites = 0
    var relationsEnabled = true
    var patchBindingCount = 0
    var desiredStateCalls = 0
    var profileWrites = 0
    private var desiredQueue: [DesiredScript] = []
    private var planObject: [String: Any] = [:]

    func enqueue(_ script: DesiredScript) { desiredQueue.append(script) }

    init(digest: String, binding: String, revision: String, device: String, asset: String, account: String, stamp: String, instant: Date) {
        self.digest = digest
        self.binding = binding
        self.revision = revision
        self.resolvedRevision = revision
        self.head = revision
        self.device = device
        self.assetID = asset
        self.account = account
        self.stamp = stamp
        self.instant = instant
    }

    func asset(id: String) async throws -> Asset {
        try decode(Asset.self, #"{"id":"\#(assetID)","kind":"skill","slug":"review","title":"Review","description":null,"tags":[],"favorite":false,"headRevisionId":"\#(head)","source":null,"createdAt":"\#(stamp)","updatedAt":"\#(stamp)"}"#)
    }
    func revision(assetId: String, revisionId: String) async throws -> Revision {
        let markdown = "---\nname: review\ndescription: 中文正式安装\n---\nbody\n"
        let bytes = Data(markdown.utf8)
        let fileDigest = HubDigest.sha256Hex(bytes)
        let content: [String: Any] = ["kind": "skill", "description": "中文正式安装",
            "requiredSemantics": ["invocation": "userOnly", "toolAuthorization": false, "subAgent": false, "dynamicPreprocess": false],
            "optionalExtensions": [], "files": [["relativePath": "SKILL.md", "byteLength": bytes.count, "digest": fileDigest, "mediaType": "text/markdown", "executable": false, "text": markdown]]]
        return try decode(Revision.self, ["id": revisionId, "assetId": assetID, "kind": "skill", "baseRevisionId": NSNull(), "contentDigest": fileDigest,
            "sourceObjectKey": NSNull(), "manifest": [], "content": content, "createdAt": stamp])
    }
    func job(id: String) async throws -> Job { try jobJSON(id) }
    func listProjects(cursor: String?) async throws -> ProjectPage { try decode(ProjectPage.self, ["items": [], "nextCursor": NSNull()]) }
    func createProject(_ request: CreateProjectRequest, idempotencyKey: String?) async throws -> Project { throw HubClientError.invalidRequest("no project") }
    func putDeviceProject(id: String, request: PutDeviceProjectRequest, idempotencyKey: String?) async throws -> DeviceProject { throw HubClientError.invalidRequest("no project") }
    func putAgentProfile(deviceId: String, profileId: String, request: PutAgentProfileRequest, idempotencyKey: String?) async throws -> AgentProfile {
        profileWrites += 1
        return try profileJSON(profileId)
    }
    func createBinding(_ request: BindingCreateRequest, idempotencyKey: String?) async throws -> Binding {
        createdBinding = true
        return try bindingJSON()
    }
    func binding(id: String) async throws -> Binding { try bindingJSON() }
    func patchBinding(id: String, request: PatchBindingRequest, idempotencyKey: String?) async throws -> Binding {
        patchBindingCount += 1
        return try bindingJSON()
    }
    func putSubscription(deviceId: String, bindingId: String, request: SubscriptionBody, idempotencyKey: String?) async throws -> DeviceSubscription {
        subscriptionWrites += 1
        return try subscriptionJSON()
    }
    func listRevisions(assetId: String, query: PageQuery) async throws -> RevisionPage { try decode(RevisionPage.self, ["items": [], "nextCursor": NSNull()]) }
    func createUpload(_ request: CreateUploadRequest, idempotencyKey: String?) async throws -> CreateUploadResponse { uploadCount += 1; throw HubClientError.invalidRequest("upload") }
    func uploadSession(id: String) async throws -> UploadSession { throw HubClientError.invalidRequest("upload") }
    func finalizeUpload(id: String, idempotencyKey: String?) async throws -> Job { throw HubClientError.invalidRequest("upload") }
    func putUploadBytes(_ body: Data, to urlString: String) async throws { uploadCount += 1 }
    func compileRevision(assetId: String, revisionId: String, idempotencyKey: String?) async throws -> Job {
        compileCount += 1
        return try jobJSON("12121212-1212-4121-8121-121212121212")
    }
    func createDeploymentPlan(_ request: CreateDeploymentPlanBody, idempotencyKey: String?) async throws -> DeploymentPlan {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("tests/fixtures/contract/deployment-plan.json"))
        var object = (try JSONSerialization.jsonObject(with: data) as! [String: Any])["value"] as! [String: Any]
        object["expiresAt"] = ISO8601DateFormatter().string(from: instant.addingTimeInterval(600))
        object["deviceId"] = device
        object["localInstanceId"] = request.localInstanceId
        object["targetGroupId"] = request.targetGroupId
        object["localMappingGeneration"] = request.localMappingGeneration
        object["rootIdentityDigest"] = request.rootIdentityDigest
        var owners = object["ownerSet"] as! [[String: Any]]
        owners = [owners[0]]
        owners[0]["ownerId"] = binding
        owners[0]["resolvedRevisionId"] = resolvedRevision
        object["ownerSet"] = owners
        let decodedOwners = try JSONDecoder().decode([OwnerSetMember].self, from: JSONSerialization.data(withJSONObject: owners))
        object["ownerSetDigest"] = OwnerSetCanonical.hex(decodedOwners.map {
            .init(ownerId: $0.ownerId.raw, generation: $0.generation.raw, resolvedRevisionId: $0.resolvedRevisionId.raw, digest: $0.digest.raw, semantics: $0.semantics)
        })
        var operation = (object["operations"] as! [[String: Any]])[0]
        operation["kind"] = "replaceManagedDirectory"
        operation["logicalPath"] = ["root": request.logicalPath.root, "relativePath": request.logicalPath.relativePath]
        operation["expectedExistingState"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request.expectedExistingState))
        operation["outputDigest"] = digest
        operation["ownerIds"] = [binding]
        operation["artifactId"] = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
        operation["adapterDigest"] = String(repeating: "d", count: 64)
        object["operations"] = [operation]
        var generations = object["generations"] as! [String: Any]
        generations["bindings"] = [["id": binding, "generation": "3"]]
        object["generations"] = generations
        planObject = object
        return try JSONDecoder().decode(DeploymentPlan.self, from: JSONSerialization.data(withJSONObject: object))
    }
    func beginDeployment(planId: String, request: BeginDeploymentBody, idempotencyKey: String?) async throws -> BeginDeploymentResponse {
        var body = planObject
        let response: [String: Any] = ["attemptId": "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee", "planId": body["id"] as? String ?? planId,
            "acceptedGenerationSnapshot": body["generations"] as Any, "startBefore": ISO8601DateFormatter().string(from: instant.addingTimeInterval(600)), "phase": "accepted"]
        return try decode(BeginDeploymentResponse.self, response)
    }
    func artifactDownloadTicket(artifactId: String) async throws -> ArtifactDownloadTicket {
        try decode(ArtifactDownloadTicket.self, ["artifactId": artifactId, "revisionId": revision, "url": "https://objects.example/verified", "digest": digest,
            "expiresAt": ISO8601DateFormatter().string(from: instant.addingTimeInterval(600))])
    }
    func installationReadiness() async throws -> InstallationReadiness {
        try decode(InstallationReadiness.self, ["protocolVersion": 1, "adapterVersion": "2026-11-22", "exactRevisionCompile": true, "nativeSkillEntry": "native-skill-directory",
            "nativeSkillTargets": [["product": "claude", "scope": "user", "logicalRoot": "claudeUserSkills", "deploymentEnabled": true, "profileVersion": "fixture"]]])
    }
    func submitDeploymentReceipt(planId: String, request: SubmitDeploymentReceiptBody, idempotencyKey: String?) async throws -> DeploymentReceipt {
        if failReceipt { throw HubClientError.transport("receipt offline") }
        receiptCount += 1
        return try decode(DeploymentReceipt.self, ["id": request.id, "planId": planId, "operationId": request.operationId, "attemptId": request.attemptId,
            "phase": "filesApplied", "groupId": request.groupId, "ownerSetDigest": request.ownerSetDigest, "outputDigest": request.outputDigest ?? digest,
            "fileHashes": [], "managementState": "bound", "discoveryState": "expectedVisible", "discoverySource": "native-skill-directory",
            "runtimeState": "notVerified", "error": NSNull(), "appliedAt": stamp, "ownershipBaseline": NSNull(), "transactionPreimage": NSNull()])
    }
    func desiredState(deviceId: String) async throws -> DesiredState {
        desiredStateCalls += 1
        if !desiredQueue.isEmpty { return try scriptedState(desiredQueue.removeFirst()) }
        var bindings: [Any] = []
        var subscriptions: [Any] = []
        if createdBinding {
            bindings = [try JSONSerialization.jsonObject(with: JSONEncoder().encode(bindingJSON()))]
            subscriptions = [try JSONSerialization.jsonObject(with: JSONEncoder().encode(subscriptionJSON()))]
        }
        return try decode(DesiredState.self, ["deviceId": device, "cursor": "1", "generatedAt": stamp, "bindings": bindings, "subscriptions": subscriptions,
            "deviceProjects": [], "agentProfiles": [try JSONSerialization.jsonObject(with: JSONEncoder().encode(profileJSON("99999999-9999-4999-8999-999999999999")))], "artifacts": []])
    }

    private func scriptedState(_ script: DesiredScript) throws -> DesiredState {
        let instances = script.localInstanceIDs.map { "\"\($0)\"" }.joined(separator: ",")
        let tombstone = script.tombstonedAt.map { "\"\($0)\"" } ?? "null"
        let bindingJSON = #"{"id":"\#(binding)","assetId":"\#(assetID)","scope":"user","projectId":null,"targets":[{"product":"claude","surface":"user","nativeEntry":"native-skill-directory"}],"revisionSelector":{"kind":"followLatest","revisionId":null},"enabled":\#(script.bindingEnabled),"generation":"\#(script.generation)","requiredSemantics":null,"createdAt":"\#(stamp)","updatedAt":"\#(stamp)"}"#
        let subscriptionJSON = #"{"id":"88888888-8888-4888-8888-888888888888","deviceId":"\#(device)","bindingId":"\#(binding)","localInstanceIds":[\#(instances)],"enabled":\#(script.subscriptionEnabled),"generation":"\#(script.generation)","tombstonedAt":\#(tombstone),"updatedAt":"\#(stamp)"}"#
        return try decode(DesiredState.self, ["deviceId": device, "cursor": script.generation, "generatedAt": stamp,
            "bindings": [try JSONSerialization.jsonObject(with: Data(bindingJSON.utf8))],
            "subscriptions": [try JSONSerialization.jsonObject(with: Data(subscriptionJSON.utf8))],
            "deviceProjects": [],
            "agentProfiles": [try JSONSerialization.jsonObject(with: JSONEncoder().encode(profileJSON("99999999-9999-4999-8999-999999999999")))],
            "artifacts": []])
    }

    private func bindingJSON() throws -> Binding {
        try decode(Binding.self, ["id": binding, "assetId": assetID, "scope": "user", "projectId": NSNull(),
            "targets": [["product": "claude", "surface": "user", "nativeEntry": "native-skill-directory"]],
            "revisionSelector": ["kind": "followLatest", "revisionId": NSNull()], "enabled": relationsEnabled, "generation": "1", "requiredSemantics": NSNull(),
            "createdAt": stamp, "updatedAt": stamp])
    }
    private func subscriptionJSON() throws -> DeviceSubscription {
        try decode(DeviceSubscription.self, ["id": "88888888-8888-4888-8888-888888888888", "deviceId": device, "bindingId": binding, "localInstanceIds": [device],
            "enabled": relationsEnabled, "generation": "1", "tombstonedAt": NSNull(), "updatedAt": stamp])
    }
    private func profileJSON(_ id: String) throws -> AgentProfile {
        try decode(AgentProfile.self, ["id": id, "deviceId": device, "product": "claude", "surface": "cli", "version": "unknown", "adapterVersion": "2026-11-22",
            "generation": "1", "support": "native", "evidence": [], "runtimeVerified": false, "capabilitiesDigest": NSNull(), "createdAt": stamp, "updatedAt": stamp])
    }
    private func jobJSON(_ id: String) throws -> Job {
        try decode(Job.self, ["id": id, "userId": account, "type": "compile", "status": "succeeded", "payload": [:], "attempts": 1, "runAt": stamp,
            "leaseId": NSNull(), "lastError": NSNull(), "createdAt": stamp, "updatedAt": stamp])
    }
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T { try JSONDecoder().decode(T.self, from: Data(json.utf8)) }
    private func decode<T: Decodable>(_ type: T.Type, _ object: Any) throws -> T {
        try JSONDecoder().decode(T.self, from: try JSONSerialization.data(withJSONObject: object))
    }
}
