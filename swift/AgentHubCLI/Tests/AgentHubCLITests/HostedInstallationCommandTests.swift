import AgentHubContract
import AgentHubCore
import Foundation
@testable import AgentHubCLICore
import XCTest

final class HostedInstallationCommandTests: XCTestCase {
    private var home: URL!
    private var runtime: CLIRuntime!
    private var session: URLSession!
    private var world: InstallWorld!
    private var artifactEnvelope = Data()

    override func setUp() async throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("ah-cli-hosted-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let texts = ["SKILL.md": "---\nname: review\ndescription: 中文正式安装\n---\nfirst\n", "references/note.txt": "first"]
        let digest = ContractCanonical.artifactTreeDigestV1(texts.map { ArtifactTreeDigestEntry(path: $0.key, text: $0.value) })
        let envelope = try JSONSerialization.data(withJSONObject: ["layout": "tree", "files": texts])
        artifactEnvelope = envelope
        world = InstallWorld(digest: digest)
        runtime = CLIRuntime.isolated(home: home, artifactTransport: PayloadTransport(bytes: envelope))
        try LocalInstallationStore(directory: runtime.paths.deviceLedgerDirectory).record(serviceURL: "http://hub.test", accountID: hostedAccount, deviceID: hostedDevice)
        session = HubAPIClient.ephemeralSession(protocolClasses: [InstallHTTP.self])
        InstallHTTP.install(world)
    }

    override func tearDown() {
        InstallHTTP.install(nil)
        try? FileManager.default.removeItem(at: home)
    }

    func testEmptyAgentAndAmbiguousReplaceStopBeforeTheHub() async {
        let empty = await run(["installations", "install", "--asset-id", hostedAsset, "--scope", "global"])
        XCTAssertEqual(empty.code, 2, empty.stdout + empty.stderr)
        XCTAssertTrue(empty.stdout.contains("请至少选择一个 Agent"))
        XCTAssertTrue(world.paths.isEmpty)
        let ambiguous = await run(["installations", "install", "--asset-id", hostedAsset, "--agent", "claude", "--agent", "codex", "--scope", "global", "--replace-selected"])
        XCTAssertEqual(ambiguous.code, 2, ambiguous.stdout + ambiguous.stderr)
        XCTAssertTrue(ambiguous.stdout.contains("replace-selected"))
        XCTAssertTrue(world.paths.isEmpty)
    }

    func testRepairAndResolveDoNothingWithoutConfirm() async throws {
        let review = home.appendingPathComponent("review.json")
        try Data("{\"schema\":1}".utf8).write(to: review)
        let repair = await run(["installations", "repair-invocation", "--review-file", review.path])
        XCTAssertEqual(repair.code, 2, repair.stdout + repair.stderr)
        XCTAssertTrue(repair.stdout.contains("confirm"))
        let resolve = await run(["installations", "resolve-subscriptions", "--review-file", review.path])
        XCTAssertEqual(resolve.code, 2, resolve.stdout + resolve.stderr)
        XCTAssertTrue(world.paths.isEmpty)
        XCTAssertEqual(try String(contentsOf: review, encoding: .utf8), "{\"schema\":1}")
    }

    func testConfirmedRepairInstallsAndARestartResumesTheSameUpload() async throws {
        world.invocation = "userOnly"
        let reviewPath = home.appendingPathComponent("invocation.json")
        let review = await run([
            "installations", "review", "--asset-id", hostedAsset, "--agent", "claude", "--scope", "global", "--output", reviewPath.path,
        ])
        XCTAssertEqual(review.code, 0, review.stdout + review.stderr + "\n" + world.paths.joined(separator: "\n"))
        XCTAssertTrue(review.stdout.contains("\"repairRequired\" : true"))
        var oldDocument = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: reviewPath)) as? [String: Any])
        oldDocument.removeValue(forKey: "batch")
        let original = try JSONSerialization.data(withJSONObject: oldDocument, options: [.sortedKeys])
        try original.write(to: reviewPath)
        let tampered = String(decoding: original, as: UTF8.self).replacingOccurrences(of: hostedAsset, with: repairForeignAsset)
        try Data(tampered.utf8).write(to: reviewPath)
        let refused = await run(["installations", "repair-invocation", "--review-file", reviewPath.path, "--confirm"])
        XCTAssertNotEqual(refused.code, 0, refused.stdout + refused.stderr)
        XCTAssertEqual(world.uploadCount, 0)
        XCTAssertEqual(world.putCount, 0)
        XCTAssertFalse(refused.stdout.contains("installed"))
        let skill = home.appendingPathComponent(".claude/skills/review/references/note.txt")
        XCTAssertFalse(FileManager.default.fileExists(atPath: skill.path))

        try original.write(to: reviewPath)
        world.finalizeFailuresRemaining = 1
        let first = await run(["installations", "repair-invocation", "--review-file", reviewPath.path, "--confirm"])
        XCTAssertNotEqual(first.code, 0, first.stdout + first.stderr + "\n" + world.paths.joined(separator: "\n"))
        XCTAssertEqual(world.uploadCount, 1)
        XCTAssertEqual(world.putCount, 1)
        XCTAssertEqual(world.finalizeCount, 1)
        XCTAssertFalse(world.repaired)
        XCTAssertFalse(FileManager.default.fileExists(atPath: skill.path))
        let repairs = runtime.paths.managedInstallationsDirectory.appendingPathComponent("skill-invocation-repairs.json")
        let repairText = try String(contentsOf: repairs, encoding: .utf8)
        XCTAssertFalse(repairText.contains("http://"))
        XCTAssertFalse(repairText.contains("upload-bytes"))
        XCTAssertFalse(repairText.contains("中文正式安装"))

        let restarted = CLIRuntime.isolated(home: home, artifactTransport: PayloadTransport(bytes: artifactEnvelope))
        let second = await AgentHubCLI.run(
            arguments: ["--base-url", "http://hub.test", "--json", "installations", "repair-invocation", "--review-file", reviewPath.path, "--confirm"],
            environment: ["HOME": home.path, "AGENT_HUB_TOKEN": "pat-test", "AGENT_HUB_REQUEST_ID": "hosted-test"],
            session: session, runtime: restarted)
        XCTAssertEqual(second.code, 0, second.stdout + second.stderr + "\n" + world.paths.joined(separator: "\n"))
        XCTAssertTrue(second.stdout.contains("\"installed\" : true"))
        XCTAssertEqual(world.uploadCount, 1)
        XCTAssertEqual(world.putCount, 1)
        XCTAssertEqual(world.finalizeCount, 2)
        XCTAssertEqual(try String(contentsOf: skill, encoding: .utf8), "first")
        XCTAssertFalse(tampered.contains(hostedAsset))
    }

    func testRepairResumesOriginalBatchWithoutRepeatingCompletedOrSharedDirectory() async throws {
        world.invocationAfterFirstReceipt = "userOnly"
        let paused = await run([
            "installations", "install", "--asset-id", hostedAsset,
            "--agent", "claude", "--agent", "codex", "--agent", "grok", "--scope", "global",
        ])
        XCTAssertEqual(paused.code, 7, paused.stdout + paused.stderr + "\n" + world.paths.joined(separator: "\n"))
        let pausedEnvelope = try jsonObject(paused.stdout)
        XCTAssertEqual(pausedEnvelope["ok"] as? Bool, false)
        let pausedData = try XCTUnwrap(pausedEnvelope["data"] as? [String: Any])
        XCTAssertEqual(pausedData["installed"] as? Bool, false)
        let pausedItems = try XCTUnwrap(pausedData["items"] as? [[String: Any]])
        XCTAssertEqual(pausedItems.count, 2)
        XCTAssertEqual(pausedItems[0]["agents"] as? [String], ["claude"])
        XCTAssertEqual(pausedItems[0]["status"] as? String, "completed")
        XCTAssertEqual(pausedItems[1]["agents"] as? [String], ["codex", "grok"])
        XCTAssertEqual(pausedItems[1]["status"] as? String, "pending")
        let reviewPath = try XCTUnwrap(pausedItems[1]["reviewPath"] as? String)
        XCTAssertTrue(paused.stdout.contains("repair-invocation --review-file \(reviewPath) --confirm"))
        let document = try JSONDecoder().decode(InvocationRepairDocument.self, from: Data(contentsOf: URL(fileURLWithPath: reviewPath)))
        XCTAssertEqual(document.product, "codex")
        XCTAssertEqual(document.batch?.products, ["claude", "codex", "grok"])
        XCTAssertEqual(document.batch?.completed.count, 1)
        XCTAssertEqual(document.batch?.completed.first?.agents, ["claude"])
        XCTAssertEqual(document.batch?.replacePolicy, "preserveUnmanaged")
        XCTAssertEqual(pathCount("/compile"), 1)
        let validReview = try JSONEncoder().encode(document)
        var tampered = document
        tampered.batch?.completed[0].installationID = UUID().uuidString
        try JSONEncoder().encode(tampered).write(to: URL(fileURLWithPath: reviewPath))
        let refused = await run(["installations", "repair-invocation", "--review-file", reviewPath, "--confirm"])
        XCTAssertEqual(refused.code, 5, refused.stdout + refused.stderr)
        XCTAssertEqual(world.uploadCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".agents/skills/review/SKILL.md").path))
        try validReview.write(to: URL(fileURLWithPath: reviewPath))

        let repaired = await run(["installations", "repair-invocation", "--review-file", reviewPath, "--confirm"])
        XCTAssertEqual(repaired.code, 0, repaired.stdout + repaired.stderr + "\n" + world.paths.joined(separator: "\n"))
        XCTAssertEqual(pathCount("/compile"), 2, "Only the paused shared destination should compile; Claude must not be reinstalled")
        XCTAssertEqual(world.uploadCount, 1)
        let envelope = try jsonObject(repaired.stdout)
        let data = try XCTUnwrap(envelope["data"] as? [String: Any])
        XCTAssertEqual(data["installed"] as? Bool, true)
        XCTAssertEqual(data["receiptPending"] as? Bool, false)
        let items = try XCTUnwrap(data["items"] as? [[String: Any]])
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.map { $0["status"] as? String }, ["completed", "completed"])
        XCTAssertEqual(items[1]["agents"] as? [String], ["codex", "grok"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude/skills/review/SKILL.md").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent(".agents/skills/review/SKILL.md").path))
    }

    func testLegacyResolutionResumesOriginalBatchWithoutReinstallingCompletedAgent() async throws {
        world.legacyConflict = true
        let paused = await run([
            "installations", "install", "--asset-id", hostedAsset,
            "--agent", "claude", "--agent", "codex", "--agent", "grok", "--scope", "global",
        ])
        XCTAssertEqual(paused.code, 5, paused.stdout + paused.stderr + "\n" + world.paths.joined(separator: "\n"))
        let pausedEnvelope = try jsonObject(paused.stdout)
        let pausedData = try XCTUnwrap(pausedEnvelope["data"] as? [String: Any])
        let pausedItems = try XCTUnwrap(pausedData["items"] as? [[String: Any]])
        XCTAssertEqual(pausedItems.map { $0["status"] as? String }, ["completed", "pending"])
        let reviewPath = try XCTUnwrap(pausedItems[1]["reviewPath"] as? String)
        XCTAssertTrue(paused.stdout.contains("resolve-subscriptions --review-file \(reviewPath) --confirm"))
        let document = try JSONDecoder().decode(LegacySubscriptionDocument.self, from: Data(contentsOf: URL(fileURLWithPath: reviewPath)))
        XCTAssertEqual(document.product, "codex")
        XCTAssertEqual(document.batch?.products, ["claude", "codex", "grok"])
        XCTAssertEqual(document.batch?.completed.map(\.agents), [["claude"]])
        XCTAssertEqual(world.legacyPutCount, 0)
        let compilesBeforeConfirmation = pathCount("/compile")

        let resolved = await run(["installations", "resolve-subscriptions", "--review-file", reviewPath, "--confirm"])
        XCTAssertEqual(resolved.code, 0, resolved.stdout + resolved.stderr + "\n" + world.paths.joined(separator: "\n"))
        XCTAssertEqual(world.legacyPutCount, 1)
        XCTAssertEqual(pathCount("/compile"), compilesBeforeConfirmation + 1)
        let envelope = try jsonObject(resolved.stdout)
        let data = try XCTUnwrap(envelope["data"] as? [String: Any])
        XCTAssertEqual(data["installed"] as? Bool, true)
        let items = try XCTUnwrap(data["items"] as? [[String: Any]])
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.map { $0["status"] as? String }, ["completed", "completed"])
        XCTAssertEqual(items[1]["agents"] as? [String], ["codex", "grok"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent(".agents/skills/review/SKILL.md").path))
    }

    func testRepairPartialFailureKeepsCompletedItemsAndEnvelopeData() async throws {
        world.invocationAfterFirstReceipt = "userOnly"
        let paused = await run([
            "installations", "install", "--asset-id", hostedAsset,
            "--agent", "claude", "--agent", "codex", "--agent", "grok", "--scope", "global",
        ])
        XCTAssertEqual(paused.code, 7, paused.stdout + paused.stderr)
        let pausedEnvelope = try jsonObject(paused.stdout)
        let pausedData = try XCTUnwrap(pausedEnvelope["data"] as? [String: Any])
        let pausedItems = try XCTUnwrap(pausedData["items"] as? [[String: Any]])
        let reviewPath = try XCTUnwrap(pausedItems[1]["reviewPath"] as? String)
        world.failSharedPlan = true

        let failed = await run(["installations", "repair-invocation", "--review-file", reviewPath, "--confirm"])
        XCTAssertEqual(failed.code, 4, failed.stdout + failed.stderr + "\n" + world.paths.joined(separator: "\n"))
        let envelope = try jsonObject(failed.stdout)
        XCTAssertEqual(envelope["ok"] as? Bool, false)
        let data = try XCTUnwrap(envelope["data"] as? [String: Any])
        XCTAssertEqual(data["installed"] as? Bool, false)
        XCTAssertEqual(data["receiptPending"] as? Bool, false)
        let items = try XCTUnwrap(data["items"] as? [[String: Any]])
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0]["status"] as? String, "completed")
        XCTAssertEqual(items[0]["installed"] as? Bool, true)
        XCTAssertEqual(items[1]["status"] as? String, "failed")
        XCTAssertEqual(items[1]["installed"] as? Bool, false)
        XCTAssertEqual(items[1]["errorCode"] as? String, "CONFLICT")
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude/skills/review/SKILL.md").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".agents/skills/review/SKILL.md").path))
    }

    func testRepeatedAgentReviewStoresBatchAndReplaceStillRejectsMultipleDirectories() async throws {
        world.invocation = "userOnly"
        let reviewPath = home.appendingPathComponent("multi-review.json")
        let review = await run([
            "installations", "review", "--asset-id", hostedAsset,
            "--agent", "claude", "--agent", "codex", "--scope", "global", "--output", reviewPath.path,
        ])
        XCTAssertEqual(review.code, 0, review.stdout + review.stderr)
        var document = try JSONDecoder().decode(InvocationRepairDocument.self, from: Data(contentsOf: reviewPath))
        XCTAssertEqual(document.product, "claude")
        XCTAssertEqual(document.batch?.products, ["claude", "codex"])
        document.batch?.replacePolicy = "replaceSelectedDirectory"
        try JSONEncoder().encode(document).write(to: reviewPath)
        world.paths.removeAll()

        let refused = await run(["installations", "repair-invocation", "--review-file", reviewPath.path, "--confirm"])
        XCTAssertEqual(refused.code, 2, refused.stdout + refused.stderr + "\n" + world.paths.joined(separator: "\n"))
        XCTAssertTrue(refused.stdout.contains("replace-selected"))
        XCTAssertEqual(world.uploadCount, 0)
        XCTAssertEqual(world.putCount, 0)
        XCTAssertFalse(world.paths.contains { $0.contains("/revisions/") })
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude/skills/review/SKILL.md").path))
    }

    func testInstallWritesTheSkillAndCheckKeepsExitFiveOnlyForDamage() async throws {
        let installed = await run(["installations", "install", "--asset-id", hostedAsset, "--agent", "claude", "--scope", "global"])
        XCTAssertEqual(installed.code, 0, installed.stdout + installed.stderr + "\n" + world.paths.joined(separator: "\n"))
        XCTAssertTrue(installed.stdout.contains("\"installed\" : true"))
        XCTAssertFalse(installed.stdout.contains("healthy"))
        let skill = home.appendingPathComponent(".claude/skills/review/references/note.txt")
        XCTAssertEqual(try String(contentsOf: skill, encoding: .utf8), "first")
        let listed = await run(["installations", "list", "--origin", "hubRevision", "--agent", "claude"])
        XCTAssertEqual(listed.code, 0, listed.stdout)
        XCTAssertTrue(listed.stdout.contains(hostedAsset) || listed.stdout.contains("review"))
        XCTAssertTrue(listed.stdout.contains("hubRevision"))
        let checked = await run(["installations", "check"])
        XCTAssertEqual(checked.code, 0, checked.stdout)
        XCTAssertFalse(checked.stdout.contains("healthy"))
        try Data("changed".utf8).write(to: skill)
        let damaged = await run(["installations", "check"])
        XCTAssertEqual(damaged.code, 5, damaged.stdout)
        XCTAssertTrue(damaged.stdout.contains("\"ok\" : true"))
        XCTAssertEqual(try String(contentsOf: skill, encoding: .utf8), "changed")
    }

    func testHubRevisionUninstallRefusesWithoutChangingTheLedger() async throws {
        let installed = await run(["installations", "install", "--asset-id", hostedAsset, "--agent", "claude", "--scope", "global"])
        XCTAssertEqual(installed.code, 0, installed.stdout + installed.stderr)
        let envelope = try jsonObject(installed.stdout)
        let items = try XCTUnwrap((envelope["data"] as? [String: Any])?["items"] as? [[String: Any]])
        let id = try XCTUnwrap(items.first?["installationID"] as? String)
        let ledger = runtime.paths.managedInstallationsDirectory.appendingPathComponent("managed-installations.json")
        let before = try Data(contentsOf: ledger)
        XCTAssertTrue(String(decoding: before, as: UTF8.self).contains("hubRevision"))
        let skill = home.appendingPathComponent(".claude/skills/review/references/note.txt")
        let removed = await AgentHubCLI.run(
            arguments: ["--base-url", "http://hub.test", "--json", "installations", "uninstall", "--id", id],
            environment: ["HOME": home.path, "AGENT_HUB_REQUEST_ID": "hosted-test"],
            session: session, runtime: runtime)
        XCTAssertEqual(removed.code, 7, removed.stdout + removed.stderr)
        XCTAssertTrue(removed.stdout.contains("正式 hosted 安装不在这里删除。"))
        XCTAssertEqual(try Data(contentsOf: ledger), before)
        XCTAssertEqual(try String(contentsOf: skill, encoding: .utf8), "first")
        let still = await run(["installations", "list", "--origin", "hubRevision", "--agent", "claude"])
        XCTAssertEqual(still.code, 0, still.stdout)
        XCTAssertTrue(still.stdout.contains(id))
    }

    func testUpdateReportIsAnObjectAndSkipsAnUnchangedHostedInstall() async throws {
        let installed = await run(["installations", "install", "--asset-id", hostedAsset, "--agent", "claude", "--scope", "global"])
        XCTAssertEqual(installed.code, 0, installed.stdout + installed.stderr)
        world.paths.removeAll()
        let updated = await run(["installations", "update"])
        XCTAssertEqual(updated.code, 0, updated.stdout + updated.stderr + "\n" + world.paths.joined(separator: "\n"))
        let envelope = try jsonObject(updated.stdout)
        XCTAssertEqual(envelope["ok"] as? Bool, true)
        XCTAssertEqual(envelope["data"] as? [String], [])
        XCTAssertFalse(world.paths.contains { $0.contains("/compile") })
        let detailed = await run(["installations", "update", "--detailed"])
        let detail = try jsonObject(detailed.stdout)
        XCTAssertEqual(detail["ok"] as? Bool, true)
        let report = try XCTUnwrap(detail["data"] as? [String: Any])
        XCTAssertEqual(report["skipped"] as? Int, 1)
        XCTAssertEqual(report["updated"] as? Int, 0)
        XCTAssertEqual(report["failed"] as? Int, 0)
    }

    func testModifiedHostedUpdateFailsClosedAndKeepsTheSlugArray() async throws {
        let installed = await run(["installations", "install", "--asset-id", hostedAsset, "--agent", "claude", "--scope", "global"])
        XCTAssertEqual(installed.code, 0, installed.stdout + installed.stderr)
        let skill = home.appendingPathComponent(".claude/skills/review/references/note.txt")
        try Data("changed".utf8).write(to: skill)
        world.paths.removeAll()
        world.head = hostedNext
        let updated = await run(["installations", "update"])
        XCTAssertEqual(updated.code, 5, updated.stdout + updated.stderr + "\n" + world.paths.joined(separator: "\n"))
        let envelope = try jsonObject(updated.stdout)
        XCTAssertEqual(envelope["ok"] as? Bool, false)
        XCTAssertEqual(envelope["data"] as? [String], [])
        XCTAssertTrue(updated.stdout.contains("EXTERNAL_WRITE_CONFLICT"))
        XCTAssertEqual(try String(contentsOf: skill, encoding: .utf8), "changed")
        XCTAssertFalse(world.paths.contains { $0.contains("/compile") })
    }

    func testReceiptConfirmationUpdatesTheSlugWithoutCompiling() async throws {
        world.failReceipt = true
        let installed = await run(["installations", "install", "--asset-id", hostedAsset, "--agent", "claude", "--scope", "global"])
        XCTAssertEqual(installed.code, 0, installed.stdout + installed.stderr + "\n" + world.paths.joined(separator: "\n"))
        world.paths.removeAll()
        world.failReceipt = false
        let updated = await run(["installations", "update"])
        XCTAssertEqual(updated.code, 0, updated.stdout + updated.stderr + "\n" + world.paths.joined(separator: "\n"))
        let envelope = try jsonObject(updated.stdout)
        XCTAssertEqual(envelope["ok"] as? Bool, true)
        XCTAssertEqual(envelope["data"] as? [String], ["review"])
        XCTAssertTrue(updated.stdout.contains("已确认安装结果，未重新下载。") || world.paths.contains { $0.contains("/receipts") })
        XCTAssertTrue(world.paths.contains { $0.contains("/receipts") })
        XCTAssertFalse(world.paths.contains { $0.contains("/compile") })
    }

    func testLegacyHubCheckoutUpdateKeepsTheSlugArray() async throws {
        let original = "---\nname: review\ndescription: Review\n---\nfirst\n"
        try await seedCheckout(text: original, revisionID: hostedRevision)
        world.head = hostedNext
        world.packageText = "---\nname: review\ndescription: Review\n---\nsecond\n"
        let updated = await run(["installations", "update"])
        XCTAssertEqual(updated.code, 0, updated.stdout + updated.stderr + "\n" + world.paths.joined(separator: "\n"))
        let envelope = try jsonObject(updated.stdout)
        XCTAssertEqual(envelope["ok"] as? Bool, true)
        XCTAssertEqual(envelope["data"] as? [String], ["review"])
        let skill = home.appendingPathComponent(".codex/skills/review/SKILL.md")
        XCTAssertEqual(try String(contentsOf: skill, encoding: .utf8), world.packageText)
    }

    /// Another device, account, or service must not be fetched or rewritten by update or one watch round.
    /// Hub checkout is adopted under that identity. Hub revision is a real install whose ledger identity is rewritten alone.
    func testForeignSessionDoesNotFetchOrRewriteHubCheckoutOrRevision() async throws {
        let foreignDevice = "99999999-9999-4999-8999-999999999999"
        let foreignAccount = "88888888-8888-4888-8888-888888888888"
        let dimensions: [(String, ManagedInstallationIdentity)] = [
            ("device", ManagedInstallationIdentity(serviceURL: "http://hub.test", accountID: hostedAccount, deviceID: foreignDevice)),
            ("account", ManagedInstallationIdentity(serviceURL: "http://hub.test", accountID: foreignAccount, deviceID: hostedDevice)),
            ("service", ManagedInstallationIdentity(serviceURL: "http://other.test", accountID: hostedAccount, deviceID: hostedDevice)),
        ]
        for (label, identity) in dimensions {
            for watch in [false, true] {
                try await resetHostedWorld()
                try await assertForeignCheckoutUntouched(identity, watch: watch, label: "checkout \(label) watch=\(watch)")
            }
        }
        for (label, identity) in dimensions {
            for watch in [false, true] {
                try await resetHostedWorld()
                try await assertForeignRevisionUntouched(identity, watch: watch, label: "revision \(label) watch=\(watch)")
            }
        }
    }

    func testDetailedUpdateShowsPartialSuccessAndReceiptPending() async throws {
        let installed = await run(["installations", "install", "--asset-id", hostedAsset, "--agent", "claude", "--scope", "global"])
        XCTAssertEqual(installed.code, 0, installed.stdout + installed.stderr)
        let other = await run(["installations", "install", "--asset-id", hostedOther, "--agent", "codex", "--scope", "global"])
        XCTAssertEqual(other.code, 0, other.stdout + other.stderr + "\n" + world.paths.joined(separator: "\n"))
        world.head = hostedNext
        world.failReceipt = true
        world.failOther = true
        let updated = await run(["installations", "update", "--detailed"])
        XCTAssertNotEqual(updated.code, 0, updated.stdout + updated.stderr)
        let envelope = try jsonObject(updated.stdout)
        XCTAssertEqual(envelope["ok"] as? Bool, false)
        let report = try XCTUnwrap(envelope["data"] as? [String: Any], updated.stdout)
        XCTAssertEqual(report["updated"] as? Int, 1)
        XCTAssertEqual(report["failed"] as? Int, 1)
        XCTAssertEqual(report["receiptPending"] as? Int, 1)
        let items = try XCTUnwrap(report["items"] as? [[String: Any]])
        XCTAssertTrue(items.contains { ($0["outcome"] as? String) == "updated" && ($0["message"] as? String)?.contains("联网后确认") == true })
        XCTAssertTrue(items.contains { ($0["outcome"] as? String) == "failed" })
        let legacy = await run(["installations", "update"])
        let legacyEnvelope = try jsonObject(legacy.stdout)
        XCTAssertNotEqual(legacy.code, 0)
        XCTAssertEqual(legacyEnvelope["ok"] as? Bool, false)
        XCTAssertNotNil(legacyEnvelope["data"] as? [String])
    }

    func testNewProcessUpdateRecoversAnAdmittedCommitWithoutCompiling() async throws {
        let admitted = try await admitCommitBesideExternalSkill()
        let next = CLIRuntime.isolated(home: home, artifactTransport: PayloadTransport(bytes: artifactEnvelope))
        let updated = await AgentHubCLI.run(
            arguments: ["--base-url", "http://hub.test", "--json", "installations", "update", "--detailed"],
            environment: ["HOME": home.path, "AGENT_HUB_TOKEN": "pat-test", "AGENT_HUB_REQUEST_ID": "hosted-test"],
            session: session, runtime: next)
        XCTAssertEqual(updated.code, 0, updated.stdout + updated.stderr + "\n" + world.paths.joined(separator: "\n"))
        XCTAssertTrue(updated.stdout.contains("已确认安装结果，未重新下载。"))
        XCTAssertFalse(updated.stdout.contains("RECOVERY_REQUIRED"))
        try await assertCommitRecovered(admitted)
    }

    func testNewProcessWatchRecoversAnAdmittedCommitWithoutCompiling() async throws {
        let admitted = try await admitCommitBesideExternalSkill()
        let next = CLIRuntime.isolated(home: home, artifactTransport: PayloadTransport(bytes: artifactEnvelope), syncMaxRounds: 1)
        let watched = await AgentHubCLI.run(
            arguments: ["--base-url", "http://hub.test", "--json", "sync", "run", "--watch"],
            environment: ["HOME": home.path, "AGENT_HUB_TOKEN": "pat-test", "AGENT_HUB_REQUEST_ID": "hosted-test"],
            session: session, runtime: next)
        XCTAssertEqual(watched.code, 0, watched.stdout + watched.stderr + "\n" + world.paths.joined(separator: "\n"))
        XCTAssertTrue(watched.stdout.contains("已确认安装结果，未重新下载。"))
        XCTAssertFalse(watched.stdout.contains("RECOVERY_REQUIRED"))
        try await assertCommitRecovered(admitted)
    }

    private struct AdmittedCommit {
        var compiles: Int
        var downloads: Int
        var plans: Int
        var receipts: Int
    }

    private func admitCommitBesideExternalSkill() async throws -> AdmittedCommit {
        let source = home.appendingPathComponent("external-source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("---\nname: sample\ndescription: external only\n---\nbody\n".utf8).write(to: source.appendingPathComponent("SKILL.md"))
        let request = LocalExternalSkillInstallRequest(identity: .localOnly, pluginID: "example-skills", externalID: "external-sample",
            externalName: "sample", title: "Sample", sourceDirectory: source,
            authorization: try ManagedInstallationAuthorization(home: home, product: .codex), automaticUpdates: false)
        let external = try await LocalExternalSkillInstaller(stateDirectory: runtime.paths.managedInstallationsDirectory).apply(request)
        XCTAssertEqual(external.identity, .localOnly)
        runtime.installationCommitInterrupt = { throw ManagedInstallationError.recoveryRequired }
        let crashed = await run(["installations", "install", "--asset-id", hostedAsset, "--agent", "claude", "--scope", "global"])
        XCTAssertEqual(crashed.code, 5, crashed.stdout + crashed.stderr + "\n" + world.paths.joined(separator: "\n"))
        XCTAssertTrue(crashed.stdout.contains("RECOVERY_REQUIRED"))
        let store = ManagedInstallationStore(directory: runtime.paths.managedInstallationsDirectory)
        let records = try await store.records()
        XCTAssertFalse(records.contains { if case .hubRevision = $0.origin { true } else { false } })
        XCTAssertEqual(records.filter { if case .externalPlugin = $0.origin { true } else { false } }.map(\.id), [external.id])
        let pending = try await store.hasPendingRecovery()
        XCTAssertTrue(pending)
        let ledger = try String(contentsOf: runtime.paths.managedInstallationsDirectory.appendingPathComponent("managed-installations.json"), encoding: .utf8)
        XCTAssertTrue(ledger.contains("commitAdmitted"))
        return AdmittedCommit(compiles: pathCount("/compile"), downloads: pathCount("/download"), plans: pathCount("/deployment-plans"), receipts: pathCount("/receipts"))
    }

    private func assertCommitRecovered(_ admitted: AdmittedCommit) async throws {
        XCTAssertEqual(pathCount("/compile"), admitted.compiles)
        XCTAssertEqual(pathCount("/download"), admitted.downloads)
        XCTAssertEqual(pathCount("/deployment-plans"), admitted.plans)
        XCTAssertLessThanOrEqual(pathCount("/receipts"), admitted.receipts + 1)
        let store = ManagedInstallationStore(directory: runtime.paths.managedInstallationsDirectory)
        let records = try await store.records()
        let hub = records.filter { if case .hubRevision = $0.origin { true } else { false } }
        XCTAssertEqual(hub.count, 1)
        XCTAssertEqual(hub.first?.identity.accountID, hostedAccount)
        XCTAssertEqual(hub.first?.identity.deviceID, hostedDevice)
        XCTAssertFalse(hub.first?.receiptPending ?? true)
        XCTAssertEqual(records.filter { $0.identity == .localOnly }.map(\.slug), ["sample"])
        let pending = try await store.hasPendingRecovery()
        XCTAssertFalse(pending)
        let ledger = try String(contentsOf: runtime.paths.managedInstallationsDirectory.appendingPathComponent("managed-installations.json"), encoding: .utf8)
        XCTAssertFalse(ledger.contains("commitAdmitted"))
    }

    private func pathCount(_ fragment: String) -> Int {
        world.paths.filter { $0.contains(fragment) }.count
    }

    private func resetHostedWorld() async throws {
        InstallHTTP.install(nil)
        if let home { try? FileManager.default.removeItem(at: home) }
        try await setUp()
    }

    private func assertForeignCheckoutUntouched(_ identity: ManagedInstallationIdentity, watch: Bool, label: String) async throws {
        let original = "---\nname: review\ndescription: Review\n---\nfirst\n"
        try await seedCheckout(text: original, revisionID: hostedRevision, identity: identity)
        let skill = home.appendingPathComponent(".codex/skills/review/SKILL.md")
        let before = try Data(contentsOf: skill)
        let store = ManagedInstallationStore(directory: runtime.paths.managedInstallationsDirectory)
        let records = try await store.records()
        let record = try XCTUnwrap(records.first { if case .hubCheckout = $0.origin { true } else { false } }, label)
        XCTAssertEqual(record.identity, identity, label)
        let status = await ManagedAssetInstaller(stateDirectory: store.directory).status(record: record)
        XCTAssertEqual(status, .intact, label)
        let owned = try await store.records(identity: currentHostedIdentity)
        XCTAssertFalse(owned.contains { $0.id == record.id }, label)
        world.paths.removeAll()
        world.head = hostedNext
        world.packageText = "---\nname: review\ndescription: Review\n---\nsecond\n"
        let updated = await runForeign(watch ? ["sync", "run", "--watch"] : ["installations", "update"], watch: watch)
        XCTAssertEqual(updated.code, 0, label + "\n" + updated.stdout + updated.stderr + "\n" + world.paths.joined(separator: "\n"))
        XCTAssertEqual(try Data(contentsOf: skill), before, label)
        XCTAssertFalse(world.paths.contains { $0.contains(hostedAsset) }, label + "\n" + world.paths.joined(separator: "\n"))
    }

    private func assertForeignRevisionUntouched(_ identity: ManagedInstallationIdentity, watch: Bool, label: String) async throws {
        let installed = await run(["installations", "install", "--asset-id", hostedAsset, "--agent", "claude", "--scope", "global"])
        XCTAssertEqual(installed.code, 0, label + "\n" + installed.stdout + installed.stderr)
        let skill = home.appendingPathComponent(".claude/skills/review/SKILL.md")
        let before = try Data(contentsOf: skill)
        try rewriteInstallationIdentity(identity)
        let store = ManagedInstallationStore(directory: runtime.paths.managedInstallationsDirectory)
        let records = try await store.records()
        let record = try XCTUnwrap(records.first { if case .hubRevision = $0.origin { true } else { false } }, label)
        XCTAssertEqual(record.identity, identity, label)
        XCTAssertFalse(record.receiptPending, label)
        let status = await ManagedAssetInstaller(stateDirectory: store.directory).status(record: record)
        XCTAssertEqual(status, .intact, label)
        let owned = try await store.records(identity: currentHostedIdentity)
        XCTAssertFalse(owned.contains { $0.id == record.id }, label)
        world.paths.removeAll()
        world.head = hostedNext
        world.packageText = "---\nname: review\ndescription: Review\n---\nsecond\n"
        let updated = await runForeign(watch ? ["sync", "run", "--watch"] : ["installations", "update"], watch: watch)
        XCTAssertEqual(updated.code, 0, label + "\n" + updated.stdout + updated.stderr + "\n" + world.paths.joined(separator: "\n"))
        XCTAssertEqual(try Data(contentsOf: skill), before, label)
        XCTAssertFalse(world.paths.contains { $0.contains(hostedAsset) }, label + "\n" + world.paths.joined(separator: "\n"))
    }

    /// Rewrites only the identity dictionary. Account ids inside paths and hashes stay so a status failure cannot hide a fetch.
    private func rewriteInstallationIdentity(_ identity: ManagedInstallationIdentity) throws {
        let ledger = runtime.paths.managedInstallationsDirectory.appendingPathComponent("managed-installations.json")
        let data = try Data(contentsOf: ledger)
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var records = try XCTUnwrap(root["records"] as? [[String: Any]])
        XCTAssertFalse(records.isEmpty)
        for index in records.indices {
            var record = records[index]
            var existing = try XCTUnwrap(record["identity"] as? [String: Any])
            existing["serviceURL"] = identity.serviceURL
            existing["accountID"] = identity.accountID
            existing["deviceID"] = identity.deviceID
            record["identity"] = existing
            record["receiptPending"] = false
            records[index] = record
        }
        root["records"] = records
        let rewritten = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
        try rewritten.write(to: ledger)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: ledger.path)
    }

    private var currentHostedIdentity: ManagedInstallationIdentity {
        ManagedInstallationIdentity(serviceURL: "http://hub.test", accountID: hostedAccount, deviceID: hostedDevice)
    }

    private func runForeign(_ arguments: [String], watch: Bool) async -> CLIResult {
        let active = watch
            ? CLIRuntime.isolated(home: home, artifactTransport: PayloadTransport(bytes: artifactEnvelope), syncMaxRounds: 1)
            : runtime
        return await AgentHubCLI.run(arguments: ["--base-url", "http://hub.test", "--json"] + arguments,
            environment: ["HOME": home.path, "AGENT_HUB_TOKEN": "pat-test", "AGENT_HUB_REQUEST_ID": "hosted-test"],
            session: session, runtime: active)
    }

    private func seedCheckout(text: String, revisionID: String, identity supplied: ManagedInstallationIdentity? = nil) async throws {
        let identity = supplied ?? ManagedInstallationIdentity(serviceURL: "http://hub.test", accountID: hostedAccount, deviceID: hostedDevice)
        let asset = try decodeJSON(Asset.self, world.assetJSON(id: hostedAsset, head: revisionID, slug: "review"))
        let revision = try decodeJSON(Revision.self, world.revisionJSON(id: revisionID, text: text))
        let files = [LocalSkillCheckoutFile(relativePath: "SKILL.md", text: text, executable: false)]
        _ = try LocalSkillCheckoutStore(home: home).apply(accountID: identity.accountID, assetID: hostedAsset, slug: "review",
            revisionID: revisionID, files: files, serviceURL: identity.serviceURL)
        let alias = home.appendingPathComponent(".agent-hub/skills/\(identity.accountID)/review")
        let authorization = try ManagedInstallationAuthorization(home: home, product: .codex, useNativeGlobalDirectory: true)
        try FileManager.default.createDirectory(at: authorization.rootURL, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: authorization.rootURL.appendingPathComponent("review"), withDestinationURL: alias)
        _ = try await HubCheckoutInstaller(stateDirectory: runtime.paths.managedInstallationsDirectory)
            .adopt(identity: identity, asset: asset, revision: revision, authorization: authorization)
    }

    private func run(_ arguments: [String]) async -> CLIResult {
        await AgentHubCLI.run(arguments: ["--base-url", "http://hub.test", "--json"] + arguments,
            environment: ["HOME": home.path, "AGENT_HUB_TOKEN": "pat-test", "AGENT_HUB_REQUEST_ID": "hosted-test"],
            session: session, runtime: runtime)
    }
}

private let hostedAccount = "11111111-1111-4111-8111-111111111111"
private let hostedDevice = "66666666-6666-4666-8666-666666666666"
private let hostedAsset = "22222222-2222-4222-8222-222222222222"
private let hostedRevision = "33333333-3333-4333-8333-333333333333"
private let hostedBinding = "77777777-7777-4777-8777-777777777777"
private let hostedBindingOther = "15151515-1515-4151-8151-151515151515"
private let hostedStamp = "2026-11-22T12:00:00.000Z"
private let hostedNext = "44444444-4444-4444-8444-444444444444"
private let hostedOther = "55555555-5555-4555-8555-555555555555"
private let repairRevisionID = "46464646-4646-4464-8464-464646464646"
private let repairUploadID = "47474747-4747-4474-8474-474747474747"
private let repairJobID = "48484848-4848-4484-8484-484848484848"
private let repairForeignAsset = "56565656-5656-4565-8565-565656565656"
private let hostedLegacyBinding = "57575757-5757-4575-8575-575757575757"
private let hostedLegacySubscription = "58585858-5858-4585-8585-585858585858"

private func jsonObject(_ text: String) throws -> [String: Any] {
    try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
}

private func decodeJSON<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(json.utf8))
}
private let hostedInstant = Date(timeIntervalSince1970: 1_893_456_000)

private final class InstallWorld: @unchecked Sendable {
    let digest: String
    var createdBinding = false
    var nativeBindings: [(asset: String, id: String, product: String)] = []
    var lastBinding = hostedBinding
    var paths: [String] = []
    var head = hostedRevision
    var packageText = "---\nname: review\ndescription: 中文正式安装\n---\nbody\n"
    var invocation = "modelSelectable"
    var invocationAfterFirstReceipt: String?
    var legacyConflict = false
    var legacyResolved = false
    var legacyPutCount = 0
    var failSharedPlan = false
    var uploadCount = 0
    var putCount = 0
    var finalizeCount = 0
    var finalizeFailuresRemaining = 0
    var repaired = false
    private var capturedContent: String?
    private var uploadBase: String?
    private var uploadDigest: String?
    private var uploadByteLength = 1
    private var uploadFileCount = 1
    var failReceipt = false
    var failRevision = false
    var failOther = false
    init(digest: String) { self.digest = digest }

    func response(method: String, path: String, body: [String: Any]) -> (Int, String) {
        paths.append(method + " " + path)
        if path == "/api/v1/me" {
            return (200, #"{"account":{"id":"\#(hostedAccount)","displayName":null,"createdAt":"\#(hostedStamp)"},"devices":[{"id":"\#(hostedDevice)","userId":"\#(hostedAccount)","name":"cli-mac","credentialId":null,"lastSeenAt":null,"createdAt":"\#(hostedStamp)"}]}"#)
        }
        if path == "/api/v1/assets/\(hostedOther)" {
            if failOther { return (409, #"{"error":{"code":"CONFLICT","message":"other asset refused","details":null}}"#) }
            return (200, assetJSON(id: hostedOther, head: hostedRevision, slug: "review"))
        }
        if path == "/api/v1/assets/\(hostedAsset)" { return (200, assetJSON(id: hostedAsset, head: head, slug: "review")) }
        if path == "/api/v1/installation-readiness" { return (200, readinessJSON) }
        if method == "GET", path == "/api/v1/assets/\(hostedAsset)/revisions" {
            let items = repaired ? publishedRevisionJSON() : ""
            return (200, #"{"items":[\#(items)],"nextCursor":null}"#)
        }
        if method == "GET", path.contains("/revisions/") {
            if failRevision { return (409, #"{"error":{"code":"CONFLICT","message":"revision unavailable","details":null}}"#) }
            let id = path.split(separator: "/").last.map(String.init) ?? head
            if id == repairRevisionID, repaired { return (200, publishedRevisionJSON()) }
            let asset = path.contains(hostedOther) ? hostedOther : hostedAsset
            return (200, revisionJSON(asset: asset, id: id, text: packageText))
        }
        if method == "POST", path == "/api/v1/uploads" {
            uploadCount += 1
            uploadBase = body["baseRevisionId"] as? String
            uploadDigest = body["contentDigest"] as? String
            if let bytes = body["byteLength"] as? Int { uploadByteLength = bytes }
            if let files = body["fileCount"] as? Int { uploadFileCount = files }
            if let content = body["content"], JSONSerialization.isValidJSONObject(content),
               let data = try? JSONSerialization.data(withJSONObject: content) {
                capturedContent = String(decoding: data, as: UTF8.self)
            }
            return (201, createUploadJSON())
        }
        if method == "PUT", path == "/upload-bytes" {
            putCount += 1
            return (200, "{}")
        }
        if method == "GET", path == "/api/v1/uploads/\(repairUploadID)" {
            return (200, uploadSessionJSON())
        }
        if method == "POST", path == "/api/v1/uploads/\(repairUploadID)/finalize" {
            finalizeCount += 1
            if finalizeFailuresRemaining > 0 {
                finalizeFailuresRemaining -= 1
                return (500, #"{"error":{"code":"UNAVAILABLE","message":"finalize failed","details":null}}"#)
            }
            repaired = true
            head = repairRevisionID
            return (200, repairJobJSON())
        }
        if path == "/api/v1/jobs/\(repairJobID)" { return (200, repairJobJSON()) }
        if path == "/api/v1/devices/\(hostedDevice)/desired-state" { return (200, desiredJSON) }
        if method == "POST", path == "/api/v1/bindings" {
            let asset = body["assetId"] as? String ?? hostedAsset
            let product = ((body["targets"] as? [[String: Any]])?.first?["product"] as? String) ?? "claude"
            lastBinding = asset == hostedOther || product == "codex" ? hostedBindingOther : hostedBinding
            if !nativeBindings.contains(where: { $0.asset == asset && $0.product == product }) {
                nativeBindings.append((asset: asset, id: lastBinding, product: product))
            }
            createdBinding = true
            return (200, bindingJSON(asset: asset, id: lastBinding, product: product))
        }
        if method == "PUT", path == "/api/v1/devices/\(hostedDevice)/subscriptions/\(hostedLegacyBinding)" {
            legacyPutCount += 1
            legacyResolved = true
            return (200, legacySubscriptionJSON(active: false))
        }
        if method == "PUT", path.contains("/agent-profiles/") { return (200, profileJSON) }
        if method == "POST", path.hasSuffix("/compile") { return (200, jobJSON) }
        if path == "/api/v1/jobs/12121212-1212-4121-8121-121212121212" { return (200, jobJSON) }
        if method == "GET", path == "/api/v1/assets" { return (200, #"{"items":[],"nextCursor":null}"#) }
        if method == "POST", path == "/api/v1/deployment-plans" { return plan(body) }
        if path.contains("/download") { return (200, ticketJSON) }
        if path.hasSuffix("/begin") { return begin() }
        if path.hasSuffix("/receipts") {
            if failReceipt { return (500, #"{"error":{"code":"NETWORK","message":"receipt offline","details":null}}"#) }
            if let next = invocationAfterFirstReceipt {
                invocation = next
                invocationAfterFirstReceipt = nil
            }
            return (200, receiptJSON(body))
        }
        return (500, #"{"error":{"code":"UNAVAILABLE","message":"unhandled \#(method) \#(path)","details":null}}"#)
    }

    private var desiredJSON: String {
        var bindingValues = nativeBindings.map { bindingJSON(asset: $0.asset, id: $0.id, product: $0.product) }
        var subscriptionValues = nativeBindings.map { subscriptionJSON(binding: $0.id) }
        if legacyConflict && !legacyResolved {
            bindingValues.append(legacyBindingJSON)
            subscriptionValues.append(legacySubscriptionJSON(active: true))
        }
        let bindings = bindingValues.joined(separator: ",")
        let subscriptions = subscriptionValues.joined(separator: ",")
        return #"{"deviceId":"\#(hostedDevice)","cursor":"1","generatedAt":"\#(hostedStamp)","bindings":[\#(bindings)],"subscriptions":[\#(subscriptions)],"deviceProjects":[],"agentProfiles":[\#(profileJSON)],"artifacts":[]}"#
    }

    private func plan(_ body: [String: Any]) -> (Int, String) {
        let logicalRoot = (body["logicalPath"] as? [String: Any])?["root"] as? String
        if logicalRoot == "agentsUserSkills", legacyConflict && !legacyResolved {
            return (409, #"{"error":{"code":"TARGET_PATH_CONFLICT","message":"legacy subscription requires review","details":null}}"#)
        }
        if logicalRoot == "agentsUserSkills", failSharedPlan {
            return (409, #"{"error":{"code":"CONFLICT","message":"shared plan refused","details":null}}"#)
        }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard let data = try? Data(contentsOf: root.appendingPathComponent("tests/fixtures/contract/deployment-plan.json")),
              var object = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["value"] as? [String: Any] else {
            return (500, #"{"error":{"code":"UNAVAILABLE","message":"fixture","details":null}}"#)
        }
        object["expiresAt"] = ISO8601DateFormatter().string(from: hostedInstant.addingTimeInterval(600))
        object["deviceId"] = hostedDevice
        object["localInstanceId"] = body["localInstanceId"] as? String ?? hostedDevice
        object["targetGroupId"] = body["targetGroupId"] as? String ?? "tg-install"
        object["localMappingGeneration"] = body["localMappingGeneration"] as? String ?? "0"
        object["rootIdentityDigest"] = body["rootIdentityDigest"] as? String ?? object["rootIdentityDigest"]
        let readers = (body["discoveredReaders"] as? [Any])?.compactMap { $0 as? String } ?? []
        let other = readers.contains("codex") || logicalRoot == "agentsUserSkills"
        let owner = other ? hostedBindingOther : hostedBinding
        let resolved = head
        var owners = object["ownerSet"] as! [[String: Any]]
        owners = [owners[0]]
        owners[0]["ownerId"] = owner
        owners[0]["resolvedRevisionId"] = resolved
        object["ownerSet"] = owners
        if let decoded = try? JSONDecoder().decode([OwnerSetMember].self, from: JSONSerialization.data(withJSONObject: owners)) {
            object["ownerSetDigest"] = OwnerSetCanonical.hex(decoded.map {
                .init(ownerId: $0.ownerId.raw, generation: $0.generation.raw, resolvedRevisionId: $0.resolvedRevisionId.raw, digest: $0.digest.raw, semantics: $0.semantics)
            })
        }
        var operation = (object["operations"] as! [[String: Any]])[0]
        operation["kind"] = "replaceManagedDirectory"
        operation["logicalPath"] = body["logicalPath"] as Any
        operation["expectedExistingState"] = body["expectedExistingState"] as Any
        operation["outputDigest"] = digest
        operation["ownerIds"] = [owner]
        operation["artifactId"] = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
        operation["adapterDigest"] = String(repeating: "d", count: 64)
        object["operations"] = [operation]
        var generations = object["generations"] as! [String: Any]
        generations["bindings"] = [["id": owner, "generation": "3"]]
        object["generations"] = generations
        self.planObject = object
        let encoded = String(decoding: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), as: UTF8.self)
        return (200, encoded)
    }

    private func begin() -> (Int, String) {
        let plan = planObject ?? [:]
        let response: [String: Any] = ["attemptId": "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee", "planId": plan["id"] as? String ?? "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
            "acceptedGenerationSnapshot": plan["generations"] as Any, "startBefore": ISO8601DateFormatter().string(from: hostedInstant.addingTimeInterval(600)), "phase": "accepted"]
        return (200, String(decoding: (try? JSONSerialization.data(withJSONObject: response)) ?? Data(), as: UTF8.self))
    }

    private var planObject: [String: Any]?
    private func bindingJSON(asset: String, id: String, product: String) -> String {
        #"{"id":"\#(id)","assetId":"\#(asset)","scope":"user","projectId":null,"targets":[{"product":"\#(product)","surface":"user","nativeEntry":"native-skill-directory"}],"revisionSelector":{"kind":"followLatest","revisionId":null},"enabled":true,"generation":"1","requiredSemantics":null,"createdAt":"\#(hostedStamp)","updatedAt":"\#(hostedStamp)"}"#
    }
    private func subscriptionJSON(binding: String) -> String {
        let id = binding == hostedBindingOther ? "16161616-1616-4161-8161-161616161616" : "88888888-8888-4888-8888-888888888888"
        return #"{"id":"\#(id)","deviceId":"\#(hostedDevice)","bindingId":"\#(binding)","localInstanceIds":["\#(hostedDevice)"],"enabled":true,"generation":"1","tombstonedAt":null,"updatedAt":"\#(hostedStamp)"}"#
    }
    private var legacyBindingJSON: String {
        let targets = ["claude", "codex", "grok", "antigravity"].map {
            #"{"product":"\#($0)","surface":"user","nativeEntry":"skill"}"#
        }.joined(separator: ",")
        return #"{"id":"\#(hostedLegacyBinding)","assetId":"\#(hostedAsset)","scope":"user","projectId":null,"targets":[\#(targets)],"revisionSelector":{"kind":"pinned","revisionId":"\#(hostedRevision)"},"enabled":true,"generation":"1","requiredSemantics":null,"createdAt":"\#(hostedStamp)","updatedAt":"\#(hostedStamp)"}"#
    }
    private func legacySubscriptionJSON(active: Bool) -> String {
        let instances = active ? "[\"\(hostedDevice)\"]" : "[]"
        return #"{"id":"\#(hostedLegacySubscription)","deviceId":"\#(hostedDevice)","bindingId":"\#(hostedLegacyBinding)","localInstanceIds":\#(instances),"enabled":\#(active),"generation":"\#(active ? "1" : "2")","tombstonedAt":null,"updatedAt":"\#(hostedStamp)"}"#
    }
    private var profileJSON: String {
        #"{"id":"99999999-9999-4999-8999-999999999999","deviceId":"\#(hostedDevice)","product":"claude","surface":"cli","version":"unknown","adapterVersion":"2026-11-22","generation":"1","support":"native","evidence":[],"runtimeVerified":false,"capabilitiesDigest":null,"createdAt":"\#(hostedStamp)","updatedAt":"\#(hostedStamp)"}"#
    }
    private var jobJSON: String {
        #"{"id":"12121212-1212-4121-8121-121212121212","userId":"\#(hostedAccount)","type":"compile","status":"succeeded","payload":{},"attempts":1,"runAt":"\#(hostedStamp)","leaseId":null,"lastError":null,"createdAt":"\#(hostedStamp)","updatedAt":"\#(hostedStamp)"}"#
    }
    private var ticketJSON: String {
        #"{"artifactId":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","revisionId":"\#(head)","url":"https://objects.example/verified","digest":"\#(digest)","expiresAt":"\#(ISO8601DateFormatter().string(from: hostedInstant.addingTimeInterval(600)))"}"#
    }
    private var readinessJSON: String {
        #"{"protocolVersion":1,"adapterVersion":"2026-11-22","exactRevisionCompile":true,"nativeSkillEntry":"native-skill-directory","nativeSkillTargets":[{"product":"claude","scope":"user","logicalRoot":"claudeUserSkills","deploymentEnabled":true,"profileVersion":"fixture"},{"product":"codex","scope":"user","logicalRoot":"agentsUserSkills","deploymentEnabled":true,"profileVersion":"fixture"}]}"#
    }
    func assetJSON(id: String, head: String, slug: String) -> String {
        #"{"id":"\#(id)","kind":"skill","slug":"\#(slug)","title":"Review","description":null,"tags":[],"favorite":false,"headRevisionId":"\#(head)","source":null,"createdAt":"\#(hostedStamp)","updatedAt":"\#(hostedStamp)"}"#
    }
    func revisionJSON(asset: String = hostedAsset, id: String, text: String) -> String {
        let bytes = Data(text.utf8)
        let fileDigest = HubDigest.sha256Hex(bytes)
        let escaped = text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: "\\n")
        let content = #"{"kind":"skill","description":"Review","requiredSemantics":{"invocation":"\#(invocation)","toolAuthorization":false,"subAgent":false,"dynamicPreprocess":false},"optionalExtensions":[],"files":[{"relativePath":"SKILL.md","byteLength":\#(bytes.count),"digest":"\#(fileDigest)","mediaType":"text/markdown","executable":false,"text":"\#(escaped)"}]}"#
        return #"{"id":"\#(id)","assetId":"\#(asset)","kind":"skill","baseRevisionId":null,"contentDigest":"\#(fileDigest)","sourceObjectKey":null,"manifest":[],"content":\#(content),"createdAt":"\#(hostedStamp)"}"#
    }
    private func uploadSessionJSON() -> String {
        let digest = uploadDigest ?? String(repeating: "a", count: 64)
        let base = uploadBase ?? hostedRevision
        return #"{"id":"\#(repairUploadID)","userId":"\#(hostedAccount)","state":"open","baseRevisionId":"\#(base)","contentDigest":"\#(digest)","byteLength":\#(uploadByteLength),"fileCount":\#(uploadFileCount),"expiresAt":"2027-01-01T00:00:00.000Z","createdAt":"\#(hostedStamp)"}"#
    }
    private func createUploadJSON() -> String {
        let put = #"{"method":"PUT","url":"http://hub.test/upload-bytes","expiresAt":"2027-01-01T00:00:00.000Z","contentType":"application/octet-stream"}"#
        return #"{"upload":\#(uploadSessionJSON()),"put":\#(put)}"#
    }
    private func repairJobJSON() -> String {
        #"{"id":"\#(repairJobID)","userId":"\#(hostedAccount)","type":"verify_upload","status":"succeeded","payload":{},"attempts":1,"runAt":"\#(hostedStamp)","leaseId":null,"lastError":null,"createdAt":"\#(hostedStamp)","updatedAt":"\#(hostedStamp)"}"#
    }
    private func publishedRevisionJSON() -> String {
        let content = capturedContent ?? "{}"
        let digest = uploadDigest ?? String(repeating: "b", count: 64)
        return #"{"id":"\#(repairRevisionID)","assetId":"\#(hostedAsset)","kind":"skill","baseRevisionId":"\#(hostedRevision)","contentDigest":"\#(digest)","sourceObjectKey":"objects/repair","manifest":[],"content":\#(content),"createdAt":"\#(hostedStamp)"}"#
    }
    private func receiptJSON(_ body: [String: Any]) -> String {
        let id = body["id"] as? String ?? "abababab-abab-4aba-8aba-abababababab"
        let plan = body["planId"] as? String ?? "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
        let operation = body["operationId"] as? String ?? "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
        let attempt = body["attemptId"] as? String ?? "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"
        let group = body["groupId"] as? String ?? "tg-install"
        let owner = body["ownerSetDigest"] as? String ?? String(repeating: "a", count: 64)
        let output = body["outputDigest"] as? String ?? digest
        return #"{"id":"\#(id)","planId":"\#(plan)","operationId":"\#(operation)","attemptId":"\#(attempt)","phase":"filesApplied","groupId":"\#(group)","ownerSetDigest":"\#(owner)","outputDigest":"\#(output)","fileHashes":[],"managementState":"bound","discoveryState":"expectedVisible","discoverySource":"native-skill-directory","runtimeState":"notVerified","error":null,"appliedAt":"\#(hostedStamp)","ownershipBaseline":null,"transactionPreimage":null}"#
    }
}

private struct PayloadTransport: BoundedHTTPTransport {
    let bytes: Data
    func read(_ request: URLRequest, budget: HTTPReadBudget) async throws -> BoundedHTTPResponse {
        .init(data: bytes, response: HTTPURLResponse(url: request.url ?? URL(string: "https://objects.example/verified")!, statusCode: 200, httpVersion: nil, headerFields: nil)!, receivedBytes: bytes.count)
    }
}

private final class InstallHTTP: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var world: InstallWorld?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    static func install(_ world: InstallWorld?) { self.world = world }
    override func startLoading() {
        let path = request.url?.path ?? ""
        let method = request.httpMethod ?? "GET"
        let body = jsonBody(request)
        let stub = Self.world?.response(method: method, path: path, body: body) ?? (500, #"{"error":{"code":"UNAVAILABLE","message":"no world","details":null}}"#)
        let http = HTTPURLResponse(url: request.url ?? URL(string: "http://hub.test")!, statusCode: stub.0, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(stub.1.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private func jsonBody(_ request: URLRequest) -> [String: Any] {
    let data: Data
    if let body = request.httpBody, !body.isEmpty { data = body }
    else if let stream = request.httpBodyStream {
        stream.open()
        defer { stream.close() }
        var collected = Data()
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let count = stream.read(buffer, maxLength: 4096)
            if count <= 0 { break }
            collected.append(buffer, count: count)
        }
        data = collected
    } else { data = Data() }
    return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
}
