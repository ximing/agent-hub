import FileBackend
import Foundation
import XCTest
@testable import AgentHubCore

final class ExternalUpdateSafetyTests: XCTestCase {
    func testCancelDuringFetchDoesNotApplyRememberOrEnqueue() async throws {
        let installed = try await installed()
        let counts = UpdateCounts()
        let access = LocalInstallationAccess()
        let authorization = OperationAuthorization(captured: nil, current: { nil }, access: access)
        let outcome = await update(installed.record, trusted: nil, authorization: authorization, counts: counts) {
            counts.fetches += 1
            authorization.cancel()
            return "package"
        }
        XCTAssertEqual(counts.fetches, 1)
        XCTAssertEqual(counts.digests, 0)
        XCTAssertEqual(counts.applies, 0)
        XCTAssertEqual(counts.remembers, 0)
        XCTAssertEqual(counts.enqueues, 0)
        XCTAssertEqual(outcome.outcome, "failed")
        XCTAssertEqual(outcome.errorCode, "CANCELLED")
        XCTAssertEqual(outcome.message, "已取消，未写入。")
        XCTAssertEqual(try String(contentsOf: installed.skill, encoding: .utf8), installed.before)
    }

    func testCancelInsideAuthorizationQueryDoesNotWrite() async throws {
        let trusted = sessionIdentity()
        let cancel = SyncCancellation()
        let access = LocalInstallationAccess()
        access.observeCancellation { cancel.isCancelled() }
        try await assertQueryRefusesWrite(trusted: trusted, access: access, isCancelled: { cancel.isCancelled() }) {
            cancel.cancel()
            return trusted
        }
    }

    func testTaskCancelInsideAuthorizationQueryDoesNotWrite() async throws {
        let trusted = sessionIdentity()
        try await assertQueryRefusesWrite(trusted: trusted, access: LocalInstallationAccess()) {
            withUnsafeCurrentTask { $0?.cancel() }
            return trusted
        }
    }

    func testAccessLossInsideAuthorizationQueryDoesNotWrite() async throws {
        let trusted = sessionIdentity()
        let access = LocalInstallationAccess()
        try await assertQueryRefusesWrite(trusted: trusted, access: access) {
            access.invalidate()
            return trusted
        }
    }

    func testIdentityChangeInsideAuthorizationQueryDoesNotWrite() async throws {
        let trusted = sessionIdentity()
        let other = TrustedSessionIdentity(serviceURL: "https://other.test", accountID: "44444444-4444-4444-8444-444444444444", deviceID: "55555555-5555-4555-8555-555555555555")
        try await assertQueryRefusesWrite(trusted: trusted, access: LocalInstallationAccess()) { other }
    }

    func testCancelInsideLedgerQueryDoesNotPrune() async throws {
        let installed = try await installed()
        let store = LocalExternalSkillCheckoutStore(home: installed.home)
        let files = installed.package.files.map { LocalExternalSkillCheckoutFile(relativePath: $0.relativePath, data: $0.data, executable: $0.executable) }
        XCTAssertNil(ExternalCheckoutSync.remember(store: store, pluginID: "example-skills", externalID: "external-1", slug: installed.package.suggestedSlug, files: files))
        let visible = installed.home.appendingPathComponent(".agent-hub/external/example-skills/sample-skill/SKILL.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: visible.path))
        let orphan = Data("---\nname: other-skill\ndescription: upstream\n---\nBody.\n".utf8)
        let orphanFiles = [LocalExternalSkillCheckoutFile(relativePath: "SKILL.md", data: orphan, executable: false)]
        XCTAssertNil(ExternalCheckoutSync.remember(store: store, pluginID: "example-skills", externalID: "orphan", slug: "other-skill", files: orphanFiles))
        let orphanURL = installed.home.appendingPathComponent(".agent-hub/external/example-skills/other-skill/SKILL.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphanURL.path))
        let cancel = SyncCancellation()
        let report = await ExternalCheckoutSync.coordinatedPrune(installationDirectory: installed.state, store: store,
            shouldContinue: { !cancel.isCancelled() }, afterRead: { cancel.cancel() })
        XCTAssertEqual(report.removed, [])
        XCTAssertFalse(report.ledgerUnavailable)
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphanURL.path))
        XCTAssertNotNil(store.record(pluginID: "example-skills", externalID: "orphan"))
        let removed = await ExternalCheckoutSync.coordinatedPrune(installationDirectory: installed.state, store: store)
        XCTAssertEqual(removed.removed, ["example-skills\norphan"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: visible.path))
    }

    /// The only query before this delete cancels and still returns true. The synchronous gate keeps the file.
    func testCancelInsideRemoveQueryDoesNotDelete() async throws {
        let installed = try await installed()
        let store = LocalExternalSkillCheckoutStore(home: installed.home)
        let orphan = try rememberOrphan(store: store, home: installed.home, externalID: "orphan", slug: "other-skill")
        let cancel = SyncCancellation()
        let report = await ExternalCheckoutSync.coordinatedRemoveIfUnused(installationDirectory: installed.state, store: store,
            pluginID: "example-skills", externalID: "orphan", shouldContinue: {
                cancel.cancel()
                return true
            }, writeGate: { !cancel.isCancelled() })
        XCTAssertTrue(cancel.isCancelled())
        XCTAssertEqual(report.removed, [])
        XCTAssertFalse(report.ledgerUnavailable)
        XCTAssertEqual(try Data(contentsOf: orphan.url), orphan.bytes)
        XCTAssertNotNil(store.record(pluginID: "example-skills", externalID: "orphan"))
    }

    /// Post-read query. Cancelling inside it and returning true must not reach a delete.
    func testCancelInsideThePostReadQueryDoesNotPrune() async throws {
        let installed = try await installed()
        let store = LocalExternalSkillCheckoutStore(home: installed.home)
        let orphan = try rememberOrphan(store: store, home: installed.home, externalID: "orphan", slug: "other-skill")
        let cancel = SyncCancellation()
        let report = await ExternalCheckoutSync.coordinatedPrune(installationDirectory: installed.state, store: store, shouldContinue: {
            cancel.cancel()
            return true
        }, writeGate: { !cancel.isCancelled() })
        XCTAssertEqual(report.removed, [])
        XCTAssertEqual(try Data(contentsOf: orphan.url), orphan.bytes)
    }

    /// The query after the post-read checkpoint. Later queries keep returning true, so an extra sample would delete.
    func testCancelInsideThePreDeleteQueryDoesNotPrune() async throws {
        let installed = try await installed()
        let store = LocalExternalSkillCheckoutStore(home: installed.home)
        let orphan = try rememberOrphan(store: store, home: installed.home, externalID: "orphan", slug: "other-skill")
        let cancel = SyncCancellation()
        let passed = FlagBox(false)
        let report = await ExternalCheckoutSync.coordinatedPrune(installationDirectory: installed.state, store: store, shouldContinue: {
            if passed.value {
                cancel.cancel()
                return true
            }
            passed.value = true
            return true
        }, writeGate: { !cancel.isCancelled() })
        XCTAssertTrue(cancel.isCancelled())
        XCTAssertEqual(report.removed, [])
        XCTAssertEqual(try Data(contentsOf: orphan.url), orphan.bytes)
        XCTAssertNotNil(store.record(pluginID: "example-skills", externalID: "orphan"))
    }

    /// The first unreferenced checkout is deleted. The next query cancels, returns true, and the second file stays.
    func testCancelInsideTheNextDeleteQueryKeepsTheRemainingCheckout() async throws {
        let installed = try await installed()
        let store = LocalExternalSkillCheckoutStore(home: installed.home)
        let first = try rememberOrphan(store: store, home: installed.home, externalID: "a-orphan", slug: "alpha-skill")
        let second = try rememberOrphan(store: store, home: installed.home, externalID: "b-orphan", slug: "beta-skill")
        let cancel = SyncCancellation()
        let report = await ExternalCheckoutSync.coordinatedPrune(installationDirectory: installed.state, store: store, shouldContinue: {
            if !FileManager.default.fileExists(atPath: first.url.path) {
                cancel.cancel()
                return true
            }
            return true
        }, writeGate: { !cancel.isCancelled() })
        XCTAssertEqual(report.removed, ["example-skills\na-orphan"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.url.path))
        XCTAssertEqual(try Data(contentsOf: second.url), second.bytes)
        XCTAssertNotNil(store.record(pluginID: "example-skills", externalID: "b-orphan"))
    }

    func testSyncForwardsTheGateIntoPrune() async throws {
        let installed = try await installed()
        let store = LocalExternalSkillCheckoutStore(home: installed.home)
        let orphan = try rememberOrphan(store: store, home: installed.home, externalID: "orphan", slug: "other-skill")
        let cancel = SyncCancellation()
        let passed = FlagBox(false)
        let plugin = registration(capabilities: ["search", "fetch"])
        let report = await ExternalCheckoutSync.sync(records: [], listIsComplete: true, mayManage: { _ in true },
            registration: { _ in plugin }, checkUpdates: { _, _ in [] },
            fetch: { _, _, _, _ in throw CancellationError() },
            store: store, stillReferenced: { _, _ in false }, installationDirectory: installed.state, shouldContinue: {
                if passed.value {
                    cancel.cancel()
                    return true
                }
                passed.value = true
                return true
            }, writeGate: { !cancel.isCancelled() })
        XCTAssertTrue(cancel.isCancelled())
        XCTAssertEqual(report.removed, [])
        XCTAssertEqual(try Data(contentsOf: orphan.url), orphan.bytes)
    }

    func testCancelInsideThePostFetchQueryDoesNotRemember() async throws {
        let installed = try await installed()
        let store = LocalExternalSkillCheckoutStore(home: installed.home)
        let cancel = SyncCancellation()
        let fetched = FlagBox(false)
        let plugin = registration(capabilities: ["search", "fetch"])
        let files = [LocalExternalSkillCheckoutFile(relativePath: "SKILL.md", data: Data("body".utf8), executable: false)]
        let report = await ExternalCheckoutSync.sync(records: [installed.record], listIsComplete: true, mayManage: { _ in true },
            registration: { _ in plugin }, checkUpdates: { _, _ in [] },
            fetch: { _, _, _, _ in
                fetched.value = true
                return ExternalCheckoutPayload(digest: "digest-new", slug: "sample-skill", files: files)
            },
            store: store, stillReferenced: { _, _ in true }, shouldContinue: {
                if fetched.value {
                    cancel.cancel()
                    return true
                }
                return true
            }, writeGate: { !cancel.isCancelled() })
        XCTAssertTrue(fetched.value)
        XCTAssertTrue(cancel.isCancelled())
        XCTAssertEqual(report.items.map(\.status), ["stopped"])
        XCTAssertNil(store.record(pluginID: "example-skills", externalID: "external-1"))
    }

    func testTaskCancelInsideContinueQueryDoesNotPrune() async throws {
        let installed = try await installed()
        let store = LocalExternalSkillCheckoutStore(home: installed.home)
        let orphan = Data("---\nname: other-skill\ndescription: upstream\n---\nBody.\n".utf8)
        XCTAssertNil(ExternalCheckoutSync.remember(store: store, pluginID: "example-skills", externalID: "orphan", slug: "other-skill",
            files: [LocalExternalSkillCheckoutFile(relativePath: "SKILL.md", data: orphan, executable: false)]))
        let orphanURL = installed.home.appendingPathComponent(".agent-hub/external/example-skills/other-skill/SKILL.md")
        let report = await ExternalCheckoutSync.coordinatedPrune(installationDirectory: installed.state, store: store, shouldContinue: {
            withUnsafeCurrentTask { $0?.cancel() }
            return true
        })
        XCTAssertEqual(report.removed, [])
        XCTAssertEqual(try Data(contentsOf: orphanURL), orphan)
        XCTAssertNotNil(store.record(pluginID: "example-skills", externalID: "orphan"))
    }

    func testAccountSwitchDuringFetchDoesNotApply() async throws {
        let installed = try await installed()
        let trusted = TrustedSessionIdentity(serviceURL: "https://example.test", accountID: "11111111-1111-4111-8111-111111111111", deviceID: "33333333-3333-4333-8333-333333333333")
        let box = IdentityBox(trusted)
        let access = LocalInstallationAccess()
        let authorization = OperationAuthorization(captured: trusted, current: { box.value }, access: access)
        let counts = UpdateCounts()
        let outcome = await update(installed.record, trusted: trusted, authorization: authorization, counts: counts) {
            counts.fetches += 1
            box.value = TrustedSessionIdentity(serviceURL: "https://other.test", accountID: "44444444-4444-4444-8444-444444444444", deviceID: "55555555-5555-4555-8555-555555555555")
            return "package"
        }
        XCTAssertEqual(counts.fetches, 1)
        XCTAssertEqual(counts.applies, 0)
        XCTAssertEqual(counts.enqueues, 0)
        XCTAssertEqual(outcome.errorCode, "CANCELLED")
        XCTAssertEqual(try String(contentsOf: installed.skill, encoding: .utf8), installed.before)
    }

    func testStillAllowedFalseDuringFetchDoesNotApply() async throws {
        let installed = try await installed()
        let gate = FlagBox(true)
        let counts = UpdateCounts()
        let outcome = await update(installed.record, trusted: nil, authorization: nil, counts: counts, stillAllowed: { gate.value }) {
            counts.fetches += 1
            gate.value = false
            return "package"
        }
        XCTAssertEqual(counts.fetches, 1)
        XCTAssertEqual(counts.applies, 0)
        XCTAssertEqual(counts.remembers, 0)
        XCTAssertEqual(outcome.errorCode, "CANCELLED")
    }

    func testCancelInsideTheFirstStillAllowedDoesNotRead() async throws {
        let outcome = try await cancelDuringUpdate(when: { _ in true })
        XCTAssertEqual(outcome.counts.intacts, 0)
        XCTAssertEqual(outcome.counts.fetches, 0)
        XCTAssertEqual(outcome.counts.applies, 0)
        XCTAssertEqual(outcome.counts.enqueues, 0)
        XCTAssertEqual(outcome.result.errorCode, "CANCELLED")
    }

    func testCancelInsideThePreCheckStillAllowedDoesNotCheck() async throws {
        let outcome = try await cancelDuringUpdate(when: { $0.intacts > 0 && $0.checks == 0 })
        XCTAssertGreaterThan(outcome.counts.intacts, 0)
        XCTAssertEqual(outcome.counts.checks, 0)
        XCTAssertEqual(outcome.counts.fetches, 0)
        XCTAssertEqual(outcome.counts.applies, 0)
    }

    func testCancelInsideThePreFetchStillAllowedDoesNotFetch() async throws {
        let outcome = try await cancelDuringUpdate(when: { $0.checks > 0 && $0.fetches == 0 })
        XCTAssertGreaterThan(outcome.counts.checks, 0)
        XCTAssertEqual(outcome.counts.fetches, 0)
        XCTAssertEqual(outcome.counts.applies, 0)
        XCTAssertEqual(outcome.counts.enqueues, 0)
    }

    func testCancelInsideThePreApplyStillAllowedDoesNotApply() async throws {
        let outcome = try await cancelDuringUpdate(when: { $0.fetches > 0 && $0.applies == 0 })
        XCTAssertGreaterThan(outcome.counts.fetches, 0)
        XCTAssertEqual(outcome.counts.applies, 0)
        XCTAssertEqual(outcome.counts.remembers, 0)
        XCTAssertEqual(outcome.counts.enqueues, 0)
        XCTAssertEqual(outcome.result.errorCode, "CANCELLED")
        XCTAssertEqual(outcome.body, outcome.before)
    }

    func testExternalCancelInsideThePreApplyStillAllowedDoesNotApply() async throws {
        let outcome = try await cancelDuringUpdate(when: { $0.fetches > 0 && $0.applies == 0 }, signal: .externalFlag)
        XCTAssertGreaterThan(outcome.counts.fetches, 0)
        XCTAssertEqual(outcome.counts.applies, 0)
        XCTAssertEqual(outcome.body, outcome.before)
    }

    func testAccessLossInsideThePreApplyStillAllowedDoesNotApply() async throws {
        let outcome = try await cancelDuringUpdate(when: { $0.fetches > 0 && $0.applies == 0 }, signal: .access)
        XCTAssertGreaterThan(outcome.counts.fetches, 0)
        XCTAssertEqual(outcome.counts.applies, 0)
        XCTAssertEqual(outcome.body, outcome.before)
    }

    func testTaskCancelInsideThePreApplyStillAllowedDoesNotApply() async throws {
        let outcome = try await cancelDuringUpdate(when: { $0.fetches > 0 && $0.applies == 0 }, signal: .task)
        XCTAssertGreaterThan(outcome.counts.fetches, 0)
        XCTAssertEqual(outcome.counts.applies, 0)
        XCTAssertEqual(outcome.body, outcome.before)
    }

    func testCancelInsideThePreRememberStillAllowedDoesNotRemember() async throws {
        let outcome = try await cancelDuringUpdate(when: { $0.applies > 0 && $0.remembers == 0 })
        XCTAssertEqual(outcome.counts.applies, 1)
        XCTAssertEqual(outcome.counts.remembers, 0)
        XCTAssertEqual(outcome.counts.enqueues, 0)
        XCTAssertEqual(outcome.result.errorCode, "CANCELLED")
    }

    func testCancelInsideThePreEnqueueStillAllowedDoesNotEnqueue() async throws {
        let outcome = try await cancelDuringUpdate(when: { $0.remembers > 0 })
        XCTAssertEqual(outcome.counts.remembers, 1)
        XCTAssertEqual(outcome.counts.enqueues, 0)
        XCTAssertEqual(outcome.result.outcome, "updated")
    }

    func testForeignRecordWithNoSessionDoesNotFetch() async throws {
        let installed = try await installed(identity: ManagedInstallationIdentity(serviceURL: "https://example.test/", accountID: "11111111-1111-4111-8111-111111111111", deviceID: "33333333-3333-4333-8333-333333333333"))
        let counts = UpdateCounts()
        let outcome = await update(installed.record, trusted: nil, authorization: nil, counts: counts) {
            counts.fetches += 1
            return "package"
        }
        XCTAssertEqual(counts.fetches, 0)
        XCTAssertEqual(counts.applies, 0)
        XCTAssertEqual(outcome.outcome, "skipped")
        XCTAssertEqual(outcome.message, "安装记录不属于当前服务、账户或这台 Mac。")
    }

    func testForeignAccountDoesNotFetch() async throws {
        let outcome = try await foreignSessionDoesNotFetch(accountID: "22222222-2222-4222-8222-222222222222", deviceID: "33333333-3333-4333-8333-333333333333")
        XCTAssertEqual(outcome.fetches, 0)
        XCTAssertEqual(outcome.applies, 0)
        XCTAssertEqual(outcome.result.outcome, "skipped")
    }

    func testForeignDeviceDoesNotFetch() async throws {
        let outcome = try await foreignSessionDoesNotFetch(accountID: "11111111-1111-4111-8111-111111111111", deviceID: "44444444-4444-4444-8444-444444444444")
        XCTAssertEqual(outcome.fetches, 0)
        XCTAssertEqual(outcome.applies, 0)
        XCTAssertEqual(outcome.result.outcome, "skipped")
    }

    func testPinnedAndDamagedRecordsDoNotFetch() async throws {
        let pinned = try await installed(automaticUpdates: false)
        let pinnedCounts = UpdateCounts()
        let held = await update(pinned.record, trusted: nil, authorization: nil, counts: pinnedCounts) {
            pinnedCounts.fetches += 1
            return "package"
        }
        XCTAssertEqual(pinnedCounts.fetches, 0)
        XCTAssertEqual(held.outcome, "skipped")
        XCTAssertEqual(held.message, "已固定当前版本，未覆盖。")

        let damaged = try await installed()
        let damagedCounts = UpdateCounts()
        let conflict = await update(damaged.record, trusted: nil, authorization: nil, counts: damagedCounts, intact: false) {
            damagedCounts.fetches += 1
            return "package"
        }
        XCTAssertEqual(damagedCounts.fetches, 0)
        XCTAssertEqual(conflict.outcome, "failed")
        XCTAssertEqual(conflict.errorCode, "EXTERNAL_WRITE_CONFLICT")
        XCTAssertEqual(conflict.message, "本机有修改，未覆盖。")
        XCTAssertEqual(try String(contentsOf: damaged.skill, encoding: .utf8), damaged.before)
    }

    func testSuccessfulUpdateEnqueuesOnlyAfterTheWrite() async throws {
        let installed = try await installed()
        let counts = UpdateCounts()
        let outcome = await update(installed.record, trusted: nil, authorization: nil, counts: counts) {
            counts.fetches += 1
            XCTAssertEqual(counts.applies, 0)
            XCTAssertEqual(counts.enqueues, 0)
            return "package"
        }
        XCTAssertEqual(outcome.outcome, "updated")
        XCTAssertEqual(outcome.message, "已更新")
        XCTAssertEqual(counts.fetches, 1)
        XCTAssertEqual(counts.applies, 1)
        XCTAssertEqual(counts.remembers, 1)
        XCTAssertEqual(counts.enqueues, 1)
    }

    func testMissingLedgerIsEmptyAndCorruptLedgerThrows() async throws {
        let root = try temporary()
        let directory = root.appendingPathComponent("state")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = ManagedInstallationStore(directory: directory)
        let empty = try await store.recordsForPrune()
        XCTAssertEqual(empty, [])
        try Data("{".utf8).write(to: directory.appendingPathComponent("managed-installations.json"))
        do {
            _ = try await store.recordsForPrune()
            XCTFail("corrupt ledger must not look empty")
        } catch ManagedInstallationError.corruptState {}
    }

    func testPruneUsesTheLiveLedgerAndFailsClosed() async throws {
        let installed = try await installed()
        let store = LocalExternalSkillCheckoutStore(home: installed.home)
        let files = installed.package.files.map { LocalExternalSkillCheckoutFile(relativePath: $0.relativePath, data: $0.data, executable: $0.executable) }
        XCTAssertNil(ExternalCheckoutSync.remember(store: store, pluginID: "example-skills", externalID: "external-1", slug: installed.package.suggestedSlug, files: files))
        let visible = installed.home.appendingPathComponent(".agent-hub/external/example-skills/sample-skill/SKILL.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: visible.path))

        let unavailable = await sync(records: [], store: store, current: { .unavailable })
        XCTAssertTrue(unavailable.ledgerUnavailable)
        XCTAssertEqual(unavailable.removed, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: visible.path))

        let cancelled = await sync(records: [], store: store, current: { .ready([]) }, shouldContinue: { false })
        XCTAssertFalse(cancelled.ledgerUnavailable)
        XCTAssertEqual(cancelled.removed, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: visible.path))

        let concurrent = await sync(records: [], store: store, current: { .ready([installed.record]) })
        XCTAssertEqual(concurrent.removed, [])
        XCTAssertFalse(concurrent.ledgerUnavailable)
        XCTAssertTrue(FileManager.default.fileExists(atPath: visible.path))

        let incomplete = await sync(records: [installed.record], store: store, current: { .incomplete })
        XCTAssertEqual(incomplete.removed, [])
        XCTAssertFalse(incomplete.ledgerUnavailable)
        XCTAssertTrue(FileManager.default.fileExists(atPath: visible.path))

        let pruned = await sync(records: [installed.record], store: store, current: { .ready([]) })
        XCTAssertEqual(pruned.removed, ["example-skills\nexternal-1"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: visible.path))
    }

    func testDirectoryPruneIgnoresAStaleEmptyRecordList() async throws {
        let installed = try await installed()
        let store = LocalExternalSkillCheckoutStore(home: installed.home)
        let files = installed.package.files.map { LocalExternalSkillCheckoutFile(relativePath: $0.relativePath, data: $0.data, executable: $0.executable) }
        XCTAssertNil(ExternalCheckoutSync.remember(store: store, pluginID: "example-skills", externalID: "external-1", slug: installed.package.suggestedSlug, files: files))
        let visible = installed.home.appendingPathComponent(".agent-hub/external/example-skills/sample-skill/SKILL.md")
        let plugin = registration(capabilities: ["search", "fetch"])
        let report = await ExternalCheckoutSync.sync(records: [], listIsComplete: true, mayManage: { _ in true },
            registration: { _ in plugin }, checkUpdates: { _, _ in [] },
            fetch: { _, _, _, _ in throw CancellationError() },
            store: store, stillReferenced: { _, _ in false }, installationDirectory: installed.state)
        XCTAssertEqual(report.removed, [])
        XCTAssertFalse(report.ledgerUnavailable)
        XCTAssertTrue(FileManager.default.fileExists(atPath: visible.path))
        XCTAssertNotNil(store.record(pluginID: "example-skills", externalID: "external-1"))
    }

    private enum CancelSignal {
        case authorization
        case externalFlag
        case access
        case task
    }

    private struct CancelledUpdate {
        var counts: UpdateCounts
        var result: ExternalSkillUpdateOutcome
        var body: String
        var before: String
    }

    /// `when` is true only at the authorization await under test. The query still returns true.
    private func cancelDuringUpdate(when: @escaping (UpdateCounts) -> Bool, signal: CancelSignal = .authorization) async throws -> CancelledUpdate {
        let installed = try await installed()
        let counts = UpdateCounts()
        let cancel = SyncCancellation()
        let access = LocalInstallationAccess()
        let authorization = OperationAuthorization(captured: nil, current: { nil }, access: access, isCancelled: { cancel.isCancelled() })
        let outcome = await update(installed.record, trusted: nil, authorization: authorization, counts: counts, stillAllowed: {
            guard when(counts) else { return true }
            switch signal {
            case .authorization: authorization.cancel()
            case .externalFlag: cancel.cancel()
            case .access: access.invalidate()
            case .task: withUnsafeCurrentTask { $0?.cancel() }
            }
            return true
        }) {
            counts.fetches += 1
            return "package"
        }
        let body = try String(contentsOf: installed.skill, encoding: .utf8)
        return CancelledUpdate(counts: counts, result: outcome, body: body, before: installed.before)
    }

    private func rememberOrphan(store: LocalExternalSkillCheckoutStore, home: URL, externalID: String, slug: String) throws -> (url: URL, bytes: Data) {
        let bytes = Data("---\nname: \(slug)\ndescription: upstream\n---\nBody.\n".utf8)
        XCTAssertNil(ExternalCheckoutSync.remember(store: store, pluginID: "example-skills", externalID: externalID, slug: slug,
            files: [LocalExternalSkillCheckoutFile(relativePath: "SKILL.md", data: bytes, executable: false)]))
        let url = home.appendingPathComponent(".agent-hub/external/example-skills/\(slug)/SKILL.md")
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        return (url, bytes)
    }

    private func sessionIdentity() -> TrustedSessionIdentity {
        TrustedSessionIdentity(serviceURL: "https://example.test", accountID: "11111111-1111-4111-8111-111111111111", deviceID: "33333333-3333-4333-8333-333333333333")
    }

    /// The refusal happens inside `current()`, after the pre-check and before any fetch or apply.
    private func assertQueryRefusesWrite(trusted: TrustedSessionIdentity, access: LocalInstallationAccess,
                                         isCancelled: @escaping @Sendable () -> Bool = { false },
                                         current: @escaping @Sendable () async -> TrustedSessionIdentity?) async throws -> (ExternalSkillUpdateOutcome, UpdateCounts, String) {
        let identity = ManagedInstallationIdentity(serviceURL: trusted.serviceURL, accountID: trusted.accountID, deviceID: trusted.deviceID)
        let installed = try await installed(identity: identity)
        let counts = UpdateCounts()
        let authorization = OperationAuthorization(captured: trusted, current: current, access: access, isCancelled: isCancelled)
        let outcome = await update(installed.record, trusted: trusted, authorization: authorization, counts: counts) {
            counts.fetches += 1
            return "package"
        }
        let body = try String(contentsOf: installed.skill, encoding: .utf8)
        XCTAssertEqual(counts.fetches, 0)
        XCTAssertEqual(counts.digests, 0)
        XCTAssertEqual(counts.applies, 0)
        XCTAssertEqual(counts.remembers, 0)
        XCTAssertEqual(counts.enqueues, 0)
        XCTAssertEqual(outcome.outcome, "failed")
        XCTAssertEqual(outcome.errorCode, "CANCELLED")
        XCTAssertEqual(outcome.message, "已取消，未写入。")
        XCTAssertEqual(body, installed.before)
        return (outcome, counts, body)
    }

    private func sync(records: [ManagedInstallationRecord], store: LocalExternalSkillCheckoutStore,
                      current: @escaping @MainActor () async -> InstallationLedgerRead,
                      shouldContinue: @escaping @Sendable () async -> Bool = { true }) async -> ExternalCheckoutSyncReport {
        let plugin = registration(capabilities: ["search", "fetch"])
        return await ExternalCheckoutSync.sync(records: records, listIsComplete: true, mayManage: { _ in true },
            registration: { _ in plugin },
            checkUpdates: { _, _ in [] },
            fetch: { _, _, _, _ in throw CancellationError() },
            store: store, stillReferenced: { _, _ in true }, currentRecords: current, shouldContinue: shouldContinue)
    }

    private func foreignSessionDoesNotFetch(accountID: String, deviceID: String) async throws -> (fetches: Int, applies: Int, result: ExternalSkillUpdateOutcome) {
        let identity = ManagedInstallationIdentity(serviceURL: "https://example.test/", accountID: "11111111-1111-4111-8111-111111111111", deviceID: "33333333-3333-4333-8333-333333333333")
        let fixture = try await installed(identity: identity)
        let trusted = TrustedSessionIdentity(serviceURL: "https://example.test", accountID: accountID, deviceID: deviceID)
        let counts = UpdateCounts()
        let result = await update(fixture.record, trusted: trusted, authorization: nil, counts: counts) {
            counts.fetches += 1
            return "package"
        }
        return (counts.fetches, counts.applies, result)
    }

    private func update(_ record: ManagedInstallationRecord, trusted: TrustedSessionIdentity?, authorization: OperationAuthorization?,
                        counts: UpdateCounts, intact: Bool = true, stillAllowed: @escaping () async -> Bool = { true },
                        fetch: @escaping () async throws -> String) async -> ExternalSkillUpdateOutcome {
        let plugin = registration(capabilities: ["search", "fetch", "checkUpdates"])
        return await ExternalSkillUpdateService.update(record: record, trusted: trusted, authorization: authorization, requireAutomaticUpdates: true,
            intact: { counts.intacts += 1; return intact }, registration: { plugin },
            integrityMessage: "本机有修改，未覆盖。",
            checkUpdates: { _ in
                counts.checks += 1
                return [ExternalSkillUpdate(externalId: "external-1", latestVersion: "2", hasUpdate: true)]
            },
            fetchDigest: { counts.digests += 1; return "unused" },
            fetch: fetch,
            apply: { _ in counts.applies += 1; return record },
            remember: { _ in counts.remembers += 1 },
            enqueueMetadata: { _, _ in counts.enqueues += 1 },
            stillAllowed: stillAllowed)
    }

    private func installed(identity: ManagedInstallationIdentity = .localOnly, automaticUpdates: Bool = true) async throws -> Installed {
        let root = try temporary()
        let home = root.appendingPathComponent("home")
        let state = root.appendingPathComponent("state")
        let source = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let body = "---\nname: sample-skill\ndescription: upstream\n---\nPrivate skill body.\n"
        try Data(body.utf8).write(to: source.appendingPathComponent("SKILL.md"))
        let request = LocalExternalSkillInstallRequest(identity: identity, pluginID: "example-skills", externalID: "external-1", externalName: "sample",
            title: "Sample", sourceDirectory: source, authorization: try ManagedInstallationAuthorization(home: home, product: .claude), automaticUpdates: automaticUpdates)
        let record = try await LocalExternalSkillInstaller(stateDirectory: state).apply(request)
        let skill = home.appendingPathComponent(".claude/skills/sample-skill/SKILL.md")
        return Installed(home: home, record: record, package: try ExternalSkillPackageReader.read(url: source), skill: skill, before: try String(contentsOf: skill, encoding: .utf8), state: state)
    }

    private func registration(capabilities: [String]) -> PluginRegistration {
        PluginRegistration(manifest: PluginManifest(id: "example-skills", displayName: "Example", version: "1", executable: "adapter.sh", capabilities: capabilities),
            sourceSpec: .localDirectory(url: URL(fileURLWithPath: "/tmp/example-skills"), developmentLink: false),
            resolvedRevision: nil, packageDigest: String(repeating: "ab", count: 32), enabled: true)
    }

    private func temporary() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("external-update-safety-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}

private struct Installed {
    let home: URL
    let record: ManagedInstallationRecord
    let package: ExternalSkillPackage
    let skill: URL
    let before: String
    let state: URL
}

private final class UpdateCounts: @unchecked Sendable {
    var intacts = 0
    var checks = 0
    var fetches = 0
    var digests = 0
    var applies = 0
    var remembers = 0
    var enqueues = 0
}

private final class IdentityBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: TrustedSessionIdentity?
    init(_ value: TrustedSessionIdentity?) { stored = value }
    var value: TrustedSessionIdentity? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

private final class FlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool
    init(_ value: Bool) { stored = value }
    var value: Bool {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
