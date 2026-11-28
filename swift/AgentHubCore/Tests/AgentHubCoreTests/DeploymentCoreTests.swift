import AgentHubContract
@testable import AgentHubCore
import Darwin
import FileBackend
import Foundation
import XCTest

final class DeploymentCoreTests: XCTestCase {
    private let ownerA = "77777777-7777-4777-8777-777777777777"
    private let ownerB = "15151515-1515-4151-8151-151515151515"
    private let revisionA = "33333333-3333-4333-8333-333333333333"
    private let revisionB = "44444444-4444-4444-8444-444444444444"
    private let semantics = "{\"invocation\":\"userOnly\",\"toolAuthorization\":false,\"subAgent\":false,\"dynamicPreprocess\":false}"
    private var trash: [URL] = []

    override func tearDown() {
        CompilerGate.testingProfiles = nil
        for url in trash {
            try? FileManager.default.removeItem(at: url)
        }
        trash = []
    }

    func testDiscoveryReportsIdentityAndDoesNotLeaveTheTempRoots() throws {
        let world = try makeWorld()
        let command = Data("command-body".utf8)
        let skill = Data("skill-body".utf8)
        let commands = world.layout.anchorDirectory(for: .claudeProjectCommands)
        let package = world.layout.anchorDirectory(for: .agentsProjectSkills).appendingPathComponent("ah-demo", isDirectory: true)
        try FileManager.default.createDirectory(at: commands, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try command.write(to: commands.appendingPathComponent("ah-review.md"))
        try skill.write(to: package.appendingPathComponent("SKILL.md"))
        try Data("do-not-own".utf8).write(to: world.project.appendingPathComponent("CLAUDE.md"))
        let linkDirectory = world.layout.anchorDirectory(for: .claudeProjectSkillLink)
        try FileManager.default.createDirectory(at: linkDirectory, withIntermediateDirectories: true)
        let link = linkDirectory.appendingPathComponent("ah-demo")
        XCTAssertEqual(Darwin.symlink("../../.agents/skills/ah-demo", link.path), 0)
        let decoy = world.root.appendingPathComponent("decoy/.claude/commands", isDirectory: true)
        try FileManager.default.createDirectory(at: decoy, withIntermediateDirectories: true)
        try Data("outside".utf8).write(to: decoy.appendingPathComponent("nope.md"))

        let report = try AgentDiscovery(layout: world.layout).discover()
        let commandNode = try XCTUnwrap(report.nodes.first { $0.logicalRoot == "claudeProjectCommands" && $0.relativePath == "ah-review.md" })
        XCTAssertEqual(commandNode.kind, "file")
        XCTAssertEqual(commandNode.sha256, ContentDigest.bytes(command))
        XCTAssertGreaterThan(commandNode.inode, 0)
        let skillNode = try XCTUnwrap(report.nodes.first { $0.relativePath == "ah-demo/SKILL.md" })
        let linkNode = try XCTUnwrap(report.nodes.first { $0.logicalRoot == "claudeProjectSkillLink" && $0.relativePath == "ah-demo" })
        XCTAssertEqual(linkNode.kind, "symlink")
        XCTAssertEqual(linkNode.linkTarget, "../../.agents/skills/ah-demo")
        XCTAssertFalse(linkNode.linkTarget?.hasPrefix("/") ?? true)
        XCTAssertEqual(linkNode.sha256, ContentDigest.text("../../.agents/skills/ah-demo"))
        XCTAssertNotEqual(linkNode.sha256, skillNode.sha256)
        XCTAssertNotEqual(linkNode.inode, skillNode.inode)
        XCTAssertFalse(report.nodes.contains { $0.relativePath == "CLAUDE.md" || $0.relativePath == "nope.md" })
        XCTAssertFalse(report.rootIdentityDigest.isEmpty)

        let realHome = DiscoveryLayout(projectRoot: world.project, homeRoot: URL(fileURLWithPath: NSHomeDirectory()))
        XCTAssertThrowsError(try AgentDiscovery(layout: realHome).discover())
    }

    func testProductEntryRefusesClosedGateWithoutWriting() async throws {
        let world = try makeWorld()
        try await prepareState(world)
        let bytes = Data("command-body".utf8)
        let plan = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: ContentDigest.bytes(bytes))],
            operations: [fileOperation(relative: "ah-review.md", root: "claudeProjectCommands", bytes: bytes, owners: [ownerA])]
        )
        let before = try fingerprint(world.project)
        let outcome = DeploymentCore(stateDirectory: world.state).apply(
            plan: plan,
            context: context(world)
        )
        XCTAssertEqual(outcome.status, "refused")
        XCTAssertEqual(outcome.code, "PRECONDITION_FAILED")
        XCTAssertFalse(outcome.profileDeployable)
        XCTAssertTrue(outcome.message.contains("No file is written"))
        XCTAssertTrue(outcome.message.contains("stay closed"))
        XCTAssertTrue(outcome.message.contains("SKILL.md"))
        XCTAssertEqual(try fingerprint(world.project), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: world.layout.anchorDirectory(for: .claudeProjectCommands).appendingPathComponent("ah-review.md").path))
    }

    func testApplyIfOpenRefusesClosedGateWithoutWriting() async throws {
        let world = try makeWorld()
        try await prepareState(world)
        let bytes = Data("command-body".utf8)
        let plan = try commandPlan(world, bytes: bytes)
        let core = DeploymentCore(stateDirectory: world.state)
        let before = try fingerprints(world)
        CompilerGate.testingProfiles = nil
        XCTAssertEqual(CompilerGate.deployableProfiles, CompilerGate.skillProfiles)
        XCTAssertFalse(CompilerGate.allows(plan: plan))
        let opened = try await core.applyIfOpen(plan: plan, context: context(world), payloads: [payload(bytes)])
        let applied = core.apply(plan: plan, context: context(world))
        XCTAssertEqual(opened, applied)
        XCTAssertEqual(opened.status, "refused")
        XCTAssertEqual(opened.code, "PRECONDITION_FAILED")
        XCTAssertFalse(opened.profileDeployable)
        XCTAssertTrue(opened.filesWritten.isEmpty)
        XCTAssertTrue(opened.message.contains("No file is written"))
        XCTAssertTrue(opened.message.contains("stay closed"))
        XCTAssertEqual(try fingerprints(world), before)
        CompilerGate.testingProfiles = []
        XCTAssertFalse(CompilerGate.allows(plan: plan))
        let emptyList = try await core.applyIfOpen(plan: plan, context: context(world), payloads: [payload(bytes)])
        XCTAssertEqual(emptyList, applied)
        XCTAssertEqual(try fingerprints(world), before)
        CompilerGate.testingProfiles = nil
    }

    func testApplyIfOpenWritesTempFileOnlyWhenTestingProfileMatches() async throws {
        let world = try makeWorld()
        try await prepareState(world)
        let bytes = Data("command-body".utf8)
        let plan = try commandPlan(world, bytes: bytes)
        let homeBefore = try fingerprint(world.home)
        let stateBefore = try fingerprint(world.state)
        let url = world.layout.anchorDirectory(for: .claudeProjectCommands).appendingPathComponent("ah-review.md")
        CompilerGate.testingProfiles = ["claude:command"]
        defer { CompilerGate.testingProfiles = nil }
        XCTAssertEqual(CompilerGate.deployableProfiles, CompilerGate.skillProfiles)
        XCTAssertTrue(CompilerGate.deployableProfiles.contains("claude:skill"))
        XCTAssertFalse(CompilerGate.deployableProfiles.contains("claude:command"))
        XCTAssertTrue(CompilerGate.allows(plan: plan))
        let product = DeploymentCore(stateDirectory: world.state).apply(plan: plan, context: context(world))
        XCTAssertEqual(product.status, "refused")
        XCTAssertEqual(product.code, "PRECONDITION_FAILED")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(try fingerprint(world.state), stateBefore)
        let outcome = try await DeploymentCore(stateDirectory: world.state).applyIfOpen(
            plan: plan,
            context: context(world),
            payloads: [payload(bytes)]
        )
        XCTAssertEqual(outcome.status, "filesApplied", outcome.message)
        XCTAssertNil(outcome.code)
        XCTAssertFalse(outcome.profileDeployable)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(try fingerprint(world.home), homeBefore)
        XCTAssertEqual(CompilerGate.deployableProfiles, CompilerGate.skillProfiles)
        XCTAssertTrue(url.path.hasPrefix(world.root.path))
    }

    func testOfficialSkillProfilesWriteSharedPackageOnlyInTemp() async throws {
        let world = try makeWorld()
        try await prepareState(world)
        let bytes = Data("skill-body".utf8)
        let shared = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: ContentDigest.bytes(bytes))],
            operations: [fileOperation(relative: "ah-demo", root: "agentsProjectSkills", bytes: bytes, owners: [ownerA])]
        )
        let mixed = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: ContentDigest.bytes(bytes))],
            operations: [
                fileOperation(relative: "ah-demo", root: "agentsProjectSkills", bytes: bytes, owners: [ownerA]),
                fileOperation(
                    relative: "ah-review.md",
                    root: "claudeProjectCommands",
                    bytes: bytes,
                    owners: [ownerA],
                    operationId: "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
                ),
            ]
        )
        CompilerGate.testingProfiles = nil
        XCTAssertTrue(CompilerGate.allows(plan: shared))
        XCTAssertFalse(CompilerGate.allows(plan: mixed))
        let homeBefore = try fingerprint(world.home)
        let url = world.layout.anchorDirectory(for: .agentsProjectSkills).appendingPathComponent("ah-demo")
        let outcome = try await DeploymentCore(stateDirectory: world.state).applyIfOpen(
            plan: shared,
            context: context(world),
            payloads: [payload(bytes)]
        )
        XCTAssertEqual(outcome.status, "filesApplied", outcome.message)
        XCTAssertNil(outcome.code)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(try fingerprint(world.home), homeBefore)
        XCTAssertTrue(url.path.hasPrefix(world.root.path))
        let refused = try await DeploymentCore(stateDirectory: world.state).applyIfOpen(
            plan: mixed,
            context: context(world),
            payloads: [payload(bytes)]
        )
        XCTAssertEqual(refused.status, "refused")
        XCTAssertEqual(refused.code, "PRECONDITION_FAILED")
        XCTAssertTrue(refused.filesWritten.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: world.layout.anchorDirectory(for: .claudeProjectCommands).appendingPathComponent("ah-review.md").path))
    }

    func testApplyIfOpenRefusesUnlistedProfilesWithoutWriting() async throws {
        let world = try makeWorld()
        try await prepareState(world)
        let bytes = Data("command-body".utf8)
        let command = try commandPlan(world, bytes: bytes)
        let mixed = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: ContentDigest.bytes(bytes))],
            operations: [
                fileOperation(relative: "ah-review.md", root: "claudeProjectCommands", bytes: bytes, owners: [ownerA]),
                fileOperation(
                    relative: "ah-review.md",
                    root: "claudeProjectRules",
                    bytes: bytes,
                    owners: [ownerA],
                    operationId: "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
                ),
            ]
        )
        let shared = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: ContentDigest.bytes(bytes))],
            operations: [fileOperation(relative: "ah-demo", root: "agentsProjectSkills", bytes: bytes, owners: [ownerA])]
        )
        let unknown = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: ContentDigest.bytes(bytes))],
            operations: [fileOperation(relative: "ah-review.md", root: "notAProductRoot", bytes: bytes, owners: [ownerA])]
        )
        let preset = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: ContentDigest.bytes(bytes))],
            operations: [fileOperation(relative: "4", root: "codexUserPresetSlot", bytes: bytes, owners: [ownerA])]
        )
        let link = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: ContentDigest.bytes(bytes))],
            operations: [fileOperation(relative: "ah-demo", root: "claudeProjectSkillLink", bytes: bytes, owners: [ownerA])]
        )
        let before = try fingerprints(world)
        let core = DeploymentCore(stateDirectory: world.state)
        defer { CompilerGate.testingProfiles = nil }

        CompilerGate.testingProfiles = ["grok:command"]
        XCTAssertFalse(CompilerGate.allows(plan: command))
        let wrong = try await core.applyIfOpen(plan: command, context: context(world), payloads: [payload(bytes)])
        XCTAssertEqual(wrong, core.apply(plan: command, context: context(world)))

        CompilerGate.testingProfiles = ["claude:command"]
        XCTAssertFalse(CompilerGate.allows(plan: mixed))
        let partial = try await core.applyIfOpen(plan: mixed, context: context(world), payloads: [])
        XCTAssertEqual(partial.status, "refused")
        XCTAssertEqual(partial.code, "PRECONDITION_FAILED")
        XCTAssertTrue(partial.filesWritten.isEmpty)

        CompilerGate.testingProfiles = ["claude:skill"]
        XCTAssertFalse(CompilerGate.allows(plan: shared))
        let onlyClaude = try await core.applyIfOpen(plan: shared, context: context(world), payloads: [payload(bytes)])
        XCTAssertEqual(onlyClaude.code, "PRECONDITION_FAILED")
        XCTAssertTrue(onlyClaude.filesWritten.isEmpty)
        CompilerGate.testingProfiles = CompilerGate.skillProfiles
        XCTAssertTrue(CompilerGate.allows(plan: shared))
        XCTAssertFalse(CompilerGate.allows(plan: unknown))
        let unknownOutcome = try await core.applyIfOpen(plan: unknown, context: context(world), payloads: [])
        XCTAssertEqual(unknownOutcome.code, "PRECONDITION_FAILED")

        CompilerGate.testingProfiles = ["codex:command"]
        XCTAssertTrue(CompilerGate.allows(plan: preset))
        CompilerGate.testingProfiles = ["codex:prompt"]
        XCTAssertFalse(CompilerGate.allows(plan: preset))
        CompilerGate.testingProfiles = ["claude:skill"]
        XCTAssertTrue(CompilerGate.allows(plan: link))
        CompilerGate.testingProfiles = ["claude:command", "claude:rule"]
        XCTAssertTrue(CompilerGate.allows(plan: mixed))
        CompilerGate.testingProfiles = nil
        XCTAssertFalse(CompilerGate.allows(plan: command))
        XCTAssertTrue(CompilerGate.allows(plan: link))
        XCTAssertTrue(CompilerGate.allows(plan: shared))
        XCTAssertFalse(CompilerGate.allows(plan: preset))
        XCTAssertEqual(CompilerGate.deployableProfiles, CompilerGate.skillProfiles)
        XCTAssertEqual(CompilerGate.profileKey(for: .known(.catpawUserSkills)), "catpaw:skill")
        XCTAssertEqual(CompilerGate.profileKey(for: .known(.catpawProjectSkills)), "catpaw:skill")
        XCTAssertEqual(CompilerGate.profileKey(for: .known(.agentsUserSkills)), CompilerGate.sharedSkillKey)
        XCTAssertEqual(try fingerprints(world), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: world.layout.anchorDirectory(for: .agentsProjectSkills).appendingPathComponent("ah-demo").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: world.layout.anchorDirectory(for: .claudeProjectCommands).appendingPathComponent("ah-review.md").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: world.layout.anchorDirectory(for: .claudeProjectRules).appendingPathComponent("ah-review.md").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: world.layout.anchorDirectory(for: .claudeProjectSkillLink).appendingPathComponent("ah-demo").path))
    }

    func testBeginRejectionExpiryAndRootChangeDoNotWrite() async throws {
        let world = try makeWorld()
        try await prepareState(world)
        let url = try seed(world, "keep-me")
        let bytes = Data("next".utf8)
        let plan = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: ContentDigest.bytes(bytes))],
            operations: [fileOperation(relative: "ah-review.md", root: "claudeProjectCommands", bytes: bytes, owners: [ownerA])]
        )
        let core = DeploymentCore(stateDirectory: world.state)
        var stale = context(world)
        stale.begin = .stalePlan("server returned STALE_PLAN")
        var outcome = try await core.applyFixture(plan: plan, context: stale, payloads: [payload(bytes)])
        XCTAssertEqual(outcome.code, "STALE_PLAN")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "keep-me")

        var failed = context(world)
        failed.begin = .preconditionFailed("server returned PRECONDITION_FAILED")
        outcome = try await core.applyFixture(plan: plan, context: failed, payloads: [payload(bytes)])
        XCTAssertEqual(outcome.code, "PRECONDITION_FAILED")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "keep-me")

        let expired = context(world, now: Date(timeIntervalSince1970: 1_900_000_000))
        let expiredPlan = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: ContentDigest.bytes(bytes))],
            operations: [fileOperation(relative: "ah-review.md", root: "claudeProjectCommands", bytes: bytes, owners: [ownerA])],
            expiresAt: "2020-01-01T00:00:00Z"
        )
        outcome = try await core.applyFixture(plan: expiredPlan, context: expired, payloads: [payload(bytes)])
        XCTAssertEqual(outcome.code, "STALE_PLAN")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "keep-me")

        let outside = world.root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let moved = world.root.appendingPathComponent("project.real")
        XCTAssertEqual(Darwin.rename(world.project.path, moved.path), 0)
        XCTAssertEqual(Darwin.symlink(moved.path, world.project.path), 0)
        outcome = try await core.applyFixture(plan: plan, context: context(world), payloads: [payload(bytes)])
        XCTAssertEqual(outcome.code, "ROOT_IDENTITY_CHANGED")
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("ah-review.md").path))
    }

    func testPinnedAndFollowConflictKeepsTheOriginalFile() async throws {
        let world = try makeWorld()
        try await prepareState(world)
        let url = try seed(world, "original")
        let bytes = Data("v2".utf8)
        let plan = try makePlan(
            world: world,
            owners: [
                owner(ownerA, digest: ContentDigest.bytes(Data("v1".utf8)), revision: revisionA),
                owner(ownerB, digest: ContentDigest.bytes(bytes), revision: revisionB),
            ],
            operations: [fileOperation(relative: "ah-review.md", root: "claudeProjectCommands", bytes: bytes, owners: [ownerA, ownerB])]
        )
        let outcome = try await DeploymentCore(stateDirectory: world.state).applyFixture(
            plan: plan,
            context: context(world),
            payloads: [payload(bytes)]
        )
        XCTAssertEqual(outcome.code, "TARGET_PATH_CONFLICT")
        XCTAssertEqual(outcome.filesWritten, [])
        XCTAssertFalse(outcome.profileDeployable)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "original")
    }

    func testSharedOwnersAdvanceTogetherInOneWrite() async throws {
        let world = try makeWorld()
        try await prepareState(world)
        let bytes = Data("shared-v2".utf8)
        let digest = ContentDigest.bytes(bytes)
        let plan = try makePlan(
            world: world,
            owners: [
                owner(ownerA, digest: digest, generation: "3"),
                owner(ownerB, digest: digest, generation: "4", revision: revisionB),
            ],
            operations: [fileOperation(relative: "ah-review.md", root: "claudeProjectCommands", bytes: bytes, owners: [ownerA, ownerB])]
        )
        let core = DeploymentCore(stateDirectory: world.state)
        let outcome = try await core.applyFixture(plan: plan, context: context(world), payloads: [payload(bytes)])
        XCTAssertEqual(outcome.status, "filesApplied")
        XCTAssertFalse(outcome.profileDeployable)
        XCTAssertEqual(Set(outcome.ownerIdsAdvanced), [ownerA, ownerB])
        let url = world.layout.anchorDirectory(for: .claudeProjectCommands).appendingPathComponent("ah-review.md")
        let created = try fileStat(url)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        let again = try await core.applyFixture(plan: plan, context: context(world), payloads: [payload(bytes)])
        XCTAssertEqual(again.status, "filesApplied")
        XCTAssertEqual(try fileStat(url).st_ino, created.st_ino)
        let manifest = try await LocalStateStore(directory: world.state).readManifest()
        guard case let .ready(loaded) = manifest else { return XCTFail("manifest missing") }
        XCTAssertEqual(loaded.entries.count, 1)
        XCTAssertEqual(Set(loaded.entries[0].ownerIds), [ownerA, ownerB])
        XCTAssertEqual(loaded.entries[0].ownerGenerations[ownerA], "3")
        XCTAssertEqual(loaded.entries[0].ownerGenerations[ownerB], "4")
    }

    func testReplaceConflictKeepsBothVersions() async throws {
        let world = try makeWorld()
        try await prepareState(world)
        let original = Data("VERSION-A-ONLY".utf8)
        let created = try await createCommand(world, original)
        let product = Data("VERSION-N-ONLY".utf8)
        let plan = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: ContentDigest.bytes(product))],
            operations: [try fileOperation(world: world, relative: "ah-review.md", bytes: product, owners: [ownerA], existing: original)]
        )
        var paused = context(world)
        paused.stopAfter = .staged
        let core = DeploymentCore(stateDirectory: world.state)
        let stopped = try await core.applyFixture(plan: plan, context: paused, payloads: [payload(product)])
        XCTAssertEqual(stopped.status, "interrupted")
        try overwrite(created.url, Data("VERSION-B-ONLY".utf8))
        let actions = try await core.recover(layout: world.layout, logicalRoot: .claudeProjectCommands)
        let conflict = try XCTUnwrap(actions.first { action in
            if case .conflict = action.result { return true }
            return false
        })
        guard case let .conflict(_, preserved, staged, _) = conflict.result else {
            return XCTFail("expected conflict")
        }
        let anchor = try AnchoredRoot.open(url: world.layout.anchorDirectory(for: .claudeProjectCommands))
        XCTAssertEqual(try anchor.read(relativePath: try XCTUnwrap(preserved).relativePath), Data("VERSION-B-ONLY".utf8))
        XCTAssertEqual(try anchor.read(relativePath: try XCTUnwrap(staged).relativePath), product)
        XCTAssertFalse(try anchor.exists(relativePath: "ah-review.md"))
        let manifest = try await LocalStateStore(directory: world.state).readManifest()
        guard case let .ready(loaded) = manifest else { return XCTFail("manifest") }
        XCTAssertEqual(loaded.entries[0].contentDigest, ContentDigest.bytes(original))
    }

    func testJournalRecoveryDoesNotClobberThirdVersion() async throws {
        let world = try makeWorld()
        try await prepareState(world)
        let original = Data("VERSION-A-ONLY".utf8)
        let created = try await createCommand(world, original)
        let product = Data("VERSION-N-ONLY".utf8)
        let plan = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: ContentDigest.bytes(product))],
            operations: [try fileOperation(world: world, relative: "ah-review.md", bytes: product, owners: [ownerA], existing: original)]
        )
        var paused = context(world)
        paused.stopAfter = .preserved
        let core = DeploymentCore(stateDirectory: world.state)
        let stopped = try await core.applyFixture(plan: plan, context: paused, payloads: [payload(product)])
        XCTAssertEqual(stopped.status, "interrupted")
        XCTAssertFalse(FileManager.default.fileExists(atPath: created.url.path))
        try writeExclusive(created.url, Data("VERSION-C-THIRD".utf8))
        _ = try await core.recover(layout: world.layout, logicalRoot: .claudeProjectCommands)
        let anchor = try AnchoredRoot.open(url: world.layout.anchorDirectory(for: .claudeProjectCommands))
        XCTAssertEqual(try anchor.read(relativePath: "ah-review.md"), Data("VERSION-C-THIRD".utf8))
        let manifest = try await LocalStateStore(directory: world.state).readManifest()
        guard case let .ready(loaded) = manifest else { return XCTFail("manifest") }
        XCTAssertEqual(loaded.entries[0].contentDigest, ContentDigest.bytes(original))
    }

    func testDeleteMovesBytesIntoRecoveryBeforeTheyDisappear() async throws {
        let world = try makeWorld()
        try await prepareState(world)
        let original = Data("delete-me".utf8)
        let created = try await createCommand(world, original)
        XCTAssertEqual(try DeploymentCore(stateDirectory: world.state).ownershipBaselines().count, 1)
        let plan = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: ContentDigest.bytes(original))],
            operations: [[
                "id": "cdcdcdcd-cdcd-4cdc-8cdc-cdcdcdcdcdcd",
                "kind": "removeManagedTarget",
                "logicalPath": ["root": "claudeProjectCommands", "relativePath": "ah-review.md"],
                "expectedExistingState": absentState(),
                "outputDigest": NSNull(),
                "ownerIds": [ownerA],
                "artifactId": NSNull(),
                "adapterDigest": NSNull(),
            ]]
        )
        let outcome = try await DeploymentCore(stateDirectory: world.state).applyFixture(plan: plan, context: context(world), payloads: [])
        XCTAssertEqual(outcome.status, "filesApplied")
        XCTAssertFalse(FileManager.default.fileExists(atPath: created.url.path))
        let saved = try XCTUnwrap(outcome.preservedRelativePaths.first)
        let anchor = try AnchoredRoot.open(url: world.layout.anchorDirectory(for: .claudeProjectCommands))
        XCTAssertEqual(try anchor.read(relativePath: saved), original)
        XCTAssertTrue(saved.contains(".filebackend/recovery"))
    }

    func testDisabledReplaceDoesNotOverwrite() async throws {
        let world = try makeWorld()
        try await prepareState(world)
        let original = Data("keep-disabled".utf8)
        let created = try await createCommand(world, original)
        let before = created.inode
        let product = Data("should-not-land".utf8)
        let plan = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: ContentDigest.bytes(product))],
            operations: [try fileOperation(world: world, relative: "ah-review.md", bytes: product, owners: [ownerA], existing: original)]
        )
        var disabled = context(world)
        disabled.forceDisableAutomaticReplace = true
        let outcome = try await DeploymentCore(stateDirectory: world.state).applyFixture(
            plan: plan,
            context: disabled,
            payloads: [payload(product)]
        )
        XCTAssertEqual(outcome.code, "disabled")
        XCTAssertEqual(try Data(contentsOf: created.url), original)
        XCTAssertEqual(try fileStat(created.url).st_ino, before)
    }

    func testPresetBaselineSurvivesTransactionReap() async throws {
        let world = try makeWorld()
        try await prepareState(world)
        let config = world.layout.codexDirectory().appendingPathComponent("config.toml")
        let initial = """
        unrelated = "stay"
        model = "gpt-5"

        [tui.presets.4]
        input = "old-input"
        label = "old-label"
        note = "keep-note"

        [mcp]
        enabled = false
        """
        try Data(initial.utf8).write(to: config)
        let core = DeploymentCore(stateDirectory: world.state)
        let first = try await updatePreset(world, core: core, input: "new-input", label: "new-label", previous: ("old-input", "old-label"), adopt: true)
        XCTAssertEqual(first.status, "filesApplied")
        let text = try String(contentsOf: config, encoding: .utf8)
        XCTAssertTrue(text.contains("unrelated = \"stay\""))
        XCTAssertTrue(text.contains("note = \"keep-note\""))
        XCTAssertTrue(text.contains("[mcp]"))
        XCTAssertTrue(text.contains("input = \"new-input\""))
        XCTAssertFalse(text.contains("old-input"))
        XCTAssertFalse(text.hasSuffix("\n"))
        let second = try await updatePreset(world, core: core, input: "newer-input", label: "newer-label", previous: ("new-input", "new-label"), adopt: false)
        XCTAssertEqual(second.status, "filesApplied", second.message)
        _ = try await core.reapCommittedPreimages(layout: world.layout, logicalRoots: [.codexUserPresetSlot], ttl: 0, now: Date().addingTimeInterval(48 * 3600))
        let baselines = try core.ownershipBaselines()
        XCTAssertEqual(baselines.count, 1)
        XCTAssertEqual(baselines[0].originalInput, "old-input")
        XCTAssertEqual(baselines[0].originalLabel, "old-label")
        XCTAssertTrue(baselines[0].originalInputPresent)
        var withLater = try String(contentsOf: config, encoding: .utf8)
        // The editor preserves the initial missing final newline. Simulate a
        // valid user-added key instead of concatenating it onto `false`.
        withLater += "\n"
        withLater += "later = \"added\"\n"
        try Data(withLater.utf8).write(to: config)
        let restore = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: ContentDigest.preset(input: "old-input", label: "old-label"))],
            operations: [[
                "id": "cececece-cece-4cec-8cec-cececececece",
                "kind": "restoreBaseline",
                "logicalPath": ["root": "codexUserPresetSlot", "relativePath": "4"],
                "expectedExistingState": absentState(),
                "outputDigest": NSNull(),
                "ownerIds": [ownerA],
                "artifactId": NSNull(),
                "adapterDigest": NSNull(),
            ]]
        )
        let restored = try await core.applyFixture(plan: restore, context: context(world), payloads: [])
        XCTAssertEqual(restored.status, "filesApplied", restored.message)
        let finalText = try String(contentsOf: config, encoding: .utf8)
        XCTAssertTrue(finalText.contains("input = \"old-input\""))
        XCTAssertTrue(finalText.contains("label = \"old-label\""))
        XCTAssertTrue(finalText.contains("unrelated = \"stay\""))
        XCTAssertTrue(finalText.contains("note = \"keep-note\""))
        XCTAssertTrue(finalText.contains("later = \"added\""))
        XCTAssertTrue(finalText.contains("[mcp]"))
        XCTAssertFalse(finalText.contains("newer-input"))
        XCTAssertEqual(try core.ownershipBaselines().count, 0)
    }

    func testInvalidUnmanagedPresetTOMLDoesNotWriteOrConsumeRecoveryMaterial() async throws {
        let world = try makeWorld()
        try await prepareState(world)
        let config = world.layout.codexDirectory().appendingPathComponent("config.toml")
        try Data("[tui.presets.4]\ninput='original'\nlabel='original label'\n".utf8).write(to: config)
        let core = DeploymentCore(stateDirectory: world.state)
        let installed = try await updatePreset(world, core: core, input: "managed", label: "managed label", previous: ("original", "original label"), adopt: true)
        XCTAssertEqual(installed.status, "filesApplied", installed.message)
        let managed = try Data(contentsOf: config)
        let baseline = try core.ownershipBaselines()
        let restorePlan = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: ContentDigest.preset(input: "original", label: "original label"))],
            operations: [[
                "id": "cececece-cece-4cec-8cec-cececececece",
                "kind": "restoreBaseline",
                "logicalPath": ["root": "codexUserPresetSlot", "relativePath": "4"],
                "expectedExistingState": absentState(),
                "outputDigest": NSNull(),
                "ownerIds": [ownerA],
                "artifactId": NSNull(),
                "adapterDigest": NSNull(),
            ]]
        )
        // Capture actual existing baseline/preimage bytes, including the backend
        // recovery files. A refusal may add a diagnostic journal record in state.
        var recovery: [URL: Data] = [:]
        for name in ["baselines.json", "preimages.json", "pending-apply.json"] {
            let url = world.state.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) { recovery[url] = try Data(contentsOf: url) }
        }
        let backend = world.layout.codexDirectory().appendingPathComponent(".filebackend")
        XCTAssertFalse(recovery.isEmpty)
        let invalidPrefixes = ["unmanaged = [{broken = 01}]\n", "unmanaged = \"\\q\"\n", "# invalid control\u{1}\n", "unmanaged = 1\nunmanaged = 2\n"].map { Data($0.utf8) }
            + [Data([0x23, 0x20, 0xFF, 0x0A]), Data([0x23, 0x20, 0xC0, 0xAF, 0x0A])]
        for prefix in invalidPrefixes {
            let original = prefix + managed
            try overwrite(config, original)
            // A committed staging/publish can still hard-link the live inode.
            // Snapshot after the simulated user edit, immediately before refusal.
            let backendBefore = try recoveryFileBytes(backend)
            let identity = try fileStat(config)
            let update = try await updatePreset(world, core: core, input: "next", label: "next", previous: ("managed", "managed label"), adopt: false)
            let restore = try await core.applyFixture(plan: restorePlan, context: context(world), payloads: [])
            for outcome in [update, restore] {
                XCTAssertEqual(outcome.status, "refused")
                XCTAssertEqual(outcome.code, "PRECONDITION_FAILED")
            }
            XCTAssertEqual(try Data(contentsOf: config), original)
            XCTAssertEqual(try fileStat(config).st_ino, identity.st_ino)
            XCTAssertEqual(try core.ownershipBaselines(), baseline)
            for (url, bytes) in recovery { XCTAssertEqual(try Data(contentsOf: url), bytes, url.path) }
            for (url, bytes) in backendBefore { XCTAssertEqual(try Data(contentsOf: url), bytes, url.path) }
        }
        // The retained baseline still restores after the user fixes their TOML.
        try overwrite(config, managed)
        let restored = try await core.applyFixture(plan: restorePlan, context: context(world), payloads: [])
        XCTAssertEqual(restored.status, "filesApplied", restored.message)
        XCTAssertEqual(try core.ownershipBaselines().count, 0)
    }

    private func recoveryFileBytes(_ root: URL) throws -> [URL: Data] {
        var bytes: [URL: Data] = [:]
        if let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let url as URL in enumerator where try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                bytes[url] = try Data(contentsOf: url)
            }
        }
        return bytes
    }

    func testInvalidUTF8PresetDoesNotWriteBeforeSyntaxValidation() async throws {
        let world = try makeWorld()
        try await prepareState(world)
        let config = world.layout.codexDirectory().appendingPathComponent("config.toml")
        let original = Data([0x23, 0x20, 0xFF, 0x0A]) + Data("[tui.presets.4]\ninput='original'\nlabel='label'\n".utf8)
        try original.write(to: config)
        let identity = try fileStat(config)
        let core = DeploymentCore(stateDirectory: world.state)
        let outcome = try await updatePreset(world, core: core, input: "next", label: "next", previous: ("original", "label"), adopt: true)
        XCTAssertEqual(outcome.status, "refused")
        XCTAssertEqual(outcome.code, "PRECONDITION_FAILED")
        XCTAssertEqual(try Data(contentsOf: config), original)
        XCTAssertEqual(try fileStat(config).st_ino, identity.st_ino)
        XCTAssertEqual(try core.ownershipBaselines().count, 0)
    }

    func testMissingOrAmbiguousBaselineDoesNotGuess() async throws {
        let world = try makeWorld()
        try await prepareState(world)
        let config = world.layout.codexDirectory().appendingPathComponent("config.toml")
        let body = "[tui.presets.4]\ninput = \"live\"\nlabel = \"live-label\"\n"
        try Data(body.utf8).write(to: config)
        let store = LocalStateStore(directory: world.state)
        try await store.writeManifest(InstallManifest(entries: [
            InstallRecord(
                logicalRoot: "codexUserPresetSlot",
                relativePath: "4",
                revisionId: revisionA,
                contentDigest: ContentDigest.preset(input: "live", label: "live-label"),
                generation: "1",
                ownerIds: [ownerA]
            ),
        ]))
        let restore = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: ContentDigest.preset(input: "live", label: "live-label"))],
            operations: [[
                "id": "cececece-cece-4cec-8cec-cececececece",
                "kind": "restoreBaseline",
                "logicalPath": ["root": "codexUserPresetSlot", "relativePath": "4"],
                "expectedExistingState": absentState(),
                "outputDigest": NSNull(),
                "ownerIds": [ownerA],
                "artifactId": NSNull(),
                "adapterDigest": NSNull(),
            ]]
        )
        let core = DeploymentCore(stateDirectory: world.state)
        let missing = try await core.applyFixture(plan: restore, context: context(world), payloads: [])
        XCTAssertEqual(missing.code, "RECOVERY_REQUIRED")
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), body)

        let baseline = OwnershipBaseline(
            baselineId: UUID().uuidString,
            logicalRoot: "codexUserPresetSlot",
            relativePath: "4",
            originallyPresent: true,
            fileOriginallyPresent: true,
            originalInputPresent: true,
            originalLabelPresent: true,
            originalInput: "one",
            originalLabel: "one",
            tableExisted: true,
            ownerIds: [ownerA],
            digest: "abc",
            createdAt: "2026-11-22T00:00:00Z"
        )
        var other = baseline
        other.baselineId = UUID().uuidString
        other.originalInput = "two"
        let data = try JSONEncoder().encode([baseline, other])
        try data.write(to: world.state.appendingPathComponent("baselines.json"))
        let ambiguous = try await core.applyFixture(plan: restore, context: context(world), payloads: [])
        XCTAssertEqual(ambiguous.code, "RECOVERY_REQUIRED")
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), body)
    }

    func testSkillLinkStaysSeparateAndUnbindRemainsVisible() async throws {
        let world = try makeWorld()
        try await prepareState(world)
        let skill = Data("---\nname: ah-demo\n---\nbody\n".utf8)
        let files = ["SKILL.md": skill]
        let packageDigest = ContentDigest.tree(files)
        let linkTarget = SkillPaths.relativeLink(
            fromDirectory: world.layout.anchorDirectory(for: .claudeProjectSkillLink),
            to: SkillPaths.packageDirectory(layout: world.layout, userScope: false, slug: "ah-demo")
        )
        let linkDigest = ContentDigest.text(linkTarget)
        let directoryOp = "cdcdcdcd-cdcd-4cdc-8cdc-cdcdcdcdcdcd"
        let linkOp = "cececece-cece-4cec-8cec-cececececece"
        let plan = try makePlan(
            world: world,
            owners: [
                owner(ownerA, digest: packageDigest),
                owner(ownerB, digest: packageDigest, revision: revisionB),
            ],
            operations: [
                [
                    "id": directoryOp,
                    "kind": "replaceManagedDirectory",
                    "logicalPath": ["root": "agentsProjectSkills", "relativePath": "ah-demo"],
                    "expectedExistingState": absentState(),
                    "outputDigest": packageDigest,
                    "ownerIds": [ownerA, ownerB],
                    "artifactId": NSNull(),
                    "adapterDigest": NSNull(),
                ],
                [
                    "id": linkOp,
                    "kind": "createSkillSymlink",
                    "logicalPath": ["root": "claudeProjectSkillLink", "relativePath": "ah-demo"],
                    "expectedExistingState": absentState(),
                    "outputDigest": linkDigest,
                    "ownerIds": [ownerA],
                    "artifactId": NSNull(),
                    "adapterDigest": NSNull(),
                ],
            ]
        )
        let core = DeploymentCore(stateDirectory: world.state)
        let created = try await core.applyFixture(
            plan: plan,
            context: context(world),
            payloads: [
                FixturePayload(operationId: directoryOp, files: files),
                FixturePayload(operationId: linkOp),
            ]
        )
        XCTAssertEqual(created.status, "filesApplied", created.message)
        let package = world.layout.anchorDirectory(for: .agentsProjectSkills).appendingPathComponent("ah-demo/SKILL.md")
        let link = world.layout.anchorDirectory(for: .claudeProjectSkillLink).appendingPathComponent("ah-demo")
        XCTAssertEqual(try Data(contentsOf: package), skill)
        XCTAssertEqual(try linkText(link), linkTarget)
        XCTAssertFalse(linkTarget.hasPrefix("/"))
        XCTAssertNotEqual(try fileStat(package).st_ino, try fileStat(link).st_ino)
        var skillsInfo = stat()
        XCTAssertEqual(Darwin.lstat(world.layout.anchorDirectory(for: .claudeProjectSkillLink).path, &skillsInfo), 0)
        XCTAssertEqual(skillsInfo.st_mode & S_IFMT, S_IFDIR)
        let manifest = try await LocalStateStore(directory: world.state).readManifest()
        guard case let .ready(loaded) = manifest else { return XCTFail("manifest") }
        XCTAssertEqual(loaded.entries.count, 2)
        let packageRecord = try XCTUnwrap(loaded.entries.first { $0.logicalRoot == "agentsProjectSkills" })
        let linkRecord = try XCTUnwrap(loaded.entries.first { $0.logicalRoot == "claudeProjectSkillLink" })
        XCTAssertEqual(Set(packageRecord.ownerIds), [ownerA, ownerB])
        XCTAssertEqual(linkRecord.ownerIds, [ownerA])

        let unbind = try makePlan(
            world: world,
            owners: [
                owner(ownerA, digest: packageDigest),
                owner(ownerB, digest: packageDigest, revision: revisionB),
            ],
            operations: [[
                "id": "cfcfcfcf-cfcf-4cfc-8cfc-cfcfcfcfcfcf",
                "kind": "removeManagedTarget",
                "logicalPath": ["root": "agentsProjectSkills", "relativePath": "ah-demo"],
                "expectedExistingState": absentState(),
                "outputDigest": NSNull(),
                "ownerIds": [ownerB],
                "artifactId": NSNull(),
                "adapterDigest": NSNull(),
            ]]
        )
        let unbound = try await core.applyFixture(plan: unbind, context: context(world), payloads: [])
        XCTAssertEqual(unbound.managementState, "unbound")
        XCTAssertEqual(unbound.discoveryState, "expectedVisible")
        XCTAssertEqual(unbound.discoverySource, "shared-directory")
        XCTAssertTrue(unbound.message.contains("已解绑，仍通过共享目录可见"))
        XCTAssertFalse(unbound.message.localizedCaseInsensitiveContains("uninstalled"))
        XCTAssertFalse(unbound.message.contains("已卸载"))
        XCTAssertEqual(try Data(contentsOf: package), skill)
        let after = try await LocalStateStore(directory: world.state).readManifest()
        guard case let .ready(records) = after else { return XCTFail("manifest") }
        XCTAssertEqual(records.entries.first { $0.logicalRoot == "agentsProjectSkills" }?.ownerIds, [ownerA])

        let removeLink = try makePlan(
            world: world,
            owners: [
                owner(ownerA, digest: packageDigest),
                owner(ownerB, digest: packageDigest, revision: revisionB),
            ],
            operations: [[
                "id": "d1d1d1d1-d1d1-4d1d-8d1d-d1d1d1d1d1d1",
                "kind": "removeSkillSymlink",
                "logicalPath": ["root": "claudeProjectSkillLink", "relativePath": "ah-demo"],
                "expectedExistingState": absentState(),
                "outputDigest": NSNull(),
                "ownerIds": [ownerA],
                "artifactId": NSNull(),
                "adapterDigest": NSNull(),
            ]]
        )
        let removedLink = try await core.applyFixture(plan: removeLink, context: context(world), payloads: [])
        XCTAssertEqual(removedLink.discoveryState, "expectedVisible")
        XCTAssertEqual(removedLink.discoverySource, "shared-directory")
        XCTAssertTrue(removedLink.message.contains("Remaining source"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: link.path))
        XCTAssertEqual(try Data(contentsOf: package), skill)

        var strict = context(world)
        strict.requireStrictIsolation = true
        let isolated = try await core.applyFixture(plan: plan, context: strict, payloads: [])
        XCTAssertEqual(isolated.code, "TARGET_ISOLATION_UNSUPPORTED")
    }

    func testManifestEntryMergesOneRecordAndStopsWhenAmbiguous() async throws {
        let world = try makeWorld()
        try await prepareState(world)
        let manifestURL = world.layout.geminiConfig().appendingPathComponent("skills.json")
        let original = #"{"exclude":["secret"],"entries":[{"path":"/keep/me","label":"user"}],"include_only":["a"]}"#
        try Data(original.utf8).write(to: manifestURL)
        let package = SkillPaths.packageDirectory(layout: world.layout, userScope: true, slug: "ah-review")
        let digest = ContentDigest.text(package.path)
        let op = "cfcfcfcf-cfcf-4cfc-8cfc-cfcfcfcfcfcf"
        let plan = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: digest)],
            operations: [[
                "id": op,
                "kind": "addAntigravityManifestEntry",
                "logicalPath": ["root": "antigravityUserSkillsManifest", "relativePath": "ah-review"],
                "expectedExistingState": absentState(),
                "outputDigest": digest,
                "ownerIds": [ownerA],
                "artifactId": NSNull(),
                "adapterDigest": NSNull(),
            ]]
        )
        let outcome = try await DeploymentCore(stateDirectory: world.state).applyFixture(
            plan: plan,
            context: context(world),
            payloads: [FixturePayload(operationId: op, manifestSlug: "ah-review")]
        )
        XCTAssertEqual(outcome.status, "filesApplied", outcome.message)
        let merged = try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any]
        XCTAssertEqual(merged?["exclude"] as? [String], ["secret"])
        XCTAssertEqual(merged?["include_only"] as? [String], ["a"])
        let entries = try XCTUnwrap(merged?["entries"] as? [[String: Any]])
        XCTAssertTrue(entries.contains { ($0["path"] as? String) == "/keep/me" && ($0["label"] as? String) == "user" })
        XCTAssertEqual(entries.filter { ($0["path"] as? String) == package.path }.count, 1)
        XCTAssertFalse(package.path.contains("~"))

        let ambiguous = #"{"entries":[{"path":"\#(package.path)"},{"path":"\#(package.path)"}]}"#
        try Data(ambiguous.utf8).write(to: manifestURL)
        let removal = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: digest)],
            operations: [[
                "id": "d0d0d0d0-d0d0-4d0d-8d0d-d0d0d0d0d0d0",
                "kind": "removeAntigravityManifestEntry",
                "logicalPath": ["root": "antigravityUserSkillsManifest", "relativePath": "ah-review"],
                "expectedExistingState": absentState(),
                "outputDigest": NSNull(),
                "ownerIds": [ownerA],
                "artifactId": NSNull(),
                "adapterDigest": NSNull(),
            ]]
        )
        let stopped = try await DeploymentCore(stateDirectory: world.state).applyFixture(plan: removal, context: context(world), payloads: [])
        XCTAssertEqual(stopped.code, "RECOVERY_REQUIRED")
        XCTAssertEqual(try String(contentsOf: manifestURL, encoding: .utf8), ambiguous)
    }

    func testCommandDoesNotWriteSkillAndRuleDoesNotWriteInstructionFiles() async throws {
        let world = try makeWorld()
        try await prepareState(world)
        let skillName = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: ContentDigest.text("nope"))],
            operations: [fileOperation(relative: "SKILL.md", root: "claudeProjectCommands", bytes: Data("nope".utf8), owners: [ownerA])]
        )
        let refusedSkill = try await DeploymentCore(stateDirectory: world.state).applyFixture(
            plan: skillName,
            context: context(world),
            payloads: [payload(Data("nope".utf8))]
        )
        XCTAssertEqual(refusedSkill.code, "PRECONDITION_FAILED")
        XCTAssertTrue(refusedSkill.message.contains("SKILL.md"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: world.layout.anchorDirectory(for: .claudeProjectCommands).appendingPathComponent("SKILL.md").path))

        let ruleBan = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: ContentDigest.text("rule"))],
            operations: [fileOperation(relative: "CLAUDE.md", root: "claudeProjectRules", bytes: Data("rule".utf8), owners: [ownerA])]
        )
        let refusedRule = try await DeploymentCore(stateDirectory: world.state).applyFixture(
            plan: ruleBan,
            context: context(world),
            payloads: [payload(Data("rule".utf8), operationId: "cccccccc-cccc-4ccc-8ccc-cccccccccccc")]
        )
        XCTAssertTrue(refusedRule.message.contains("CLAUDE.md"))
        XCTAssertTrue(refusedRule.message.contains("AGENTS.md"))
        XCTAssertTrue(refusedRule.message.contains("GEMINI.md"))

        let command = Data("---\ndisable-model-invocation: true\n---\nReview\n".utf8)
        let rule = Data("---\npaths: src/**\n---\nCheck\n".utf8)
        let commandPlan = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: ContentDigest.bytes(command))],
            operations: [fileOperation(relative: "ah-review.md", root: "claudeProjectCommands", bytes: command, owners: [ownerA])]
        )
        let commandOutcome = try await DeploymentCore(stateDirectory: world.state).applyFixture(
            plan: commandPlan,
            context: context(world),
            payloads: [payload(command)]
        )
        XCTAssertEqual(commandOutcome.status, "filesApplied")
        let rulePlan = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: ContentDigest.bytes(rule))],
            operations: [fileOperation(relative: "agent-hub/ah-rule.md", root: "claudeProjectRules", bytes: rule, owners: [ownerA], operationId: "cdcdcdcd-cdcd-4cdc-8cdc-cdcdcdcdcdcd")]
        )
        let ruleOutcome = try await DeploymentCore(stateDirectory: world.state).applyFixture(
            plan: rulePlan,
            context: context(world),
            payloads: [payload(rule, operationId: "cdcdcdcd-cdcd-4cdc-8cdc-cdcdcdcdcdcd")]
        )
        XCTAssertEqual(ruleOutcome.status, "filesApplied")
        let names = try basenames(world.project)
        XCTAssertTrue(names.contains("ah-review.md"))
        XCTAssertTrue(names.contains("ah-rule.md"))
        XCTAssertFalse(names.contains("SKILL.md"))
        XCTAssertFalse(names.contains("AGENTS.md"))
        XCTAssertFalse(names.contains("CLAUDE.md"))
        XCTAssertFalse(names.contains("GEMINI.md"))
    }

    func testPartialFailureIsNotReportedAsAtomic() async throws {
        let world = try makeWorld()
        try await prepareState(world)
        let first = Data("one".utf8)
        let second = Data("two".utf8)
        let plan = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: ContentDigest.bytes(first))],
            operations: [
                fileOperation(relative: "one.md", root: "claudeProjectCommands", bytes: first, owners: [ownerA]),
                fileOperation(
                    relative: "two.md",
                    root: "claudeProjectCommands",
                    bytes: second,
                    owners: [ownerA],
                    operationId: "cdcdcdcd-cdcd-4cdc-8cdc-cdcdcdcdcdcd",
                    expected: fileState(digest: ContentDigest.bytes(second), device: "1", inode: "1", mode: "0600")
                ),
            ]
        )
        let outcome = try await DeploymentCore(stateDirectory: world.state).applyFixture(
            plan: plan,
            context: context(world),
            payloads: [
                payload(first),
                payload(second, operationId: "cdcdcdcd-cdcd-4cdc-8cdc-cdcdcdcdcdcd"),
            ]
        )
        XCTAssertEqual(outcome.status, "partiallyApplied")
        XCTAssertTrue(outcome.message.contains("部分成功"))
        XCTAssertEqual(try Data(contentsOf: world.layout.anchorDirectory(for: .claudeProjectCommands).appendingPathComponent("one.md")), first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: world.layout.anchorDirectory(for: .claudeProjectCommands).appendingPathComponent("two.md").path))
    }

    func testSecondLockDoesNotWrite() async throws {
        let world = try makeWorld()
        try await prepareState(world)
        let held = try DeploymentLock.acquire(directory: world.state)
        defer { held.release() }
        let bytes = Data("locked".utf8)
        let plan = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: ContentDigest.bytes(bytes))],
            operations: [fileOperation(relative: "ah-review.md", root: "claudeProjectCommands", bytes: bytes, owners: [ownerA])]
        )
        let outcome = try await DeploymentCore(stateDirectory: world.state).applyFixture(
            plan: plan,
            context: context(world),
            payloads: [payload(bytes)]
        )
        XCTAssertEqual(outcome.code, "PRECONDITION_FAILED")
        XCTAssertFalse(FileManager.default.fileExists(atPath: world.layout.anchorDirectory(for: .claudeProjectCommands).appendingPathComponent("ah-review.md").path))
    }

    func testSemanticGapAndClosedCapabilityDoNotWrite() async throws {
        let world = try makeWorld()
        try await prepareState(world)
        let bytes = Data("skill".utf8)
        let diagnostic: [String: Any] = [
            "code": "CROSS_READER_SEMANTIC_GAP",
            "reader": "grok",
            "semantic": "invocation:userOnly",
            "expression": "unsupported",
            "evidenceKind": "source",
            "message": "Grok cannot preserve userOnly.",
            "requiredSemantics": [
                "invocation": "userOnly",
                "toolAuthorization": false,
                "subAgent": false,
                "dynamicPreprocess": false,
            ],
        ]
        let plan = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: ContentDigest.bytes(bytes))],
            operations: [fileOperation(relative: "ah-review.md", root: "claudeProjectCommands", bytes: bytes, owners: [ownerA])],
            diagnostics: [diagnostic]
        )
        let gap = try await DeploymentCore(stateDirectory: world.state).applyFixture(plan: plan, context: context(world), payloads: [payload(bytes)])
        XCTAssertEqual(gap.code, "CROSS_READER_SEMANTIC_GAP")
        var pending = context(world)
        pending.pendingCompilation = true
        let clean = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: ContentDigest.bytes(bytes))],
            operations: [fileOperation(relative: "ah-review.md", root: "claudeProjectCommands", bytes: bytes, owners: [ownerA])]
        )
        let pendingOutcome = try await DeploymentCore(stateDirectory: world.state).applyFixture(plan: clean, context: pending, payloads: [payload(bytes)])
        XCTAssertEqual(pendingOutcome.code, "PENDING_COMPILATION")
        var delta = context(world)
        delta.blockedCapabilityDelta = "new shell preprocess"
        let deltaOutcome = try await DeploymentCore(stateDirectory: world.state).applyFixture(plan: clean, context: delta, payloads: [payload(bytes)])
        XCTAssertEqual(deltaOutcome.code, "PRECONDITION_FAILED")
        XCTAssertFalse(FileManager.default.fileExists(atPath: world.layout.anchorDirectory(for: .claudeProjectCommands).appendingPathComponent("ah-review.md").path))
    }

    func testMissingManifestDoesNotDeleteASameNamedFile() async throws {
        let world = try makeWorld()
        let url = try seed(world, "user-owned")
        let bytes = Data("takeover".utf8)
        let plan = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: ContentDigest.bytes(bytes))],
            operations: [fileOperation(relative: "ah-review.md", root: "claudeProjectCommands", bytes: bytes, owners: [ownerA])]
        )
        let outcome = try await DeploymentCore(stateDirectory: world.state).applyFixture(plan: plan, context: context(world), payloads: [payload(bytes)])
        XCTAssertEqual(outcome.code, "RECOVERY_REQUIRED")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "user-owned")
    }

    func testOwnerSetCanonicalMatchesTheContractFixture() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("tests/fixtures/contract/deployment-plan.json")
        let wrapper = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let value = try JSONSerialization.data(withJSONObject: try XCTUnwrap(wrapper?["value"]))
        let plan = try JSONDecoder().decode(DeploymentPlan.self, from: value)
        let members = plan.ownerSet.map {
            OwnerSetCanonical.Member(
                ownerId: $0.ownerId.raw,
                generation: $0.generation.raw,
                resolvedRevisionId: $0.resolvedRevisionId.raw,
                digest: $0.digest.raw,
                semantics: $0.semantics
            )
        }
        XCTAssertEqual(OwnerSetCanonical.hex(members), plan.ownerSetDigest.raw)
        XCTAssertNotEqual(members[0].digest, members[1].digest)
    }

    private struct World {
        var root: URL
        var project: URL
        var home: URL
        var state: URL
        var layout: DiscoveryLayout
    }

    private struct CreatedFile {
        var url: URL
        var inode: UInt64
        var device: UInt64
        var mode: String
    }

    private func makeWorld() throws -> World {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("agenthub-deploy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        trash.append(root)
        let project = root.appendingPathComponent("project", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let state = root.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        let layout = DiscoveryLayout(projectRoot: project, homeRoot: home)
        for url in [layout.claudeConfig(), layout.codexDirectory(), layout.grokDirectory(), layout.geminiConfig()] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        return World(root: root, project: project, home: home, state: state, layout: layout)
    }

    private func prepareState(_ world: World) async throws {
        let store = LocalStateStore(directory: world.state)
        try await store.writeManifest(InstallManifest(entries: []))
        try await store.writeJournal(LocalJournal(records: []))
    }

    private func context(_ world: World, now: Date = Date()) -> DeploymentContext {
        DeploymentContext(
            layout: world.layout,
            begin: .accepted(attemptId: "attempt-1", startBefore: now.addingTimeInterval(3600)),
            now: now
        )
    }

    private func commandPlan(_ world: World, bytes: Data) throws -> DeploymentPlan {
        try makePlan(
            world: world,
            owners: [owner(ownerA, digest: ContentDigest.bytes(bytes))],
            operations: [fileOperation(relative: "ah-review.md", root: "claudeProjectCommands", bytes: bytes, owners: [ownerA])]
        )
    }

    private func owner(
        _ id: String,
        digest: String,
        generation: String = "1",
        revision: String? = nil
    ) -> [String: String] {
        [
            "ownerId": id,
            "generation": generation,
            "resolvedRevisionId": revision ?? revisionA,
            "digest": digest,
            "semantics": semantics,
        ]
    }

    private func makePlan(
        world: World,
        owners: [[String: String]],
        operations: [[String: Any]],
        diagnostics: [[String: Any]] = [],
        expiresAt: String = "2099-01-01T00:00:00Z"
    ) throws -> DeploymentPlan {
        let members = owners.map {
            OwnerSetCanonical.Member(
                ownerId: $0["ownerId"] ?? "",
                generation: $0["generation"] ?? "",
                resolvedRevisionId: $0["resolvedRevisionId"] ?? "",
                digest: $0["digest"] ?? "",
                semantics: $0["semantics"] ?? ""
            )
        }
        let object: [String: Any] = [
            "id": "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
            "deviceId": "66666666-6666-4666-8666-666666666666",
            "localInstanceId": "13131313-1313-4131-8131-131313131313",
            "planDigest": String(repeating: "ab", count: 32),
            "expiresAt": expiresAt,
            "ownerSetDigest": OwnerSetCanonical.hex(members),
            "ownerSet": owners,
            "targetGroupId": "tg-fixture",
            "localMappingGeneration": "8",
            "rootIdentityDigest": try RootIdentity.hex(layout: world.layout),
            "generations": [
                "bindings": [],
                "subscriptions": [],
                "deviceProjects": [],
                "agentProfiles": [],
            ],
            "capabilitySnapshotDigest": String(repeating: "cd", count: 32),
            "operations": operations,
            "diagnostics": diagnostics,
        ]
        let data = try JSONSerialization.data(withJSONObject: object)
        return try JSONDecoder().decode(DeploymentPlan.self, from: data)
    }

    private func absentState() -> [String: Any] {
        ["kind": "absent", "digest": NSNull(), "identity": NSNull(), "mode": NSNull(), "linkTarget": NSNull()]
    }

    private func fileState(digest: String, device: String, inode: String, mode: String) -> [String: Any] {
        [
            "kind": "file",
            "digest": digest,
            "identity": ["device": device, "inode": inode],
            "mode": mode,
            "linkTarget": NSNull(),
        ]
    }

    private func fileOperation(
        relative: String,
        root: String,
        bytes: Data,
        owners: [String],
        operationId: String = "cccccccc-cccc-4ccc-8ccc-cccccccccccc",
        expected: [String: Any]? = nil
    ) -> [String: Any] {
        [
            "id": operationId,
            "kind": "upsertManagedFile",
            "logicalPath": ["root": root, "relativePath": relative],
            "expectedExistingState": expected ?? absentState(),
            "outputDigest": ContentDigest.bytes(bytes),
            "ownerIds": owners,
            "artifactId": NSNull(),
            "adapterDigest": NSNull(),
        ]
    }

    private func fileOperation(
        world: World,
        relative: String,
        bytes: Data,
        owners: [String],
        existing: Data
    ) throws -> [String: Any] {
        let anchor = try AnchoredRoot.open(url: world.layout.anchorDirectory(for: .claudeProjectCommands))
        let identity = try anchor.fileIdentity(relativePath: relative)
        return fileOperation(
            relative: relative,
            root: "claudeProjectCommands",
            bytes: bytes,
            owners: owners,
            expected: fileState(
                digest: ContentDigest.bytes(existing),
                device: String(identity.device),
                inode: String(identity.inode),
                mode: String(format: "0%03o", identity.mode & UInt32(0o777))
            )
        )
    }

    private func payload(_ bytes: Data, operationId: String = "cccccccc-cccc-4ccc-8ccc-cccccccccccc") -> FixturePayload {
        FixturePayload(operationId: operationId, files: ["body": bytes])
    }

    private func seed(_ world: World, _ text: String) throws -> URL {
        let directory = world.layout.anchorDirectory(for: .claudeProjectCommands)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("ah-review.md")
        try Data(text.utf8).write(to: url)
        return url
    }

    private func createCommand(_ world: World, _ bytes: Data) async throws -> CreatedFile {
        let plan = try makePlan(
            world: world,
            owners: [owner(ownerA, digest: ContentDigest.bytes(bytes))],
            operations: [fileOperation(relative: "ah-review.md", root: "claudeProjectCommands", bytes: bytes, owners: [ownerA])]
        )
        let outcome = try await DeploymentCore(stateDirectory: world.state).applyFixture(
            plan: plan,
            context: context(world),
            payloads: [payload(bytes)]
        )
        XCTAssertEqual(outcome.status, "filesApplied", outcome.message)
        let url = world.layout.anchorDirectory(for: .claudeProjectCommands).appendingPathComponent("ah-review.md")
        let info = try fileStat(url)
        return CreatedFile(
            url: url,
            inode: UInt64(info.st_ino),
            device: UInt64(UInt32(bitPattern: info.st_dev)),
            mode: String(format: "0%03o", info.st_mode & 0o777)
        )
    }

    private func updatePreset(
        _ world: World,
        core: DeploymentCore,
        input: String,
        label: String,
        previous: (String, String),
        adopt: Bool
    ) async throws -> DeploymentOutcome {
        let anchor = try AnchoredRoot.open(url: world.layout.codexDirectory())
        let identity = try anchor.fileIdentity(relativePath: "config.toml")
        let digest = ContentDigest.preset(input: input, label: label)
        let op = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
        let operation: [String: Any] = [
            "id": op,
            "kind": "upsertCodexPresetKeys",
            "logicalPath": ["root": "codexUserPresetSlot", "relativePath": "4"],
            "expectedExistingState": fileState(
                digest: ContentDigest.preset(input: previous.0, label: previous.1),
                device: String(identity.device),
                inode: String(identity.inode),
                mode: String(format: "0%03o", identity.mode & UInt32(0o777))
            ),
            "outputDigest": digest,
            "ownerIds": [ownerA],
            "artifactId": NSNull(),
            "adapterDigest": NSNull(),
        ]
        let plan = try makePlan(world: world, owners: [owner(ownerA, digest: digest)], operations: [operation])
        var ctx = context(world)
        ctx.adoptExisting = adopt
        return try await core.applyFixture(
            plan: plan,
            context: ctx,
            payloads: [FixturePayload(operationId: op, presetInput: input, presetLabel: label)]
        )
    }

    private func overwrite(_ url: URL, _ data: Data) throws {
        let fd = Darwin.open(url.path, O_WRONLY | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { _ = Darwin.close(fd) }
        XCTAssertEqual(Darwin.ftruncate(fd, 0), 0)
        try writeAll(fd, data)
    }

    private func writeExclusive(_ url: URL, _ data: Data) throws {
        let fd = Darwin.open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, mode_t(0o600))
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { _ = Darwin.close(fd) }
        try writeAll(fd, data)
    }

    private func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let wrote = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                if wrote < 0 { throw CocoaError(.fileWriteUnknown) }
                offset += wrote
            }
        }
    }

    private func linkText(_ url: URL) throws -> String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let count = buffer.withUnsafeMutableBufferPointer { raw -> Int in
            guard let base = raw.baseAddress else { return -1 }
            return readlink(url.path, base, raw.count - 1)
        }
        XCTAssertGreaterThanOrEqual(count, 0)
        return String(decoding: buffer.prefix(count).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private func fileStat(_ url: URL) throws -> stat {
        var info = stat()
        let rc = url.withUnsafeFileSystemRepresentation { pointer -> Int32 in
            guard let pointer else { return -1 }
            return Darwin.lstat(pointer, &info)
        }
        XCTAssertEqual(rc, 0)
        return info
    }

    private func fingerprint(_ root: URL) throws -> [String] {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        var names: [String] = []
        for case let url as URL in enumerator {
            names.append(url.path.replacingOccurrences(of: root.path, with: ""))
        }
        return names.sorted()
    }

    private func fingerprints(_ world: World) throws -> [[String]] {
        [try fingerprint(world.project), try fingerprint(world.home), try fingerprint(world.state)]
    }

    private func basenames(_ root: URL) throws -> Set<String> {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        var names = Set<String>()
        for case let url as URL in enumerator {
            names.insert(url.lastPathComponent)
        }
        return names
    }
}
