import AgentHubContract
import AgentHubCore
import Foundation
import XCTest
@testable import AgentHubCLICore

final class SyncCommandTests: XCTestCase {
    private var home: URL!
    private var world: SyncWorld!
    private var importer: CountingImporter!
    private var runtime: CLIRuntime!
    private var session: URLSession!

    override func setUp() async throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("ah-cli-sync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        world = SyncWorld()
        importer = CountingImporter(draft: SkillPackageEditor.manualDraft(slug: "review", description: "Review the change"))
        runtime = CLIRuntime.isolated(home: home, skillImporter: importer)
        session = HubAPIClient.ephemeralSession(protocolClasses: [SyncHTTP.self])
        SyncHTTP.install(world)
        XCTAssertFalse(runtime.installSyncSignal)
    }

    override func tearDown() {
        SyncHTTP.install(nil)
        try? FileManager.default.removeItem(at: home)
    }

    func testParserKeepsOnceAsAFlagAndRequiresExactlyOneMode() async throws {
        let normalized = try CLICompatibilityAdapter.normalize(["sync", "run", "--once", "--report-file", "out.json"])
        XCTAssertEqual(Array(normalized.arguments.prefix(2)), ["sync", "run"])
        XCTAssertEqual(normalized.valueNames, ["report-file"])
        XCTAssertEqual(normalized.arguments, ["sync", "run", "--once", "--report-file", "out.json"])

        let once = try parseInvocation(arguments: ["sync", "run", "--once"], environment: [:], runtime: runtime)
        XCTAssertTrue(once.command is SyncRunCommand)
        let both = try parseInvocation(arguments: ["sync", "run", "--once", "--watch"], environment: [:], runtime: runtime)
        XCTAssertEqual(both.flags["once"], "true")
        XCTAssertEqual(both.flags["watch"], "true")

        let rejected = await run(["sync", "run", "--once", "--watch"])
        XCTAssertEqual(rejected.code, 2)
        XCTAssertTrue(rejected.stdout.contains("需要且只能指定 --once 或 --watch。"))
        let missing = await run(["sync", "run"])
        XCTAssertEqual(missing.code, 2)
        XCTAssertTrue(missing.stdout.contains("需要且只能指定 --once 或 --watch。"))
        XCTAssertEqual(world.hits, 0)
    }

    func testMissingCheckoutWithoutATokenStaysUnauthenticated() async {
        let result = await run(["installations", "uninstall", "--id", "99999999-9999-4999-8999-999999999999"], token: nil)
        XCTAssertEqual(result.code, 3, result.stdout)
        XCTAssertNotEqual(result.code, 2)
        XCTAssertEqual(world.hits, 0)
    }

    func testRepeatedOnceDoesNotUploadWhenContentMatches() async throws {
        try enableGitHub(minutes: 30)
        try registerDevice()
        let content = try skillContent(importer.draft)
        world.assetList = #"{"items":[\#(githubAsset())],"nextCursor":null}"#
        world.assetBody = githubAsset()
        world.revisionBody = revisionJSON(content)
        let first = await run(["sync", "run", "--once", "--idempotency-key", "sync-round-key"])
        XCTAssertEqual(first.code, 0, first.stdout + first.stderr)
        assertSingleEnvelope(first)
        XCTAssertEqual(revisionPosts().count, 0)
        XCTAssertGreaterThan(importer.count(), 0)
        XCTAssertTrue(first.stderr.contains("lane\t开始 github"))
        XCTAssertFalse(first.stderr.contains("sync-test"))
        XCTAssertFalse(first.stdout.contains("pat-test"))
        XCTAssertFalse(first.stderr.contains("pat-test"))
        let data = try envelopeData(first)
        XCTAssertEqual(data["daemonInstalled"] as? Bool, false)
        XCTAssertEqual(data["readsOtherProcessMemory"] as? Bool, false)

        let imported = importer.count()
        let second = await run(["sync", "run", "--once"])
        XCTAssertEqual(second.code, 0, second.stdout + second.stderr)
        XCTAssertEqual(revisionPosts().count, 0)
        XCTAssertGreaterThan(importer.count(), imported)
    }

    func testChangedDraftPostsOnceThenAMatchingRoundDoesNot() async throws {
        try enableGitHub(minutes: 15)
        try registerDevice()
        world.assetList = #"{"items":[\#(githubAsset())],"nextCursor":null}"#
        world.assetBody = githubAsset()
        world.revisionBody = revisionJSON(skillDocument(text: "different\n"))
        let first = await run(["sync", "run", "--once", "--idempotency-key", "sync-round-key"])
        XCTAssertEqual(first.code, 0, first.stdout + first.stderr)
        let posted = revisionPosts()
        XCTAssertEqual(posted.count, 1)
        let key = try XCTUnwrap(posted[0].idempotency)
        XCTAssertTrue(key.contains("sync-round-key"))
        XCTAssertTrue(key.contains("round"))
        XCTAssertFalse(first.stdout.contains(key))
        XCTAssertFalse(first.stdout.contains("sync-round-key"))

        world.revisionBody = revisionJSON(try skillContent(importer.draft))
        let imported = importer.count()
        let second = await run(["sync", "run", "--once", "--idempotency-key", "sync-round-key"])
        XCTAssertEqual(second.code, 0, second.stdout + second.stderr)
        XCTAssertEqual(revisionPosts().count, 1)
        XCTAssertGreaterThan(importer.count(), imported)
    }

    func testConflictKeepsTheCheckoutResult() async throws {
        try enableGitHub(minutes: 30)
        try registerDevice()
        world.assetList = #"{"items":[\#(githubAsset())],"nextCursor":null}"#
        world.assetBody = githubAsset()
        world.revisionBody = revisionJSON(skillDocument(text: "different\n"))
        world.revisionPostStatus = 409
        let result = await run(["sync", "run", "--once"])
        XCTAssertEqual(result.code, 4, result.stdout + result.stderr)
        XCTAssertEqual(revisionPosts().count, 1)
        let object = try envelope(result)
        XCTAssertEqual(object["ok"] as? Bool, false)
        let items = try XCTUnwrap((object["data"] as? [String: Any])?["items"] as? [[String: Any]])
        XCTAssertTrue(items.contains { $0["lane"] as? String == "github" && $0["status"] as? String == "failed" })
        XCTAssertTrue(items.contains { $0["lane"] as? String == "checkouts" && $0["status"] as? String == "completed" })
    }

    func testWatchUsesTheShortestDueIntervalAndDoesNotInstallAService() async throws {
        try enableGitHub(minutes: 15)
        try registerDevice()
        let content = try skillContent(importer.draft)
        world.assetList = #"{"items":[\#(githubAsset())],"nextCursor":null}"#
        world.assetBody = githubAsset()
        world.revisionBody = revisionJSON(content)
        let clock = AdvancingSyncClock()
        runtime = CLIRuntime.isolated(home: home, skillImporter: importer, syncClock: clock, syncMaxRounds: 2)
        let result = await run(["sync", "run", "--watch", "--report-file", reportURL.path])
        XCTAssertEqual(result.code, 0, result.stdout + result.stderr)
        XCTAssertEqual(clock.sleeps(), [30])
        XCTAssertEqual(importer.count(), 1)
        XCTAssertEqual(revisionPosts().count, 0)
        let data = try envelopeData(result)
        XCTAssertEqual(data["daemonInstalled"] as? Bool, false)
        XCTAssertEqual(data["readsOtherProcessMemory"] as? Bool, false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent("Library/LaunchAgents").path))
        let report = try String(contentsOf: reportURL, encoding: .utf8)
        XCTAssertFalse(report.contains("pat-test"))
        XCTAssertFalse(report.contains("daemonInstalled\" : true") || report.contains("\"daemonInstalled\" : true"))
        XCTAssertTrue(report.contains("\"daemonInstalled\" : false"))
    }

    func testCancelDuringWatchSleepStopsWithoutAnotherRound() async throws {
        try registerDevice()
        let clock = ManualSyncClock()
        let cancellation = SyncCancellation()
        runtime = CLIRuntime.isolated(home: home, skillImporter: importer, syncClock: clock, syncCancellation: cancellation, syncMaxRounds: nil)
        let home = self.home!
        let session = self.session!
        let runtime = self.runtime!
        let task = Task {
            await AgentHubCLI.run(
                arguments: ["--base-url", "http://hub.test", "--json", "sync", "run", "--watch"],
                environment: ["HOME": home.path, "AGENT_HUB_TOKEN": "pat-test", "AGENT_HUB_REQUEST_ID": "sync-test"],
                session: session, runtime: runtime)
        }
        let started = await waitUntil { !clock.sleeps().isEmpty }
        if !started {
            cancellation.cancel()
            clock.cancelWaiters()
        }
        XCTAssertTrue(started)
        let imported = importer.count()
        cancellation.cancel()
        clock.resume()
        let result = await task.value
        XCTAssertEqual(result.code, 0, result.stdout + result.stderr)
        let data = try envelopeData(result)
        XCTAssertEqual(data["cancelled"] as? Bool, true)
        XCTAssertEqual(data["succeeded"] as? Bool, true)
        XCTAssertEqual(data["rounds"] as? Int, 1)
        XCTAssertEqual(data["daemonInstalled"] as? Bool, false)
        XCTAssertEqual(importer.count(), imported)
        clock.cancelWaiters()
    }

    func testWatchProgressIsVisibleBeforeExitAndCancelStopsLaterLanes() async throws {
        let sink = CollectingProgressSink()
        let clock = ManualSyncClock()
        let cancellation = SyncCancellation()
        runtime = CLIRuntime.isolated(home: home, progress: sink, skillImporter: importer, syncClock: clock, syncCancellation: cancellation)
        let home = self.home!
        let session = self.session!
        let runtime = self.runtime!
        let task = Task {
            await AgentHubCLI.run(
                arguments: ["--base-url", "http://hub.test", "--json", "sync", "run", "--watch"],
                environment: ["HOME": home.path, "AGENT_HUB_TOKEN": "pat-test", "AGENT_HUB_REQUEST_ID": "sync-test"],
                session: session, runtime: runtime)
        }
        let saw = await waitUntil { sink.snapshot().contains { $0.phase == "lane" && $0.message.contains("开始") } }
        if !saw {
            cancellation.cancel()
            clock.cancelWaiters()
        }
        XCTAssertTrue(saw)
        let sleeping = await waitUntil { !clock.sleeps().isEmpty }
        if !sleeping {
            cancellation.cancel()
            clock.cancelWaiters()
        }
        XCTAssertTrue(sleeping)
        let starts = sink.snapshot().filter { $0.message.contains("开始") }.count
        XCTAssertGreaterThan(starts, 0)
        XCTAssertFalse(sink.snapshot().contains { $0.message.contains("pat-test") || $0.message.contains("ghp_") })
        let imported = importer.count()
        cancellation.cancel()
        clock.resume()
        let result = await task.value
        XCTAssertEqual(sink.snapshot().filter { $0.message.contains("开始") }.count, starts)
        XCTAssertEqual(importer.count(), imported)
        assertSingleEnvelope(result)
        XCTAssertFalse(result.stdout.contains("pat-test"))
        let data = try envelopeData(result)
        XCTAssertEqual(data["cancelled"] as? Bool, true)
        XCTAssertEqual(data["rounds"] as? Int, 1)
        clock.cancelWaiters()
    }

    func testLiveStderrShowsTheFirstRoundBeforeExitAndDoesNotRepeatIt() async throws {
        let pipe = Pipe()
        let captured = PipeBuffer()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if !chunk.isEmpty { captured.append(chunk) }
        }
        defer { pipe.fileHandleForReading.readabilityHandler = nil }
        let sink = FileHandleProgressSink(handle: pipe.fileHandleForWriting)
        sink.emit(OperationProgress(phase: "lane", message: "bearer ghp_secretvalue"))
        let clock = ManualSyncClock()
        let cancellation = SyncCancellation()
        runtime = CLIRuntime.isolated(home: home, progress: sink, skillImporter: importer, syncClock: clock, syncCancellation: cancellation)
        let home = self.home!
        let session = self.session!
        let runtime = self.runtime!
        let task = Task {
            await AgentHubCLI.run(
                arguments: ["--base-url", "http://hub.test", "--json", "sync", "run", "--watch"],
                environment: ["HOME": home.path, "AGENT_HUB_REQUEST_ID": "sync-test"],
                session: session, runtime: runtime)
        }
        let saw = await waitUntil { captured.text().contains("lane\t开始 external\n") }
        if !saw {
            cancellation.cancel()
            clock.cancelWaiters()
        }
        XCTAssertTrue(saw)
        XCTAssertTrue(captured.text().contains("[redacted]"))
        XCTAssertFalse(captured.text().contains("ghp_secretvalue"))
        let sleeping = await waitUntil { !clock.sleeps().isEmpty }
        if !sleeping {
            cancellation.cancel()
            clock.cancelWaiters()
        }
        XCTAssertTrue(sleeping)
        cancellation.cancel()
        clock.resume()
        let result = await task.value
        XCTAssertFalse(result.stderr.contains("开始"))
        XCTAssertTrue(result.stderr.contains("已随阶段写出"))
        XCTAssertFalse(result.stderr.contains("ghp_"))
        assertSingleEnvelope(result)
        XCTAssertEqual(captured.text().components(separatedBy: "lane\t开始 external\n").count - 1, 1)
        clock.cancelWaiters()
    }

    func testWatchResultKeepsOnlyTheLatestProgressLines() async throws {
        try enableGitHub(minutes: 15)
        try registerDevice()
        let content = try skillContent(importer.draft)
        world.assetList = #"{"items":[\#(githubAsset())],"nextCursor":null}"#
        world.assetBody = githubAsset()
        world.revisionBody = revisionJSON(content)
        let clock = AdvancingSyncClock()
        runtime = CLIRuntime.isolated(home: home, skillImporter: importer, syncClock: clock, syncMaxRounds: 4)
        let result = await run(["sync", "run", "--watch"])
        XCTAssertEqual(result.code, 0, result.stdout + result.stderr)
        let progressLines = result.stderr.split(separator: "\n").filter { $0.hasPrefix("lane\t") }
        XCTAssertLessThanOrEqual(progressLines.count, 24)
        XCTAssertGreaterThan(progressLines.count, 0)
        XCTAssertTrue(result.stderr.contains("进度共"))
        XCTAssertTrue(result.stderr.contains("结果保留最近"))
        assertSingleEnvelope(result)
    }

    func testSubprocessOnceExitsAndWatchStopsOnSigintWithoutARealAccount() throws {
        let binary = builtCLIBinary()
        XCTAssertTrue(FileManager.default.fileExists(atPath: binary.path), "missing \(binary.path)")
        let onceHome = FileManager.default.temporaryDirectory.appendingPathComponent("ah-cli-sync-proc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: onceHome, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: onceHome) }
        let once = try runCLI(binary, home: onceHome, arguments: ["--base-url", "http://127.0.0.1:9", "--json", "sync", "run", "--once"])
        XCTAssertEqual(once.code, 3, once.stdout + once.stderr)
        XCTAssertEqual(once.stdout.components(separatedBy: "\"requestId\"").count - 1, 1)
        XCTAssertTrue(once.stderr.contains("lane\t开始 external\n"))
        XCTAssertEqual(once.stderr.components(separatedBy: "lane\t开始 external\n").count - 1, 1)
        XCTAssertTrue(once.stderr.contains("已随阶段写出"))
        XCTAssertFalse(once.stdout.contains("ghp_"))
        XCTAssertFalse(once.stderr.contains("ghp_"))
        let onceObject = try JSONSerialization.jsonObject(with: Data(once.stdout.utf8)) as? [String: Any]
        XCTAssertEqual(onceObject?["ok"] as? Bool, false)
        XCTAssertNotNil(onceObject?["data"])

        let watchHome = FileManager.default.temporaryDirectory.appendingPathComponent("ah-cli-sync-watch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: watchHome, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: watchHome) }
        let watch = try runCLI(binary, home: watchHome, arguments: ["--base-url", "http://127.0.0.1:9", "--json", "sync", "run", "--watch"], stop: .interrupt)
        XCTAssertEqual(watch.code, 3, watch.stdout + watch.stderr)
        XCTAssertTrue(watch.stderr.contains("lane\t开始 external\n"))
        XCTAssertEqual(watch.stdout.components(separatedBy: "\"requestId\"").count - 1, 1)
        let watchObject = try JSONSerialization.jsonObject(with: Data(watch.stdout.utf8)) as? [String: Any]
        let data = watchObject?["data"] as? [String: Any]
        XCTAssertEqual(data?["cancelled"] as? Bool, true)
        XCTAssertEqual(data?["daemonInstalled"] as? Bool, false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: watchHome.appendingPathComponent("Library/LaunchAgents").path))
    }

    func testOnceWithoutATokenDoesNotCallTheNetwork() async throws {
        runtime = CLIRuntime.isolated(home: home, skillImporter: importer)
        let refusing = HubAPIClient.ephemeralSession(protocolClasses: [RefusingHTTP.self])
        RefusingHTTP.reset()
        let result = await AgentHubCLI.run(
            arguments: ["--base-url", "http://hub.test", "--json", "sync", "run", "--once"],
            environment: ["HOME": home.path, "AGENT_HUB_REQUEST_ID": "sync-test"],
            session: refusing, runtime: runtime)
        XCTAssertEqual(result.code, 3, result.stdout + result.stderr)
        XCTAssertEqual(RefusingHTTP.hits(), 0)
        XCTAssertEqual(importer.count(), 0)
        XCTAssertTrue(result.stdout.contains("未登录，未写入。"))
        XCTAssertTrue(result.stdout.contains("已关闭，未写入。"))
        let object = try envelope(result)
        XCTAssertEqual(object["ok"] as? Bool, false)
        XCTAssertNotNil(object["data"])
    }

    func testCorruptGitHubSettingsFailClosed() async throws {
        try registerDevice()
        let file = runtime.paths.githubSyncSettingsFile
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Data("{".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let result = await run(["sync", "run", "--once"])
        XCTAssertNotEqual(result.code, 0)
        XCTAssertTrue(result.stdout.contains("GitHub 同步设置无法读取，未写入。"))
        XCTAssertEqual(importer.count(), 0)
        XCTAssertEqual(revisionPosts().count, 0)
    }

    func testCentralEntityClaimSkipsADuplicateAndIncludeDoesNotClaim() async throws {
        let invocation = try parseInvocation(
            arguments: ["sync", "run", "--once", "--base-url", "http://hub.test"],
            environment: ["HOME": home.path, "AGENT_HUB_TOKEN": "pat-test", "AGENT_HUB_REQUEST_ID": "sync-test"],
            runtime: runtime)
        let context = pluginContext(invocation)
        let key = "shared-entity"
        let first = try installation(id: "11111111-1111-4111-8111-111111111111", key: key)
        let duplicate = try installation(id: "22222222-2222-4222-8222-222222222222", key: key)
        var external = try installation(id: "33333333-3333-4333-8333-333333333333", key: key)
        external.origin = .externalPlugin(pluginID: "example-skills", externalID: "external-1", externalName: "sample",
                                          hubAssetID: nil, upstreamVersion: "1", contentDigest: String(repeating: "d", count: 64))
        let claim = SyncClaimSet()
        let sessionClient = invocation.client(session: session)
        let authorization = localClaimAuthorization()
        let trusted = TrustedSessionIdentity(serviceURL: "http://hub.test", accountID: syncAccount, deviceID: syncDevice)
        let items = await collectInstallationUpdates(records: [external, first, duplicate], include: { record in
            if case .externalPlugin = record.origin { return false }
            return true
        }, claim: claim, shouldContinue: { true }, context: context, api: sessionClient, invocation: invocation,
           authorization: authorization, trusted: trusted)
        XCTAssertEqual(items.map(\.id), [first.id])
        XCTAssertEqual(items.first?.outcome, "failed")
        XCTAssertEqual(items.first?.errorCode, "EXTERNAL_WRITE_CONFLICT")
        XCTAssertFalse(claim.claim(key))

        let cancelled = SyncClaimSet()
        let stopped = await collectInstallationUpdates(records: [first], include: { _ in true }, claim: cancelled,
            shouldContinue: { false }, context: context, api: sessionClient, invocation: invocation,
            authorization: localClaimAuthorization(), trusted: trusted)
        XCTAssertEqual(stopped.first?.errorCode, "CANCELLED")
        XCTAssertTrue(cancelled.claim(key))
    }

    func testLiveRoundMayContinueRechecksCancelAfterTheAccountQuery() async {
        let cancel = SyncCancellation()
        let context = SyncRoundContext(
            round: 1,
            accountRead: .ready(SyncAccount(serviceURL: "http://hub.test", accountID: syncAccount)),
            progress: DiscardingProgressSink(),
            claim: SyncClaimSet(),
            isCancelled: { cancel.isCancelled() },
            stillCurrent: {
                cancel.cancel()
                return true
            })
        let allowed = await liveRoundMayContinue(context)
        XCTAssertFalse(allowed)
        XCTAssertTrue(cancel.isCancelled())
    }

    func testJobsPreserveUnknownStatusAndWaitDoesNotTreatPendingAsSuccess() async throws {
        world.jobBody = jobJSON(status: "queued", type: "compile")
        let fetched = await run(["jobs", "get", "--id", jobID])
        XCTAssertEqual(fetched.code, 0, fetched.stdout)
        let data = try envelopeData(fetched)
        XCTAssertEqual(data["status"] as? String, "queued")
        XCTAssertEqual(data["type"] as? String, "compile")
        XCTAssertEqual(data["terminal"] as? Bool, false)
        XCTAssertEqual(data["payloadOmitted"] as? Bool, true)
        XCTAssertFalse(fetched.stdout.contains("\"payload\""))

        world.jobBody = jobJSON(status: "pending", id: otherJob)
        let mismatch = await run(["jobs", "get", "--id", jobID])
        XCTAssertEqual(mismatch.code, 2, mismatch.stdout)
        XCTAssertTrue(mismatch.stdout.contains("任务标识不一致。"))

        let clock = AdvancingSyncClock()
        runtime = CLIRuntime.isolated(home: home, skillImporter: importer, syncClock: clock)
        world.jobBody = jobJSON(status: "pending", lastError: "ghp_secretvalue")
        let timedOut = await run(["jobs", "wait", "--id", jobID, "--timeout", "2"])
        XCTAssertEqual(timedOut.code, 2, timedOut.stdout)
        XCTAssertEqual(try envelope(timedOut)["ok"] as? Bool, false)
        XCTAssertNotNil(try envelope(timedOut)["data"])
        XCTAssertTrue(timedOut.stdout.contains("等待超时，任务尚未结束。"))
        XCTAssertFalse(timedOut.stdout.contains("ghp_"))
        XCTAssertEqual(clock.sleeps(), [1, 1])

        let quiet = AdvancingSyncClock()
        runtime = CLIRuntime.isolated(home: home, skillImporter: importer, syncClock: quiet)
        world.jobBody = jobJSON(status: "succeeded")
        let done = await run(["jobs", "wait", "--id", jobID, "--timeout", "2"])
        XCTAssertEqual(done.code, 0, done.stdout)
        XCTAssertEqual(quiet.sleeps(), [])

        world.jobBody = jobJSON(status: "failed", lastError: "ghp_secretvalue")
        let failed = await run(["jobs", "wait", "--id", jobID, "--timeout", "2"])
        XCTAssertNotEqual(failed.code, 0)
        XCTAssertEqual(try envelope(failed)["ok"] as? Bool, false)
        XCTAssertEqual((try envelopeData(failed))["status"] as? String, "failed")
        XCTAssertFalse(failed.stdout.contains("ghp_"))

        let invalid = await run(["jobs", "wait", "--id", jobID, "--timeout", "0"])
        XCTAssertEqual(invalid.code, 2)
    }

    func testActivityShowReadsOnlyTheReportFile() async throws {
        try enableGitHub(minutes: 30)
        try registerDevice()
        let written = await run(["sync", "run", "--once", "--report-file", reportURL.path])
        XCTAssertEqual(written.code, 0, written.stdout + written.stderr)
        let refusing = HubAPIClient.ephemeralSession(protocolClasses: [RefusingHTTP.self])
        RefusingHTTP.reset()
        let shown = await AgentHubCLI.run(
            arguments: ["--json", "activity", "show", "--report-file", reportURL.path],
            environment: ["HOME": home.path, "AGENT_HUB_REQUEST_ID": "sync-test"],
            session: refusing, runtime: runtime)
        XCTAssertEqual(shown.code, 0, shown.stdout)
        XCTAssertEqual(RefusingHTTP.hits(), 0)
        XCTAssertEqual(try envelopeData(shown)["readsOtherProcessMemory"] as? Bool, false)
        XCTAssertFalse(try String(contentsOf: reportURL, encoding: .utf8).contains("pat-test"))
        let again = await run(["sync", "run", "--once", "--report-file", reportURL.path])
        XCTAssertEqual(again.code, 2, again.stdout)
        XCTAssertTrue(again.stdout.contains("报告文件已存在。需要覆盖时使用 --overwrite。"))
        XCTAssertNotNil(try envelope(again)["data"])
    }

    private var reportURL: URL { home.appendingPathComponent("activity-report.json") }

    private func run(_ arguments: [String], token: String? = "pat-test") async -> CLIResult {
        var environment = ["HOME": home.path, "AGENT_HUB_REQUEST_ID": "sync-test"]
        if let token { environment["AGENT_HUB_TOKEN"] = token }
        return await AgentHubCLI.run(
            arguments: ["--base-url", "http://hub.test", "--json"] + arguments,
            environment: environment, session: session, runtime: runtime)
    }

    private func enableGitHub(minutes: Int) throws {
        try GitHubSyncSettingsStore.save(GitHubSyncSettings(enabled: true, intervalMinutes: minutes), to: runtime.paths.githubSyncSettingsFile)
    }

    private func registerDevice() throws {
        try LocalInstallationStore(directory: runtime.paths.deviceLedgerDirectory)
            .record(serviceURL: "http://hub.test", accountID: syncAccount, deviceID: syncDevice)
    }

    private func revisionPosts() -> [SyncHit] {
        world.hits(matching: { $0.method == "POST" && $0.path.contains("/revisions") })
    }

    private func envelope(_ result: CLIResult) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
    }

    private func envelopeData(_ result: CLIResult) throws -> [String: Any] {
        try XCTUnwrap(try envelope(result)["data"] as? [String: Any])
    }

    private func assertSingleEnvelope(_ result: CLIResult) {
        XCTAssertEqual(result.stdout.components(separatedBy: "\"requestId\"").count - 1, 1)
        XCTAssertFalse(result.stderr.contains("requestId"))
        XCTAssertFalse(result.stderr.contains("sync-test"))
    }

    /// Logged-out authorization: the claim test has no trusted account, and a missing target fails closed.
    private func localClaimAuthorization() -> OperationAuthorization {
        OperationAuthorization(captured: nil, current: { nil }, access: LocalInstallationAccess(), isCancelled: { false })
    }

    private func installation(id: String, key: String) throws -> ManagedInstallationRecord {
        let object: [String: Any] = [
            "id": id,
            "identity": [
                "serviceURL": "http://hub.test",
                "accountID": syncAccount,
                "deviceID": syncDevice,
            ],
            "assetID": syncAsset, "assetName": "Review", "slug": "review", "revisionID": syncRevision,
            "automaticUpdates": true, "product": "claude", "scope": ["label": "全局"],
            "homeDirectory": home.path, "configurationRoot": home.path, "rootURL": home.path,
            "entityURL": home.appendingPathComponent("missing-\(id)").path, "logicalRoot": "skills",
            "outputDigest": String(repeating: "a", count: 64), "fileHashes": [:],
            "filesystemIdentity": ["device": 1, "inode": 1, "fsidA": 0, "fsidB": 0, "mode": 0, "linkCount": 1, "kind": "directory"],
            "fileIdentities": [:], "updatedAt": 0, "planID": "plan", "operationID": "operation", "attemptID": "attempt",
            "ownerSetDigest": String(repeating: "b", count: 64), "targetGroupID": "group", "receiptPending": false,
            "centralEntityKey": key, "origin": ["hubCheckout": [:]],
        ]
        return try JSONDecoder().decode(ManagedInstallationRecord.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private func builtCLIBinary() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent(".build/debug/agent-hub")
}

private enum CLIStop {
    case none
    case interrupt
}

private struct CLIProcessResult {
    var code: Int32
    var stdout: String
    var stderr: String
}

private func runCLI(_ binary: URL, home: URL, arguments: [String], stop: CLIStop = .none) throws -> CLIProcessResult {
    let process = Process()
    process.executableURL = binary
    process.arguments = arguments
    process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8"]
    let output = Pipe()
    let errors = Pipe()
    process.standardOutput = output
    process.standardError = errors
    process.standardInput = FileHandle.nullDevice
    let captured = PipeBuffer()
    errors.fileHandleForReading.readabilityHandler = { handle in
        let chunk = handle.availableData
        if !chunk.isEmpty { captured.append(chunk) }
    }
    try process.run()
    if stop == .interrupt {
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline && !captured.text().contains("lane\t开始 external\n") {
            Thread.sleep(forTimeInterval: 0.05)
        }
        process.interrupt()
    }
    let deadline = Date().addingTimeInterval(8)
    while process.isRunning && Date() < deadline {
        Thread.sleep(forTimeInterval: 0.05)
    }
    if process.isRunning {
        process.terminate()
        process.waitUntilExit()
    }
    errors.fileHandleForReading.readabilityHandler = nil
    let stdout = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    let stderr = captured.text() + (String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
    return CLIProcessResult(code: process.terminationStatus, stdout: stdout, stderr: stderr)
}

private final class PipeBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }
    func text() -> String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }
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

private final class CountingImporter: SkillPackageImporting, @unchecked Sendable {
    var draft: SkillPackageDraft
    private let lock = NSLock()
    private var calls = 0
    init(draft: SkillPackageDraft) { self.draft = draft }
    func count() -> Int { lock.lock(); defer { lock.unlock() }; return calls }
    func readLocalDirectory(url: URL) throws -> SkillPackageDraft { draft }
    func importGitHub(urlString: String) async throws -> SkillPackageDraft {
        recordCall()
        return draft
    }
    private func recordCall() {
        lock.lock(); calls += 1; lock.unlock()
    }
}

private struct SyncHit {
    var method: String
    var path: String
    var idempotency: String?
}

private final class SyncWorld: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [SyncHit] = []
    var hits = 0
    var assetList = #"{"items":[],"nextCursor":null}"#
    var assetBody: String?
    var revisionBody: String?
    var revisionPostStatus = 201
    var jobBody: String?
    func record(_ hit: SyncHit) {
        lock.lock(); hits += 1; recorded.append(hit); lock.unlock()
    }
    func hits(matching: (SyncHit) -> Bool) -> [SyncHit] {
        lock.lock(); defer { lock.unlock() }
        return recorded.filter(matching)
    }
}

private final class SyncHTTP: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var world: SyncWorld?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    static func install(_ world: SyncWorld?) { self.world = world }
    override func startLoading() {
        guard let world = Self.world, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let path = url.path
        let method = request.httpMethod ?? "GET"
        world.record(SyncHit(method: method, path: path, idempotency: request.value(forHTTPHeaderField: "Idempotency-Key")))
        let response: (Int, String)
        if path == "/api/v1/me" {
            response = (200, meJSON())
        } else if method == "GET", path == "/api/v1/assets" {
            response = (200, world.assetList)
        } else if method == "GET", path == "/api/v1/assets/\(syncAsset)" {
            response = (200, world.assetBody ?? githubAsset())
        } else if method == "GET", path.hasPrefix("/api/v1/assets/\(syncAsset)/revisions/") {
            response = (200, world.revisionBody ?? revisionJSON(skillDocument(text: "missing\n")))
        } else if method == "POST", path == "/api/v1/assets/\(syncAsset)/revisions" {
            if world.revisionPostStatus == 409 {
                response = (409, #"{"error":{"code":"CONFLICT","message":"head moved","details":null}}"#)
            } else {
                response = (201, revisionJSON(skillDocument(text: "saved\n"), id: otherRevision))
            }
        } else if method == "GET", path == "/api/v1/jobs/\(jobID)" || path == "/api/v1/jobs/\(otherJob)" {
            response = (200, world.jobBody ?? jobJSON(status: "pending"))
        } else {
            response = (500, #"{"error":{"code":"UNAVAILABLE","message":"unhandled \#(method) \#(path)","details":null}}"#)
        }
        guard let http = HTTPURLResponse(url: url, statusCode: response.0, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(response.1.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class RefusingHTTP: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var recorded = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    static func reset() { lock.lock(); recorded = 0; lock.unlock() }
    static func hits() -> Int { lock.lock(); defer { lock.unlock() }; return recorded }
    override func startLoading() {
        Self.lock.lock(); Self.recorded += 1; Self.lock.unlock()
        client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
    }
    override func stopLoading() {}
}

private final class AdvancingSyncClock: SyncClock, @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_700_000_000)
    private var recorded: [TimeInterval] = []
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

private let syncAccount = "11111111-1111-4111-8111-111111111111"
private let syncDevice = "66666666-6666-4666-8666-666666666666"
private let syncAsset = "24242424-2424-4242-8242-242424242424"
private let syncRevision = "33333333-3333-4333-8333-333333333333"
private let otherRevision = "44444444-4444-4444-8444-444444444444"
private let jobID = "55555555-5555-4555-8555-555555555555"
private let otherJob = "77777777-7777-4777-8777-777777777777"
private let digest = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
private let stamp = "2026-11-22T12:00:00.000Z"

private func meJSON() -> String {
    #"{"account":{"id":"\#(syncAccount)","displayName":null,"createdAt":"\#(stamp)"},"devices":[{"id":"\#(syncDevice)","userId":"\#(syncAccount)","name":"cli-mac","credentialId":null,"lastSeenAt":null,"createdAt":"\#(stamp)"}]}"#
}

private func githubAsset() -> String {
    let source = #"{"name":"github","externalId":"https://github.com/acme/skills/tree/main/review"}"#
    return """
    {"id":"\(syncAsset)","kind":"skill","slug":"review","title":"Review","description":null,"tags":["review"],"favorite":false,"headRevisionId":"\(syncRevision)","source":\(source),"createdAt":"\(stamp)","updatedAt":"\(stamp)"}
    """
}

private func revisionJSON(_ content: String, id: String = syncRevision) -> String {
    """
    {"id":"\(id)","assetId":"\(syncAsset)","kind":"skill","baseRevisionId":null,"contentDigest":"\(digest)","sourceObjectKey":null,"manifest":[],"content":\(content),"createdAt":"\(stamp)"}
    """
}

private func skillContent(_ draft: SkillPackageDraft) throws -> String {
    let value = try SkillRevisionContent.json(from: draft)
    return String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
}

private func skillDocument(text: String) -> String {
    let files: [Any] = [[
        "relativePath": "SKILL.md", "byteLength": text.utf8.count, "digest": digest,
        "mediaType": "text/markdown", "executable": false, "text": text,
    ]]
    let data = try! JSONSerialization.data(withJSONObject: [
        "kind": "skill", "description": "Review the change",
        "requiredSemantics": ["invocation": "userOnly", "toolAuthorization": false, "subAgent": false, "dynamicPreprocess": false],
        "optionalExtensions": [], "files": files,
    ])
    return String(decoding: data, as: UTF8.self)
}

private func jobJSON(status: String, type: String = "compile", id: String = jobID, lastError: String? = nil) -> String {
    let error = lastError.map { "\"\($0)\"" } ?? "null"
    return """
    {"id":"\(id)","userId":"\(syncAccount)","type":"\(type)","status":"\(status)","payload":{},"attempts":1,"runAt":"\(stamp)","leaseId":null,"lastError":\(error),"createdAt":"\(stamp)","updatedAt":"\(stamp)"}
    """
}
