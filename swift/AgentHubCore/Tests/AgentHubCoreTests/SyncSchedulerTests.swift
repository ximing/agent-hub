import AgentHubContract
import FileBackend
import Foundation
import XCTest
@testable import AgentHubCore

final class SyncSchedulerTests: XCTestCase {
    func testOnceDoesNotSleepAndAnEmptyLaneIsNotAFailure() async {
        let clock = AdvancingSyncClock()
        let report = await SyncScheduler.run(
            mode: .once, lanes: [syncLane("hosted") { _ in [] }], account: { .absent },
            clock: clock, cancellation: SyncCancellation(), progress: DiscardingProgressSink())
        XCTAssertEqual(clock.sleeps(), [])
        XCTAssertEqual(report.rounds, 1)
        XCTAssertEqual(report.items.map(\.message), ["没有需要同步的项目。"])
        XCTAssertTrue(report.succeeded)
        XCTAssertEqual(report.exitCode, 0)
        XCTAssertEqual(report.completed, 0)
        XCTAssertEqual(report.skipped, 1)
        XCTAssertEqual(report.failed, 0)
        XCTAssertEqual(report.pending, 0)
        XCTAssertEqual(report.wrote, 0)
        XCTAssertFalse(report.daemonInstalled)
        XCTAssertFalse(report.cancelled)
        XCTAssertFalse(report.itemsTruncated)
    }

    func testWatchKeepsOnlyTheNewestItemsAndDropsAnOldFailure() async {
        let report = await SyncScheduler.run(
            mode: .watch,
            lanes: [syncLane("hosted", interval: { 1 }) { context in
                if context.round == 1 {
                    return [SyncLaneItem(lane: "hosted", target: "old", status: .failed, exitCode: 4, message: "旧冲突", wrote: false, errorCode: "CONFLICT")]
                }
                return (0..<3).map { index in
                    SyncLaneItem(lane: "hosted", target: "\(context.round)-\(index)", status: .completed, exitCode: 0, message: "done", wrote: false)
                }
            }],
            account: { .absent }, clock: AdvancingSyncClock(), cancellation: SyncCancellation(),
            progress: DiscardingProgressSink(), maxRounds: 30)
        XCTAssertEqual(report.rounds, 30)
        XCTAssertEqual(report.items.count, SyncScheduler.retainedItemLimit)
        XCTAssertTrue(report.itemsTruncated)
        XCTAssertFalse(report.items.contains { $0.target == "old" })
        XCTAssertFalse(report.items.contains { $0.status == .failed })
        XCTAssertEqual(report.items.last?.target, "30-2")
        XCTAssertEqual(report.completed, 87)
        XCTAssertEqual(report.failed, 1)
        XCTAssertEqual(report.skipped, 0)
        XCTAssertEqual(report.pending, 0)
        XCTAssertEqual(report.wrote, 0)
        XCTAssertEqual(report.exitCode, 4)
        XCTAssertFalse(report.succeeded)
        XCTAssertEqual(report.blockingErrorCode, "CONFLICT")
        XCTAssertEqual(report.blockingMessage, "旧冲突")
    }

    func testWatchSummaryKeepsEarlyConflictLaterSuccessAndCancel() async throws {
        let cancellation = SyncCancellation()
        let report = await SyncScheduler.run(
            mode: .watch,
            lanes: [
                syncLane("hosted", interval: { 1 }) { context in
                    if context.round == 1 {
                        return [SyncLaneItem(lane: "hosted", target: "old-conflict", status: .failed, exitCode: 4, message: "旧冲突", wrote: true, errorCode: "CONFLICT")]
                    }
                    if context.round == 30 { cancellation.cancel() }
                    return (0..<3).map { index in
                        completedItem("hosted", target: "hosted-\(context.round)-\(index)", wrote: false)
                    }
                },
                syncLane("metadata", interval: { 1 }) { context in
                    [completedItem("metadata", target: "metadata-\(context.round)", wrote: false)]
                },
            ],
            account: { .absent }, clock: AdvancingSyncClock(), cancellation: cancellation,
            progress: DiscardingProgressSink(), maxRounds: 40)
        XCTAssertEqual(report.rounds, 30)
        XCTAssertTrue(report.cancelled)
        XCTAssertEqual(report.stopReason, "cancelled")
        XCTAssertTrue(report.itemsTruncated)
        XCTAssertEqual(report.items.count, SyncScheduler.retainedItemLimit)
        XCTAssertFalse(report.items.contains { $0.target == "old-conflict" })
        XCTAssertEqual(report.items.filter(\.wrote).count, 0)
        XCTAssertTrue(report.items.contains { $0.lane == "metadata" && $0.message == "已取消，未写入。" })
        XCTAssertEqual(report.completed, 116)
        XCTAssertEqual(report.failed, 2)
        XCTAssertEqual(report.skipped, 0)
        XCTAssertEqual(report.pending, 0)
        XCTAssertEqual(report.wrote, 1)
        XCTAssertEqual(report.completed + report.skipped + report.failed + report.pending, 118)
        XCTAssertEqual(report.exitCode, 4)
        XCTAssertFalse(report.succeeded)
        XCTAssertEqual(report.blockingErrorCode, "CONFLICT")
        let root = try temporary()
        let file = root.appendingPathComponent("activity.json")
        try ActivityReportStore.write(ActivityReport(schedule: report), to: file, overwrite: false)
        let loaded = try ActivityReportStore.read(file)
        XCTAssertEqual(loaded.completed, report.completed)
        XCTAssertEqual(loaded.failed, report.failed)
        XCTAssertEqual(loaded.pending, report.pending)
        XCTAssertEqual(loaded.skipped, report.skipped)
        XCTAssertEqual(loaded.wrote, report.wrote)
        XCTAssertEqual(loaded.exitCode, report.exitCode)
        XCTAssertEqual(loaded.succeeded, report.succeeded)
        XCTAssertEqual(loaded.itemsTruncated, true)
        XCTAssertEqual(loaded.rounds, report.rounds)
        XCTAssertFalse(loaded.items.contains { $0.target == "old-conflict" })
        XCTAssertEqual(loaded.blockingErrorCode, "CONFLICT")
        XCTAssertFalse(loaded.daemonInstalled)
    }

    func testWatchKeepsAFailureThatIsStillInsideTheItemWindow() async {
        let report = await SyncScheduler.run(
            mode: .watch,
            lanes: [syncLane("hosted", interval: { 1 }) { context in
                if context.round == 2 {
                    return [SyncLaneItem(lane: "hosted", target: "fresh", status: .failed, exitCode: 4, message: "冲突", wrote: false, errorCode: "CONFLICT")]
                }
                return [completedItem("hosted", wrote: false)]
            }],
            account: { .absent }, clock: AdvancingSyncClock(), cancellation: SyncCancellation(),
            progress: DiscardingProgressSink(), maxRounds: 2)
        XCTAssertFalse(report.itemsTruncated)
        XCTAssertEqual(report.rounds, 2)
        XCTAssertEqual(report.items.count, 2)
        XCTAssertEqual(report.exitCode, 4)
        XCTAssertFalse(report.succeeded)
    }

    func testOnceDoesNotTrimARoundLargerThanTheWatchLimit() async {
        let report = await SyncScheduler.run(
            mode: .once,
            lanes: [syncLane("hosted") { _ in
                (0..<(SyncScheduler.retainedItemLimit + 5)).map { index in
                    completedItem("hosted", target: "\(index)", wrote: false)
                }
            }],
            account: { .absent }, clock: AdvancingSyncClock(), cancellation: SyncCancellation(),
            progress: DiscardingProgressSink())
        XCTAssertEqual(report.rounds, 1)
        XCTAssertEqual(report.items.count, SyncScheduler.retainedItemLimit + 5)
        XCTAssertFalse(report.itemsTruncated)
        XCTAssertEqual(report.exitCode, 0)
    }

    func testDisabledLaneIsSkippedAndNotCalled() async {
        let calls = Counter()
        let progress = CollectingProgressSink()
        let report = await SyncScheduler.run(
            mode: .once,
            lanes: [syncLane("github", enabled: { false }, interval: { 900 }) { _ in calls.increment(); return [] }],
            account: { .ready(SyncAccount(serviceURL: "http://hub.test", accountID: account)) },
            clock: AdvancingSyncClock(), cancellation: SyncCancellation(), progress: progress)
        XCTAssertEqual(calls.get(), 0)
        XCTAssertEqual(report.items.map(\.message), ["已关闭，未写入。"])
        XCTAssertEqual(report.exitCode, 0)
        XCTAssertTrue(report.succeeded)
        XCTAssertFalse(progress.snapshot().contains { $0.message.contains("开始") })
    }

    func testWatchHonorsIndependentIntervalsAndRereadsThem() async {
        let clock = AdvancingSyncClock()
        let github = Counter()
        let hosted = Counter()
        let lanes = [
            syncLane("github", interval: { 900 }) { _ in github.increment(); return [completedItem("github")] },
            syncLane("hosted", interval: { 30 }) { _ in hosted.increment(); return [completedItem("hosted")] },
        ]
        let report = await SyncScheduler.run(
            mode: .watch, lanes: lanes, account: { .absent }, clock: clock,
            cancellation: SyncCancellation(), progress: DiscardingProgressSink(), maxRounds: 2)
        XCTAssertEqual(github.get(), 1)
        XCTAssertEqual(hosted.get(), 2)
        XCTAssertEqual(clock.sleeps(), [30])
        XCTAssertEqual(report.items.filter { $0.lane == "github" && $0.message == "未到间隔，本轮未写入。" }.count, 1)
        XCTAssertFalse(report.daemonInstalled)

        let hostedInterval = IntervalBox(30)
        let changed = AdvancingSyncClock()
        let again = Counter()
        _ = await SyncScheduler.run(
            mode: .watch,
            lanes: [syncLane("hosted", interval: { hostedInterval.get() }) { _ in
                again.increment()
                hostedInterval.set(10)
                return [completedItem("hosted")]
            }],
            account: { .absent }, clock: changed, cancellation: SyncCancellation(),
            progress: DiscardingProgressSink(), maxRounds: 2)
        XCTAssertEqual(changed.sleeps(), [10])
        XCTAssertEqual(again.get(), 2)
    }

    func testAbsentAccountDoesNotSpinAndDoesNotStopExternalLanes() async {
        let clock = AdvancingSyncClock()
        let external = Counter()
        let report = await SyncScheduler.run(
            mode: .watch,
            lanes: [
                syncLane("hosted", requiresAccount: true, interval: { 30 }) { _ in XCTFail("absent hub lane must not run"); return [] },
                syncLane("external-checkouts", requiresAccount: false, interval: { 30 }) { _ in external.increment(); return [completedItem("external-checkouts")] },
            ],
            account: { .absent }, clock: clock, cancellation: SyncCancellation(),
            progress: DiscardingProgressSink(), maxRounds: 2)
        XCTAssertEqual(external.get(), 2)
        XCTAssertEqual(clock.sleeps(), [30])
        XCTAssertEqual(report.exitCode, ProcessExitCode.unauthenticated)
        XCTAssertFalse(report.succeeded)
        XCTAssertTrue(report.items.contains { $0.lane == "hosted" && $0.message == "未登录，未写入。" && $0.exitCode == 3 })
    }

    func testCancellationBetweenLanesKeepsCompletedWork() async {
        let cancellation = SyncCancellation()
        let second = Counter()
        let report = await SyncScheduler.run(
            mode: .once,
            lanes: [
                syncLane("github") { _ in
                    cancellation.cancel()
                    return [completedItem("github", wrote: true)]
                },
                syncLane("hosted") { _ in second.increment(); return [completedItem("hosted")] },
            ],
            account: { .absent }, clock: AdvancingSyncClock(), cancellation: cancellation, progress: DiscardingProgressSink())
        XCTAssertEqual(second.get(), 0)
        XCTAssertTrue(report.cancelled)
        XCTAssertEqual(report.stopReason, "cancelled")
        XCTAssertFalse(report.succeeded)
        XCTAssertNotEqual(report.exitCode, 0)
        XCTAssertEqual(report.items.first?.status, .completed)
        XCTAssertTrue(report.items.first?.wrote == true)
        XCTAssertTrue(report.items.contains { $0.lane == "hosted" && $0.message == "已取消，未写入。" })
    }

    func testCancelDuringSleepPreservesACleanRound() async {
        let clock = ManualSyncClock()
        let cancellation = SyncCancellation()
        let calls = Counter()
        let task = Task {
            await SyncScheduler.run(
                mode: .watch, lanes: [syncLane("hosted", interval: { 30 }) { _ in calls.increment(); return [completedItem("hosted", wrote: false)] }],
                account: { .absent }, clock: clock, cancellation: cancellation, progress: DiscardingProgressSink())
        }
        let started = await waitUntil { !clock.sleeps().isEmpty }
        if !started {
            cancellation.cancel()
            clock.cancelWaiters()
        }
        XCTAssertTrue(started)
        cancellation.cancel()
        clock.resume()
        let report = await task.value
        XCTAssertEqual(report.rounds, 1)
        XCTAssertTrue(report.cancelled)
        XCTAssertEqual(report.stopReason, "cancelled")
        XCTAssertTrue(report.succeeded)
        XCTAssertEqual(report.exitCode, 0)
        XCTAssertEqual(calls.get(), 1)
        XCTAssertEqual(clock.sleeps(), [30])
        XCTAssertFalse(report.items.contains { $0.status == .failed })
        clock.cancelWaiters()
    }

    func testAccountChangeStopsLaterLanes() async {
        let reads = AccountSequence([
            .ready(SyncAccount(serviceURL: "http://hub.test", accountID: account)),
            .ready(SyncAccount(serviceURL: "http://hub.test", accountID: otherAccount)),
        ])
        let second = Counter()
        let report = await SyncScheduler.run(
            mode: .once,
            lanes: [
                syncLane("github") { _ in [completedItem("github")] },
                syncLane("hosted") { _ in second.increment(); return [completedItem("hosted")] },
            ],
            account: { reads.next() }, clock: AdvancingSyncClock(), cancellation: SyncCancellation(),
            progress: DiscardingProgressSink())
        XCTAssertEqual(second.get(), 0)
        XCTAssertEqual(report.stopReason, "account-changed")
        XCTAssertFalse(report.cancelled)
        XCTAssertFalse(report.succeeded)
        XCTAssertTrue(report.items.contains { $0.lane == "hosted" && $0.message == "账户已变化，已停止后续写入。" })
    }

    func testMixedResultsKeepCompletedFactsAndDoNotTreatConflictAsAStop() async {
        let trailing = Counter()
        let report = await SyncScheduler.run(
            mode: .once,
            lanes: [
                syncLane("github") { _ in
                    [
                        completedItem("github", target: "kept", wrote: true),
                        SyncLaneItem(lane: "github", target: "conflict", status: .failed, exitCode: 4, message: "版本冲突，未覆盖。", wrote: false, errorCode: "CONFLICT"),
                        SyncLaneItem(lane: "github", target: "later", status: .pending, exitCode: 0, message: "回执仍待确认。", wrote: true, followUp: "receipt"),
                    ]
                },
                syncLane("checkouts") { _ in trailing.increment(); return [completedItem("checkouts")] },
            ],
            account: { .absent }, clock: AdvancingSyncClock(), cancellation: SyncCancellation(), progress: DiscardingProgressSink())
        XCTAssertEqual(trailing.get(), 1)
        XCTAssertFalse(report.succeeded)
        XCTAssertEqual(report.exitCode, 4)
        XCTAssertTrue(report.items.contains { $0.target == "kept" && $0.status == .completed && $0.wrote })
        XCTAssertTrue(report.items.contains { $0.lane == "checkouts" && $0.status == .completed })
    }

    func testSecondRoundDoesNotInventAWriteAndReceiptDoesNotFailTheBatch() async {
        let report = await SyncScheduler.run(
            mode: .watch,
            lanes: [syncLane("hosted", interval: { 30 }) { context in
                [completedItem("hosted", wrote: context.round == 1, followUp: "receipt")]
            }],
            account: { .absent }, clock: AdvancingSyncClock(), cancellation: SyncCancellation(),
            progress: DiscardingProgressSink(), maxRounds: 2)
        XCTAssertEqual(report.items.map(\.wrote), [true, false])
        XCTAssertEqual(report.items.map(\.followUp), ["receipt", "receipt"])
        XCTAssertTrue(report.succeeded)
        XCTAssertEqual(report.exitCode, 0)
    }

    func testMessagesAreRedactedAndClaimsAreShared() async throws {
        let report = await SyncScheduler.run(
            mode: .once,
            lanes: [syncLane("github") { _ in
                [SyncLaneItem(lane: "github", target: "a", status: .skipped, exitCode: 0,
                              message: "Bearer ghp_abcdefghijklmnopqrstuvwxyz github_pat_abcdefghijklmnopqrstuvwxyz token=secret https://example.com/a?token=secret",
                              wrote: false)]
            }],
            account: { .absent }, clock: AdvancingSyncClock(), cancellation: SyncCancellation(), progress: DiscardingProgressSink())
        let message = try XCTUnwrap(report.items.first?.message)
        XCTAssertFalse(message.contains("ghp_"))
        XCTAssertFalse(message.contains("github_pat_"))
        XCTAssertFalse(message.contains("token=secret"))
        XCTAssertFalse(message.contains("?"))
        XCTAssertTrue(message.contains("[redacted]"))

        let claim = SyncClaimSet()
        let secondClaim = Counter()
        _ = await SyncScheduler.run(
            mode: .once,
            lanes: [
                syncLane("hosted") { context in
                    XCTAssertTrue(context.claim.claim("entity"))
                    return [completedItem("hosted")]
                },
                syncLane("external") { context in
                    if context.claim.claim("entity") { secondClaim.increment() }
                    return [completedItem("external", wrote: false)]
                },
            ],
            account: { .absent }, clock: AdvancingSyncClock(), cancellation: SyncCancellation(), progress: DiscardingProgressSink())
        XCTAssertEqual(secondClaim.get(), 0)
        XCTAssertTrue(claim.claim("entity"))
        XCTAssertFalse(claim.claim("entity"))
    }

    func testJobUnknownStatusIsNotTerminalAndWaitHonorsTheClock() async throws {
        let unknown = try job(status: "queued", type: "compile", lastError: "token=ghp_secretvalue")
        let view = try JobObservation.view(job: unknown, expectedID: jobID)
        XCTAssertEqual(view.status, "queued")
        XCTAssertEqual(view.type, "compile")
        XCTAssertFalse(view.terminal)
        XCTAssertFalse(view.succeeded)
        XCTAssertTrue(view.payloadOmitted)
        XCTAssertFalse(view.lastError?.contains("ghp_") == true)
        XCTAssertFalse(JobObservation.isTerminal("queued"))
        XCTAssertTrue(JobObservation.isTerminal("succeeded"))
        XCTAssertTrue(JobObservation.isTerminal("failed"))

        let other = try job(status: "pending", id: otherJob)
        XCTAssertThrowsError(try JobObservation.view(job: other, expectedID: jobID)) { error in
            guard case let .mismatch(expected, actual) = error as? JobWatchError else {
                return XCTFail("expected mismatch")
            }
            XCTAssertEqual(expected, jobID)
            XCTAssertEqual(actual, otherJob)
        }

        let clock = AdvancingSyncClock()
        let fetches = Counter()
        do {
            _ = try await JobObservation.wait(expectedID: jobID, timeout: 2, clock: clock) {
                fetches.increment()
                return try job(status: "pending")
            }
            XCTFail("pending wait must not succeed")
        } catch let error as JobWatchError {
            guard case .timeout = error else { return XCTFail("expected timeout \(error)") }
        }
        XCTAssertGreaterThanOrEqual(fetches.get(), 2)
        XCTAssertEqual(clock.sleeps(), [1, 1])

        let quiet = AdvancingSyncClock()
        let succeeded = try await JobObservation.wait(expectedID: jobID, timeout: 2, clock: quiet) {
            try job(status: "succeeded")
        }
        XCTAssertTrue(succeeded.succeeded)
        XCTAssertEqual(quiet.sleeps(), [])

        do {
            _ = try await JobObservation.wait(expectedID: jobID, timeout: 2, clock: AdvancingSyncClock()) {
                try job(status: "failed", lastError: "ghp_secretvalue")
            }
            XCTFail("failed job must not look successful")
        } catch let error as JobWatchError {
            guard case let .failed(failed) = error else { return XCTFail("expected failed") }
            XCTAssertEqual(failed.status, "failed")
            XCTAssertFalse(failed.lastError?.contains("ghp_") == true)
        }
    }

    func testActivityReportRefusesUnsafePathsAndRedacts() throws {
        let root = try temporary()
        let report = ActivityReport(mode: "once", rounds: 1, cancelled: false, stopReason: "Bearer ghp_secretvalue", items: [
            SyncLaneItem(lane: "github", target: "a", status: .completed, exitCode: 0, message: "saw ghp_secretvalue", wrote: true),
        ], blockingMessage: "saw ghp_secretvalue")
        let nested = root.appendingPathComponent("reports/activity.json")
        try ActivityReportStore.write(report, to: nested, overwrite: false)
        XCTAssertEqual(try mode(nested), 0o600)
        XCTAssertEqual(try mode(nested.deletingLastPathComponent()), 0o700)
        let stored = try String(contentsOf: nested, encoding: .utf8)
        XCTAssertFalse(stored.contains("ghp_"))
        let loaded = try ActivityReportStore.read(nested)
        XCTAssertFalse(loaded.daemonInstalled)
        XCTAssertFalse(loaded.readsOtherProcessMemory)
        XCTAssertFalse(loaded.items[0].message.contains("ghp_"))
        XCTAssertFalse(loaded.stopReason?.contains("ghp_") == true)
        XCTAssertFalse(loaded.blockingMessage?.contains("ghp_") == true)

        let existing = root.appendingPathComponent("existing.json")
        try Data("original".utf8).write(to: existing)
        XCTAssertThrowsError(try ActivityReportStore.write(report, to: existing, overwrite: false)) { error in
            XCTAssertEqual(error as? ActivityReportError, .exists)
        }
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "original")
        try ActivityReportStore.write(report, to: existing, overwrite: true)
        XCTAssertNotEqual(try String(contentsOf: existing, encoding: .utf8), "original")

        let real = root.appendingPathComponent("real.json")
        try Data("keep".utf8).write(to: real)
        let link = root.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        XCTAssertThrowsError(try ActivityReportStore.write(report, to: link, overwrite: true)) { error in
            XCTAssertEqual(error as? ActivityReportError, .unsafeLocation)
        }
        XCTAssertEqual(try String(contentsOf: real, encoding: .utf8), "keep")
        let destination = try FileManager.default.destinationOfSymbolicLink(atPath: link.path)
        XCTAssertFalse(destination.isEmpty)

        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try String(contentsOf: nested, encoding: .utf8).utf8)) as? [String: Any])
        object["daemonInstalled"] = true
        object["readsOtherProcessMemory"] = true
        object["items"] = [[
            "lane": "github", "target": "a", "status": "completed", "exitCode": 0,
            "message": "ghp_secretvalue", "wrote": true, "stopsLaterLanes": false,
        ]]
        try writePrivate(object, to: nested)
        let forced = try ActivityReportStore.read(nested)
        XCTAssertFalse(forced.daemonInstalled)
        XCTAssertFalse(forced.readsOtherProcessMemory)
        XCTAssertFalse(forced.items[0].message.contains("ghp_"))

        object["schemaVersion"] = 2
        try writePrivate(object, to: nested)
        XCTAssertThrowsError(try ActivityReportStore.read(nested)) { error in
            XCTAssertEqual(error as? ActivityReportError, .unknownSchema)
        }

        try ActivityReportStore.write(report, to: nested, overwrite: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: nested.path)
        XCTAssertThrowsError(try ActivityReportStore.read(nested)) { error in
            XCTAssertEqual(error as? ActivityReportError, .unsafeLocation)
        }

        let huge = root.appendingPathComponent("huge.json")
        let handle = try FileHandle(forWritingTo: createPrivate(huge))
        try handle.truncate(atOffset: UInt64(ActivityReportStore.maxBytes + 1))
        try handle.close()
        XCTAssertThrowsError(try ActivityReportStore.read(huge)) { error in
            XCTAssertEqual(error as? ActivityReportError, .corrupt)
        }
    }

    func testExternalCheckoutStopsBeforeFetchWhenCancelled() async throws {
        let home = try temporary()
        var record = ManagedInstallationRecord(
            id: "local", identity: .localOnly, assetID: "asset", assetName: "Sample", slug: "sample-skill",
            bindingID: nil, revisionID: "revision", automaticUpdates: true, product: .claude, scope: .global,
            homeDirectory: home, projectDirectory: nil, configurationRoot: home, rootURL: home,
            entityURL: home.appendingPathComponent("sample-skill"), logicalRoot: "skills",
            outputDigest: String(repeating: "a", count: 64), fileHashes: [:],
            filesystemIdentity: FileIdentity(device: 1, inode: 1, fsidA: 0, fsidB: 0, mode: 0, linkCount: 1, kind: .directory),
            fileIdentities: [:], updatedAt: Date(), planID: "plan", operationID: "operation", attemptID: "attempt",
            ownerSetDigest: String(repeating: "b", count: 64), targetGroupID: "group", receiptPending: false)
        record.origin = .externalPlugin(pluginID: "example-skills", externalID: "external-1", externalName: "sample",
                                        hubAssetID: nil, upstreamVersion: "1", contentDigest: String(repeating: "c", count: 64))
        let fetches = Counter()
        let report = await ExternalCheckoutSync.sync(
            records: [record], listIsComplete: true, mayManage: { _ in true }, registration: { _ in nil },
            checkUpdates: { _, _ in [] },
            fetch: { _, _, _, _ in
                fetches.increment()
                XCTFail("cancellation must happen before fetch")
                return ExternalCheckoutPayload(digest: "unused", slug: "sample-skill", files: [])
            },
            store: LocalExternalSkillCheckoutStore(home: home), stillReferenced: { _, _ in true },
            shouldContinue: { false })
        XCTAssertEqual(fetches.get(), 0)
        XCTAssertEqual(report.removed, [])
        XCTAssertEqual(report.keptModified, [])
        XCTAssertEqual(report.items.count, 1)
        XCTAssertEqual(report.items.first?.status, "stopped")
        XCTAssertTrue(report.items.first?.message?.contains("canceled") == true)
    }

    private func temporary() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sync-scheduler-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func mode(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try XCTUnwrap(attributes[.posixPermissions] as? NSNumber).intValue
    }

    private func writePrivate(_ object: [String: Any], to file: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        try data.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    private func createPrivate(_ file: URL) throws -> URL {
        FileManager.default.createFile(atPath: file.path, contents: Data())
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return file
    }

    private func waitUntil(_ predicate: @escaping @Sendable () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if predicate() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return predicate()
    }
}

private func syncLane(_ id: String, requiresAccount: Bool = false, enabled: @escaping @Sendable () async -> Bool = { true },
                      interval: @escaping @Sendable () async -> TimeInterval = { 30 },
                      run: @escaping @Sendable (SyncRoundContext) async -> [SyncLaneItem]) -> SyncLane {
    SyncLane(id: id, requiresAccount: requiresAccount, enabled: enabled, interval: interval, run: run)
}

private func completedItem(_ lane: String, target: String = "item", wrote: Bool = true, followUp: String? = nil) -> SyncLaneItem {
    SyncLaneItem(lane: lane, target: target, status: .completed, exitCode: 0, message: "已完成", wrote: wrote, followUp: followUp)
}

private func job(status: String, type: String = "compile", id: String = jobID, lastError: String? = nil) throws -> Job {
    let error = lastError.map { "\"\($0)\"" } ?? "null"
    let json = """
    {"id":"\(id)","userId":"\(account)","type":"\(type)","status":"\(status)","payload":{},"attempts":1,"runAt":"\(stamp)","leaseId":null,"lastError":\(error),"createdAt":"\(stamp)","updatedAt":"\(stamp)"}
    """
    return try JSONDecoder().decode(Job.self, from: Data(json.utf8))
}

private let account = "11111111-1111-4111-8111-111111111111"
private let otherAccount = "22222222-2222-4222-8222-222222222222"
private let jobID = "33333333-3333-4333-8333-333333333333"
private let otherJob = "44444444-4444-4444-8444-444444444444"
private let stamp = "2026-11-22T12:00:00.000Z"

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() { lock.lock(); value += 1; lock.unlock() }
    func get() -> Int { lock.lock(); defer { lock.unlock() }; return value }
}

private final class IntervalBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval
    init(_ value: TimeInterval) { self.value = value }
    func get() -> TimeInterval { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ value: TimeInterval) { lock.lock(); self.value = value; lock.unlock() }
}

private final class AccountSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [SyncAccountRead]
    init(_ items: [SyncAccountRead]) { self.items = items }
    func next() -> SyncAccountRead {
        lock.lock()
        defer { lock.unlock() }
        if items.count > 1 { return items.removeFirst() }
        return items[0]
    }
}

private final class AdvancingSyncClock: SyncClock, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    private var recorded: [TimeInterval] = []
    init(now: Date = Date(timeIntervalSince1970: 1_700_000_000)) { current = now }
    func now() -> Date { lock.lock(); defer { lock.unlock() }; return current }
    func sleeps() -> [TimeInterval] { lock.lock(); defer { lock.unlock() }; return recorded }
    func sleep(seconds: TimeInterval) async throws { advance(seconds) }
    private func advance(_ seconds: TimeInterval) {
        lock.lock()
        recorded.append(seconds)
        current = current.addingTimeInterval(seconds)
        lock.unlock()
    }
}
