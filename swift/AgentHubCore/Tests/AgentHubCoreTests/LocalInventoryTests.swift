import Darwin
import Foundation
import XCTest
@testable import AgentHubCore

final class LocalInventoryTests: XCTestCase, @unchecked Sendable {
    private func temporary() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hub-inventory-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    private func write(_ text: String, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    private func skill(_ root: URL, name: String = "review", description: String = "中文未加引号说明") throws {
        try write("---\nname: \(name)\ndescription: \(description)\n---\nInstructions\n", root.appendingPathComponent("SKILL.md"))
    }
    private func profile(_ root: URL, product: LocalAgentProduct = .claude) -> LocalAgentProfile {
        LocalAgentProfile(product: product, configurationRoot: root)
    }
    private func scan(_ profiles: [LocalAgentProfile], _ roots: [InventoryRoot], extra: [URL] = [],
        budget: InventoryScanBudget = InventoryScanBudget(), previous: LocalInventorySnapshot? = nil) async throws -> LocalInventorySnapshot {
        let authorization = try ReadOnlyInventoryAuthorization(roots: roots.map(\.directory) + extra)
        return await LocalAssetInventoryReader(budget: budget).scan(profiles: profiles, roots: roots,
            authorization: authorization, generation: 7, previous: previous)
    }

    func testUnmanagedSkillIsOneAssetRegardlessOfScriptsReferencesAndNestedExamples() async throws {
        let base = try temporary(), skills = base.appendingPathComponent("skills"), package = skills.appendingPathComponent("review")
        try skill(package)
        try write("exit 99", package.appendingPathComponent("scripts/do-not-execute.sh"))
        try write("Reference", package.appendingPathComponent("references/a.md"))
        try skill(package.appendingPathComponent("references/example"), name: "example")
        let p = profile(base)
        let root = InventoryRoot(profileID: p.id, directory: skills, format: .skills)
        let result = try await scan([p], [root])
        XCTAssertEqual(result.confirmedInstanceCount, 1)
        XCTAssertEqual(result.assets.count, 1)
        XCTAssertEqual(result.assets.first?.summary, "中文未加引号说明")
        XCTAssertEqual(result.instances.first?.state, .present)
        XCTAssertEqual(result.instances.first?.source, "本机发现／未纳管")
        XCTAssertEqual(result.exposures.first?.visibility, .unknown)
        XCTAssertTrue(result.isComplete)
        XCTAssertTrue(result.instances.first?.packageFiles.contains("scripts/do-not-execute.sh") == true)
        XCTAssertTrue(result.instances.first?.packageFiles.contains("references/example/SKILL.md") == true)
        XCTAssertTrue(result.instances.first?.packageFilesComplete == true)
    }

    func testSharedEntityHasTwoAgentEntrancesAndIndependentCopyRemainsSeparate() async throws {
        let base = try temporary(), shared = base.appendingPathComponent("shared"), claude = base.appendingPathComponent("claude"), codex = base.appendingPathComponent("codex")
        try skill(shared.appendingPathComponent("review"))
        try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: claude.appendingPathComponent("review"), withDestinationURL: shared.appendingPathComponent("review"))
        try skill(claude.appendingPathComponent("copy"))
        let a = profile(claude), b = profile(codex, product: .codex)
        let roots = [InventoryRoot(profileID: a.id, directory: claude, format: .skills, readerVerified: true),
            InventoryRoot(profileID: b.id, directory: shared, format: .skills, readerVerified: true)]
        let result = try await scan([a,b], roots)
        XCTAssertEqual(result.assets.count, 2)
        XCTAssertEqual(result.confirmedInstanceCount, 2)
        let sharedInstance = try XCTUnwrap(result.instances.first { $0.entityURL.lastPathComponent == "review" })
        let exposures = result.exposures(for: sharedInstance.id)
        XCTAssertEqual(Set(exposures.map(\.profileID)), Set([a.id, b.id]))
        XCTAssertEqual(exposures.count, 2)
        XCTAssertTrue(exposures.contains { $0.entryURL.path == claude.appendingPathComponent("review").path && $0.linkTarget != nil })
        XCTAssertEqual(result.confirmedCount(profileID: a.id), 2)
        XCTAssertEqual(result.confirmedCount(profileID: b.id), 1)
        XCTAssertTrue(result.instances.allSatisfy { !$0.runtimeVerified })
    }

    func testGlobalAndProjectCopiesAndProfileIsolationHaveNoInventedPrecedence() async throws {
        let base = try temporary(), global = base.appendingPathComponent("global"), project = base.appendingPathComponent("project")
        try skill(global.appendingPathComponent("review")); try skill(project.appendingPathComponent("review"))
        let a = profile(global), b = profile(project)
        let scope = InventoryScope(projectID: "project-one", label: "项目一")
        let roots = [InventoryRoot(profileID: a.id, directory: global, format: .skills),
            InventoryRoot(profileID: a.id, scope: scope, directory: project, format: .skills),
            InventoryRoot(profileID: b.id, scope: scope, directory: project, format: .skills)]
        let result = try await scan([a,b], roots)
        XCTAssertEqual(result.instances.count, 2)
        XCTAssertEqual(result.exposures.count, 3)
        XCTAssertEqual(result.exposures(profileID: a.id, projectID: "project-one").count, 2)
        XCTAssertEqual(result.exposures(profileID: b.id).count, 1)
        XCTAssertTrue(result.exposures.allSatisfy { $0.visibility == .unknown })
        XCTAssertEqual(result.confirmedCount(profileID: a.id), 2)
        XCTAssertEqual(result.confirmedCount(profileID: a.id, discoverableOnly: true), 0)
    }

    func testBrokenCycleAndUnauthorizedSymlinksStayVisibleWithoutInstalledCount() async throws {
        let base = try temporary(), rootsURL = base.appendingPathComponent("skills"), outside = base.appendingPathComponent("private")
        try skill(outside)
        try FileManager.default.createDirectory(at: rootsURL, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: rootsURL.appendingPathComponent("broken").path, withDestinationPath: "missing")
        try FileManager.default.createSymbolicLink(atPath: rootsURL.appendingPathComponent("loop").path, withDestinationPath: "loop")
        try FileManager.default.createSymbolicLink(at: rootsURL.appendingPathComponent("private"), withDestinationURL: outside)
        let p = profile(base), root = InventoryRoot(profileID: profile(base).id, directory: rootsURL, format: .skills)
        let result = try await scan([p], [root])
        XCTAssertEqual(result.confirmedInstanceCount, 0)
        XCTAssertEqual(result.exposures.count, 3)
        XCTAssertTrue(result.exposures.allSatisfy { $0.instanceID == nil && $0.visibility == .unresolved })
        XCTAssertTrue(result.issues.contains { $0.kind == .brokenLink })
        XCTAssertTrue(result.issues.contains { $0.kind == .linkCycle })
        XCTAssertTrue(result.issues.contains { $0.kind == .unauthorized })
        XCTAssertTrue(result.exposures.contains { $0.entryURL.lastPathComponent == "private" && $0.linkTarget != nil && $0.entryPhysicalIdentity != nil })
        let authorized = try await scan([p], [root], extra: [outside])
        XCTAssertEqual(authorized.confirmedInstanceCount, 1)
    }

    func testMetadataSymlinkCannotEscapeAuthorizationAndCorruptMetadataKeepsPackage() async throws {
        let base = try temporary(), rootURL = base.appendingPathComponent("skills"), outside = base.appendingPathComponent("private.md")
        try write("---\nname: secret\ndescription: hidden\n---\n", outside)
        let linked = rootURL.appendingPathComponent("linked")
        try FileManager.default.createDirectory(at: linked, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linked.appendingPathComponent("SKILL.md"), withDestinationURL: outside)
        try write("broken frontmatter", rootURL.appendingPathComponent("broken/SKILL.md"))
        let p = profile(base), root = InventoryRoot(profileID: profile(base).id, directory: rootURL, format: .skills)
        let result = try await scan([p], [root])
        XCTAssertEqual(result.instances.count, 1)
        XCTAssertEqual(result.instances.first?.state, .metadataInvalid)
        XCTAssertEqual(result.assets.first?.name, "broken")
        XCTAssertTrue(result.issues.contains { $0.kind == .unauthorized })
        XCTAssertFalse(result.assets.contains { $0.name == "secret" })
    }

    func testPermissionFailureIsPartialAndRetainsOldObservationsAsStale() async throws {
        let base = try temporary(), rootURL = base.appendingPathComponent("skills")
        try skill(rootURL.appendingPathComponent("review"))
        let p = profile(base), root = InventoryRoot(profileID: profile(base).id, directory: rootURL, format: .skills)
        let first = try await scan([p], [root])
        XCTAssertEqual(chmod(rootURL.path, 0), 0)
        defer { chmod(rootURL.path, 0o700) }
        let result = try await scan([p], [root], previous: first)
        XCTAssertEqual(result.roots.first?.coverage, .denied)
        XCTAssertEqual(result.confirmedInstanceCount, 0)
        XCTAssertEqual(result.staleInstanceCount, 1)
        XCTAssertTrue(result.exposures.allSatisfy(\.stale))
        XCTAssertTrue(result.issues.contains { $0.kind == .permissionDenied })
    }

    func testBudgetAndCancellationRetainPreviousWithoutClaimingDeletion() async throws {
        let base = try temporary(), rootURL = base.appendingPathComponent("skills")
        try skill(rootURL.appendingPathComponent("review"))
        let p = profile(base), root = InventoryRoot(profileID: profile(base).id, directory: rootURL, format: .skills)
        let first = try await scan([p], [root])
        let limit = try await scan([p], [root], budget: InventoryScanBudget(maxNodesPerRoot: 0), previous: first)
        XCTAssertEqual(limit.roots.first?.coverage, .limitReached)
        XCTAssertEqual(limit.confirmedInstanceCount, 0)
        XCTAssertEqual(limit.staleInstanceCount, 1)
        let authorization = try ReadOnlyInventoryAuthorization(roots: [rootURL])
        let task = Task {
            await LocalAssetInventoryReader().scan(profiles: [p], roots: [root], authorization: authorization, previous: first)
        }
        task.cancel()
        let canceled = await task.value
        XCTAssertEqual(canceled.roots.first?.coverage, .canceled)
        XCTAssertEqual(canceled.staleInstanceCount, 1)
    }

    func testCompleteRefreshRemovesDeletedPackageFromBothProjections() async throws {
        let base = try temporary(), rootURL = base.appendingPathComponent("skills")
        try skill(rootURL.appendingPathComponent("review"))
        let p = profile(base), root = InventoryRoot(profileID: profile(base).id, directory: rootURL, format: .skills)
        let first = try await scan([p], [root])
        try FileManager.default.removeItem(at: rootURL.appendingPathComponent("review"))
        let result = try await scan([p], [root], previous: first)
        XCTAssertTrue(result.isComplete)
        XCTAssertEqual(result.assets.count, 0)
        XCTAssertEqual(result.exposures.count, 0)
        XCTAssertEqual(result.confirmedCount(profileID: p.id), 0)
    }

    func testNativeMarkdownAndPresetSlotsRemainDistinctKinds() async throws {
        let base = try temporary(), commands = base.appendingPathComponent("commands"), rules = base.appendingPathComponent("rules"), config = base.appendingPathComponent("config.toml")
        try write("Review instructions", commands.appendingPathComponent("review.md"))
        try write("Always instructions", rules.appendingPathComponent("AGENTS.md"))
        try write("---\npaths:\n  - src/**\n---\nCode rule", rules.appendingPathComponent("code.md"))
        try write("[tui.presets.1]\ninput = 'Do review'\nlabel = 'Review'\n[tui.presets.2]\ninput = 'Explain'\n", config)
        let p = profile(base)
        let roots = [InventoryRoot(profileID: p.id, directory: commands, format: .commands),
            InventoryRoot(profileID: p.id, directory: rules, format: .rules),
            InventoryRoot(profileID: p.id, directory: config, format: .codexPresets)]
        let result = try await scan([p], roots)
        XCTAssertEqual(result.assets.count, 4)
        XCTAssertEqual(Set(result.assets.map(\.kind)), Set([.command, .rule, .prompt]))
        XCTAssertEqual(result.instances.filter { $0.slot != nil }.count, 2)
        XCTAssertTrue(result.exposures.allSatisfy { $0.visibility == .unknown })
        XCTAssertTrue(result.isComplete)
    }

    func testManifestReferenceIsAuthorizationCheckedAndDoesNotCreateAssetFromConfiguration() async throws {
        let base = try temporary(), shared = base.appendingPathComponent("shared/review"), config = base.appendingPathComponent("config/skills.json")
        try skill(shared)
        let data = try JSONSerialization.data(withJSONObject: ["entries": [["path": shared.path]]])
        try write(String(decoding: data, as: UTF8.self), config)
        let p = profile(base, product: .antigravity), root = InventoryRoot(profileID: profile(base, product: .antigravity).id, directory: config, format: .antigravityManifest)
        let denied = try await scan([p], [root])
        XCTAssertEqual(denied.assets.count, 0)
        XCTAssertTrue(denied.issues.contains { $0.kind == .unauthorized })
        let result = try await scan([p], [root], extra: [shared])
        XCTAssertEqual(result.assets.count, 1)
        XCTAssertEqual(result.exposures.first?.entryURL.path, config.path)
        XCTAssertEqual(result.exposures.first?.slot, "entries[0].path")
        XCTAssertEqual(result.exposures.first?.resolvedURL?.lastPathComponent, "review")
    }

    func testMetadataLimitDoesNotReadScriptsOrBlockOnFIFO() async throws {
        let base = try temporary(), rootURL = base.appendingPathComponent("skills")
        try skill(rootURL.appendingPathComponent("review"))
        let fifo = rootURL.appendingPathComponent("pipe")
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
        let p = profile(base), root = InventoryRoot(profileID: profile(base).id, directory: rootURL, format: .skills)
        let result = try await scan([p], [root], budget: InventoryScanBudget(maxMetadataBytes: 4))
        XCTAssertEqual(result.confirmedInstanceCount, 0)
        XCTAssertEqual(result.roots.first?.coverage, .limitReached)
        XCTAssertTrue(result.issues.contains { $0.kind == .unsupportedNode })
    }

    func testCatalogOnlyRequestsNativeAssetSourcesAndKeepsHomeProfilesSeparate() throws {
        let base = try temporary()
        let project = InventoryProject(directory: base.appendingPathComponent("project"))
        let catalog = InventoryCatalog.standard(home: base, projects: [project])
        XCTAssertEqual(catalog.profiles.count, LocalAgentProduct.allCases.count)
        XCTAssertTrue(catalog.roots.allSatisfy { $0.directory.path != base.path })
        XCTAssertTrue(catalog.roots.contains { $0.directory.path == base.appendingPathComponent(".agents/skills").path })
        XCTAssertTrue(catalog.roots.contains { $0.directory.path == base.appendingPathComponent(".catpaw/skills").path })
        XCTAssertTrue(catalog.roots.contains { $0.directory.path == project.directory.appendingPathComponent(".catpaw/skills").path })
        XCTAssertTrue(catalog.roots.contains { $0.directory.path == base.appendingPathComponent(".config/opencode/skills").path })
        XCTAssertTrue(catalog.roots.contains { $0.directory.path == project.directory.appendingPathComponent(".opencode/skills").path })
        XCTAssertTrue(catalog.roots.contains { $0.directory.path == base.appendingPathComponent(".pi/agent/skills").path })
        XCTAssertTrue(catalog.roots.contains { $0.directory.path == project.directory.appendingPathComponent(".pi/skills").path })
        let catpaw = try XCTUnwrap(catalog.profiles.first { $0.product == .catpaw })
        XCTAssertEqual(catpaw.configurationRoot.path, base.appendingPathComponent(".catpaw").path)
        XCTAssertTrue(catalog.roots.filter { $0.profileID == catpaw.id }.allSatisfy { $0.format == .skills && !$0.readerVerified })
        XCTAssertTrue(catalog.roots.contains { $0.scope.projectID == project.id })
        XCTAssertTrue(catalog.roots.allSatisfy { !$0.readerVerified })
        let custom = LocalAgentProfile(product: .claude, configurationRoot: base.appendingPathComponent("alternate"))
        XCTAssertNotEqual(custom.id, catalog.profiles.first { $0.product == .claude }?.id)
        XCTAssertThrowsError(try ReadOnlyInventoryAuthorization(roots: [URL(fileURLWithPath: "/")]))
        XCTAssertThrowsError(try ReadOnlyInventoryAuthorization(roots: [URL(fileURLWithPath: NSHomeDirectory())]))
        // A read grant has no effect on the existing deployment guard.
        _ = try ReadOnlyInventoryAuthorization(roots: [URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/skills")])
        XCTAssertThrowsError(try RealAgentGuard.check(URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/skills")))
    }

    func testOldManagementManifestIsUntrustedEvidenceAndMissingHistoryDoesNotCount() async throws {
        let base = try temporary(), skillsURL = base.appendingPathComponent("skills"), manifestURL = base.appendingPathComponent("state/install-manifest.json")
        try skill(skillsURL.appendingPathComponent("review"))
        let entries = ["review", "missing"].map { path in
            InstallRecord(logicalRoot: "claudeUserSkillLink", relativePath: path, revisionId: "historical-revision", contentDigest: "old", generation: "1", ownerIds: ["owner-is-not-a-binding"])
        }
        let manifest = try JSONEncoder().encode(InstallManifest(entries: entries))
        try write(String(decoding: manifest, as: UTF8.self), manifestURL)
        let p = profile(base), root = InventoryRoot(profileID: profile(base).id, directory: skillsURL, format: .skills)
        let source = InventoryCatalog.managementSource(manifestURL: manifestURL, roots: [root], profiles: [p])
        let authorization = try ReadOnlyInventoryAuthorization(roots: [skillsURL, manifestURL])
        let result = await LocalAssetInventoryReader().scan(profiles: [p], roots: [root], authorization: authorization, managementSources: [source])
        XCTAssertEqual(result.confirmedInstanceCount, 1)
        XCTAssertEqual(result.managementRecords.count, 2)
        XCTAssertEqual(result.managementRecords.filter { $0.state == .missing }.count, 1)
        XCTAssertEqual(result.managementRecords.filter { $0.instanceID != nil }.count, 1)
        XCTAssertEqual(result.instances.first?.source, "存在历史管理记录／归属未验证")
        XCTAssertEqual(result.assets.first?.name, "review")
        XCTAssertFalse(result.instances.first?.runtimeVerified ?? true)
    }

    func testCorruptOrUnauthorizedManifestCannotHideLocalAssets() async throws {
        let base = try temporary(), skillsURL = base.appendingPathComponent("skills"), manifestURL = base.appendingPathComponent("state/install-manifest.json")
        try skill(skillsURL.appendingPathComponent("review"))
        try write("{broken", manifestURL)
        let p = profile(base), root = InventoryRoot(profileID: profile(base).id, directory: skillsURL, format: .skills)
        let source = InventoryCatalog.managementSource(manifestURL: manifestURL, roots: [root], profiles: [p])
        let authorized = try ReadOnlyInventoryAuthorization(roots: [skillsURL, manifestURL])
        let result = await LocalAssetInventoryReader().scan(profiles: [p], roots: [root], authorization: authorized, managementSources: [source])
        XCTAssertEqual(result.confirmedInstanceCount, 1)
        XCTAssertTrue(result.managementRecords.isEmpty)
        XCTAssertTrue(result.issues.contains { $0.kind == .metadataInvalid })
        let denied = try ReadOnlyInventoryAuthorization(roots: [skillsURL])
        let unapproved = await LocalAssetInventoryReader().scan(profiles: [p], roots: [root], authorization: denied, managementSources: [source])
        XCTAssertEqual(unapproved.confirmedInstanceCount, 1)
        XCTAssertTrue(unapproved.issues.contains { $0.kind == .unauthorized })
    }

    func testManifestLocationMappingRejectsAmbiguousProjectsAndProfileHomes() throws {
        let base = try temporary(), a = profile(base.appendingPathComponent("a")), b = profile(base.appendingPathComponent("b"))
        let roots = [InventoryRoot(profileID: a.id, directory: base.appendingPathComponent("a/skills"), format: .skills),
                     InventoryRoot(profileID: b.id, directory: base.appendingPathComponent("b/skills"), format: .skills)]
        let source = InventoryCatalog.managementSource(manifestURL: base.appendingPathComponent("manifest.json"), roots: roots, profiles: [a,b])
        XCTAssertNil(source.locations["claudeUserSkillLink"])
    }

    func testGrokExtraPathsAndCompatibilityDeclarationsNeverGuessEnvironmentOverrides() async throws {
        let base = try temporary(), config = base.appendingPathComponent("grok/config.toml"), shared = base.appendingPathComponent("extra/review"), compat = base.appendingPathComponent(".claude/skills")
        try skill(shared)
        try skill(compat.appendingPathComponent("review"))
        try write("[skills]\npaths = [\"\(shared.path)\"]\ndisabled = ['review']\n[compat.claude]\nskills = false\n", config)
        let p = profile(base.appendingPathComponent("grok"), product: .grok)
        let roots = [InventoryRoot(profileID: p.id, directory: config, format: .grokConfiguration),
                     InventoryRoot(profileID: p.id, directory: compat, format: .skills)]
        let result = try await scan([p], roots, extra: [shared])
        XCTAssertEqual(result.confirmedInstanceCount, 2)
        XCTAssertTrue(result.exposures.allSatisfy { $0.visibility == .unknown })
        XCTAssertTrue(result.exposures.contains { $0.ruleEvidence.contains("compat.claude.skills=false") })
        XCTAssertTrue(result.exposures.allSatisfy { $0.ruleEvidence.contains("skills.disabled") })
        XCTAssertTrue(result.exposures.contains { $0.slot == "skills.paths" })
    }

    func testAntigravityGlobalSharedDirectoryRequiresManifestAndCatalogDoesNotInventReader() throws {
        let base = try temporary()
        let p = LocalAgentProfile(product: .antigravity, configurationRoot: base.appendingPathComponent(".gemini/config"), version: "1.5.16")
        let roots = InventoryCatalog.roots(profile: p, home: base)
        XCTAssertFalse(roots.contains { $0.directory.path == base.appendingPathComponent(".agents/skills").path })
        XCTAssertTrue(roots.contains { $0.format == .antigravityManifest })
    }

    func testOrdinaryRulesMarkdownAndNestedGrokCommandsAreUnconfirmedNotNativeAssetCounts() async throws {
        let base = try temporary(), rules = base.appendingPathComponent("rules"), commands = base.appendingPathComponent("commands")
        try write("Ordinary always-on instructions", rules.appendingPathComponent("ordinary.md"))
        try write("---\ntrigger: glob\nglobs:\n  - src/**\n---\nRule", rules.appendingPathComponent("conditional.md"))
        try write("Nested not confirmed", commands.appendingPathComponent("nested/review.md"))
        let a = profile(base, product: .antigravity), b = profile(base, product: .grok)
        let roots = [InventoryRoot(profileID: a.id, directory: rules, format: .rules), InventoryRoot(profileID: b.id, directory: commands, format: .commands)]
        let result = try await scan([a,b], roots)
        XCTAssertEqual(result.confirmedInstanceCount, 1)
        XCTAssertEqual(result.assets.first?.kind, .rule)
        XCTAssertEqual(result.exposures.filter { $0.instanceID == nil }.count, 2)
    }

    func testPartialFailureAtKnownEntranceKeepsOldEntityStaleAlongsideCurrentError() async throws {
        let base = try temporary(), skillsURL = base.appendingPathComponent("skills"), package = skillsURL.appendingPathComponent("review")
        try skill(package)
        let p = profile(base), root = InventoryRoot(profileID: profile(base).id, directory: skillsURL, format: .skills)
        let first = try await scan([p], [root])
        let metadataURL = package.appendingPathComponent("SKILL.md")
        XCTAssertEqual(chmod(metadataURL.path, 0), 0)
        defer { chmod(metadataURL.path, 0o600) }
        let result = try await scan([p], [root], previous: first)
        XCTAssertEqual(result.confirmedInstanceCount, 0)
        XCTAssertEqual(result.staleInstanceCount, 1)
        XCTAssertEqual(result.exposures.first?.visibility, .unresolved)
        XCTAssertEqual(result.exposures.first?.stale, true)
        XCTAssertTrue(result.exposures.first?.instanceID != nil)
    }

    func testProgressReportsEveryRootAndHistoricalSourceInOneGeneration() async throws {
        let base = try temporary(), skillsURL = base.appendingPathComponent("skills"), missing = base.appendingPathComponent("missing"), manifest = base.appendingPathComponent("install-manifest.json")
        try skill(skillsURL.appendingPathComponent("review"))
        try write("{\"schemaVersion\":1,\"entries\":[]}", manifest)
        let p = profile(base)
        let roots = [InventoryRoot(profileID: p.id, directory: skillsURL, format: .skills), InventoryRoot(profileID: p.id, directory: missing, format: .skills)]
        let authorization = try ReadOnlyInventoryAuthorization(roots: roots.map(\.directory) + [manifest])
        let recorder = InventoryProgressRecorder()
        let source = InventoryCatalog.managementSource(manifestURL: manifest, roots: roots, profiles: [p])
        let result = await LocalAssetInventoryReader().scan(profiles: [p], roots: roots, authorization: authorization,
            generation: 42, managementSources: [source], onProgress: { recorder.record($0) })
        let events = recorder.values
        XCTAssertEqual(events.count, 6)
        XCTAssertEqual(events.map(\.phase), [.started,.finished,.started,.finished,.started,.finished])
        XCTAssertEqual(events.map(\.completed), [0,1,1,2,2,3])
        XCTAssertTrue(events.allSatisfy { $0.total == 3 && $0.generation == 42 })
        XCTAssertEqual(events.filter { $0.phase == .finished }.map(\.coverage), result.roots.map { Optional($0.coverage) })
    }

    func testCancellationProgressFinishesEachRootAndRetainsPreviousFactsAsStale() async throws {
        let base = try temporary(), a = base.appendingPathComponent("a"), b = base.appendingPathComponent("b")
        try skill(a.appendingPathComponent("review")); try skill(b.appendingPathComponent("copy"))
        let p = profile(base), roots = [InventoryRoot(profileID: profile(base).id, directory: a, format: .skills), InventoryRoot(profileID: profile(base).id, directory: b, format: .skills)]
        let first = try await scan([p], roots)
        let authorization = try ReadOnlyInventoryAuthorization(roots: roots.map(\.directory))
        let recorder = InventoryProgressRecorder()
        let result = await LocalAssetInventoryReader().scan(profiles: [p], roots: roots, authorization: authorization, previous: first,
            onProgress: { event in
                recorder.record(event)
                if event.phase == .started { withUnsafeCurrentTask { $0?.cancel() } }
            })
        XCTAssertEqual(result.confirmedInstanceCount, 0)
        XCTAssertEqual(result.staleInstanceCount, 2)
        XCTAssertTrue(result.roots.allSatisfy { $0.coverage == .canceled })
        XCTAssertEqual(recorder.values.map(\.completed), [0,1,1,2])
        XCTAssertTrue(recorder.values.filter { $0.phase == .finished }.allSatisfy { $0.coverage == .canceled })
    }

    func testMetadataDisappearingAfterListingIsChangedNotCompleteOrDeleted() async throws {
        let base = try temporary(), skillsURL = base.appendingPathComponent("skills"), metadataURL = skillsURL.appendingPathComponent("review/SKILL.md")
        try skill(skillsURL.appendingPathComponent("review"))
        let p = profile(base), root = InventoryRoot(profileID: profile(base).id, directory: skillsURL, format: .skills)
        let first = try await scan([p], [root])
        let authorization = try ReadOnlyInventoryAuthorization(roots: [skillsURL])
        let once = InventoryOnce()
        let hooks = InventoryReadHooks(beforeMetadataRead: { url in
            if url.path == metadataURL.path { once.perform { try? FileManager.default.removeItem(at: metadataURL) } }
        })
        let result = await LocalAssetInventoryReader(hooks: hooks).scan(profiles: [p], roots: [root], authorization: authorization, previous: first)
        XCTAssertEqual(result.roots.first?.coverage, .partial)
        XCTAssertTrue(result.issues.contains { $0.kind == .changedDuringScan })
        XCTAssertEqual(result.confirmedInstanceCount, 0)
        XCTAssertEqual(result.staleInstanceCount, 1)
    }

    func testListedPackageDisappearingBeforeOpenIsChangedAndPreservesOldSnapshot() async throws {
        let base = try temporary(), skillsURL = base.appendingPathComponent("skills"), package = skillsURL.appendingPathComponent("review")
        try skill(package)
        let p = profile(base), root = InventoryRoot(profileID: profile(base).id, directory: skillsURL, format: .skills)
        let first = try await scan([p], [root])
        let authorization = try ReadOnlyInventoryAuthorization(roots: [skillsURL]), once = InventoryOnce()
        let hooks = InventoryReadHooks(directoryDidList: { url in
            if url.path == skillsURL.path { once.perform { try? FileManager.default.removeItem(at: package) } }
        })
        let result = await LocalAssetInventoryReader(hooks: hooks).scan(profiles: [p], roots: [root], authorization: authorization, previous: first)
        XCTAssertEqual(result.roots.first?.coverage, .partial)
        XCTAssertTrue(result.issues.contains { $0.kind == .changedDuringScan })
        XCTAssertEqual(result.staleInstanceCount, 1)
        XCTAssertEqual(result.confirmedInstanceCount, 0)
    }

    func testCommandReplacementCannotAttachNewMetadataToOldPhysicalIdentity() async throws {
        let base = try temporary(), commands = base.appendingPathComponent("commands"), file = commands.appendingPathComponent("review.md")
        try write("Original command", file)
        let p = profile(base), root = InventoryRoot(profileID: profile(base).id, directory: commands, format: .commands)
        let first = try await scan([p], [root])
        let authorization = try ReadOnlyInventoryAuthorization(roots: [commands]), once = InventoryOnce()
        let hooks = InventoryReadHooks(beforeMetadataRead: { url in
            if url.path == file.path {
                once.perform {
                    try? FileManager.default.removeItem(at: file)
                    try? Data("Replacement command".utf8).write(to: file)
                }
            }
        })
        let result = await LocalAssetInventoryReader(hooks: hooks).scan(profiles: [p], roots: [root], authorization: authorization, previous: first)
        XCTAssertEqual(result.roots.first?.coverage, .partial)
        XCTAssertTrue(result.issues.contains { $0.kind == .changedDuringScan })
        XCTAssertEqual(result.staleInstanceCount, 1)
        XCTAssertEqual(result.confirmedInstanceCount, 0)
    }

    func testUserControlledAncestorSymlinkNeedsSeparateTargetAuthorization() async throws {
        let base = try temporary(), actual = base.appendingPathComponent("private/skills"), alias = base.appendingPathComponent("agent"), requested = alias.appendingPathComponent("skills")
        try skill(actual.appendingPathComponent("review"))
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: actual.deletingLastPathComponent())
        let p = profile(alias), root = InventoryRoot(profileID: profile(alias).id, directory: requested, format: .skills)
        let denied = try await scan([p], [root])
        XCTAssertEqual(denied.confirmedInstanceCount, 0)
        XCTAssertEqual(denied.roots.first?.coverage, .denied)
        XCTAssertTrue(denied.issues.contains { $0.kind == .unauthorized })
        let allowed = try await scan([p], [root], extra: [actual])
        XCTAssertEqual(allowed.confirmedInstanceCount, 1)
    }

    func testPresetSlotBudgetKeepsAlreadyObservedSlotAndMarksUnseenSlotStale() async throws {
        let base = try temporary(), config = base.appendingPathComponent("config.toml")
        try write("[tui.presets.1]\ninput='one'\n[tui.presets.2]\ninput='two'\n", config)
        let p = profile(base), root = InventoryRoot(profileID: profile(base).id, directory: config, format: .codexPresets)
        let first = try await scan([p], [root])
        let result = try await scan([p], [root], budget: InventoryScanBudget(maxNodesPerRoot: 3), previous: first)
        XCTAssertEqual(result.roots.first?.coverage, .limitReached)
        XCTAssertEqual(result.confirmedInstanceCount, 1)
        XCTAssertEqual(result.staleInstanceCount, 1)
        XCTAssertEqual(result.roots.first?.observedInstanceIDs.count, 1)
    }

    func testHistoricalSourceCancellationRetainsExplicitCoverageClassification() async throws {
        let base = try temporary(), skillsURL = base.appendingPathComponent("skills"), manifest = base.appendingPathComponent("install-manifest.json")
        try skill(skillsURL.appendingPathComponent("review"))
        try write("{\"schemaVersion\":1,\"entries\":[]}", manifest)
        let p = profile(base), root = InventoryRoot(profileID: profile(base).id, directory: skillsURL, format: .skills)
        let source = InventoryCatalog.managementSource(manifestURL: manifest, roots: [root], profiles: [p])
        let authorization = try ReadOnlyInventoryAuthorization(roots: [skillsURL,manifest]), recorder = InventoryProgressRecorder()
        let result = await LocalAssetInventoryReader().scan(profiles: [p], roots: [root], authorization: authorization,
            managementSources: [source], onProgress: { event in
                recorder.record(event)
                if event.phase == .started && event.completed == 1 { withUnsafeCurrentTask { $0?.cancel() } }
            })
        XCTAssertEqual(result.confirmedInstanceCount, 1)
        XCTAssertEqual(result.roots.last?.coverage, .canceled)
        XCTAssertEqual(recorder.values.last?.coverage, .canceled)
        XCTAssertEqual(recorder.values.last?.completed, 2)
    }

    func testSlowMetadataChunkHonorsElapsedBudgetAndRetainsOldEntityStale() async throws {
        let base = try temporary(), skillsURL = base.appendingPathComponent("skills")
        try skill(skillsURL.appendingPathComponent("review"))
        let p = profile(base), root = InventoryRoot(profileID: profile(base).id, directory: skillsURL, format: .skills)
        let first = try await scan([p], [root])
        let authorization = try ReadOnlyInventoryAuthorization(roots: [skillsURL])
        let hooks = InventoryReadHooks(afterMetadataChunkRead: { Thread.sleep(forTimeInterval: 0.06) })
        let reader = LocalAssetInventoryReader(budget: InventoryScanBudget(secondsPerRoot: 0.02), hooks: hooks)
        let result = await reader.scan(profiles: [p], roots: [root], authorization: authorization, previous: first)
        XCTAssertEqual(result.roots.first?.coverage, .limitReached)
        XCTAssertEqual(result.confirmedInstanceCount, 0)
        XCTAssertEqual(result.staleInstanceCount, 1)
        XCTAssertTrue(result.issues.contains { $0.kind == .limitReached })
    }

    @MainActor
    func testPausedWorkerReadDoesNotBlockMainActorAndCooperatesWithCancellation() async throws {
        let base = try temporary(), skillsURL = base.appendingPathComponent("skills")
        try skill(skillsURL.appendingPathComponent("review"))
        let p = profile(base), root = InventoryRoot(profileID: profile(base).id, directory: skillsURL, format: .skills)
        let first = try await scan([p], [root])
        let authorization = try ReadOnlyInventoryAuthorization(roots: [skillsURL])
        let entered = expectation(description: "Background metadata reader entered")
        let gate = InventoryReadPause()
        let reader = LocalAssetInventoryReader(hooks: InventoryReadHooks(beforeMetadataRead: { _ in gate.pause(entered: entered) }))
        let scan = Task {
            await reader.scan(profiles: [p], roots: [root], authorization: authorization, previous: first)
        }
        await fulfillment(of: [entered], timeout: 3)
        // This MainActor continuation must run while the filesystem worker is still held.
        XCTAssertTrue(gate.isPaused)
        XCTAssertFalse(gate.wasMainThread)
        scan.cancel()
        gate.resume()
        let result = await scan.value
        XCTAssertEqual(result.roots.first?.coverage, .canceled)
        XCTAssertEqual(result.staleInstanceCount, 1)
        XCTAssertEqual(result.confirmedInstanceCount, 0)
    }

    func testLargeDirectoryStopsAtEnumerationBudgetWithoutClaimingEmptyCompleteInventory() async throws {
        let base = try temporary(), skillsURL = base.appendingPathComponent("skills")
        try skill(skillsURL.appendingPathComponent("review"))
        let p = profile(base), root = InventoryRoot(profileID: profile(base).id, directory: skillsURL, format: .skills)
        let first = try await scan([p], [root])
        for index in 0..<100 { try write("ignored regular file", skillsURL.appendingPathComponent("other-\(index).txt")) }
        let result = try await scan([p], [root], budget: InventoryScanBudget(maxNodesPerRoot: 20), previous: first)
        XCTAssertEqual(result.roots.first?.coverage, .limitReached)
        XCTAssertEqual(result.confirmedInstanceCount, 0)
        XCTAssertEqual(result.staleInstanceCount, 1)
        XCTAssertFalse(result.isComplete)
    }

    /// Opt-in only: aggregate evidence, no asset names, local paths, bodies, or secrets in output.
    func testLiveAuthorizedKnownDirectoriesAggregateOnly() async throws {
        guard ProcessInfo.processInfo.environment["AGENT_HUB_LIVE_INVENTORY"] == "1" else {
            throw XCTSkip("Explicit live read-only inventory validation is opt-in")
        }
        let catalog = InventoryCatalog.standard(home: URL(fileURLWithPath: NSHomeDirectory()))
        let authorization = try ReadOnlyInventoryAuthorization(roots: catalog.roots.map(\.directory))
        let result = await LocalAssetInventoryReader().scan(profiles: catalog.profiles, roots: catalog.roots, authorization: authorization)
        let shared = result.instances.filter { Set(result.exposures(for: $0.id).map(\.profileID)).count > 1 }.count
        let sameName = Dictionary(grouping: result.assets, by: \.name).values.filter { $0.count > 1 }.count
        let summary: [String: Any] = [
            "profiles": result.profiles.count, "roots": result.roots.count,
            "assets": result.assets.count, "confirmedInstances": result.confirmedInstanceCount,
            "sharedPhysicalInstances": shared, "sameNameIndependentGroups": sameName,
            "exposures": result.exposures.count, "unresolvedEntrances": result.exposures.filter { $0.instanceID == nil }.count,
            "coverage": Dictionary(grouping: result.roots, by: { $0.coverage.rawValue }).mapValues(\.count),
            "issues": Dictionary(grouping: result.issues, by: { $0.kind.rawValue }).mapValues(\.count),
            "runtimeVerified": result.instances.filter(\.runtimeVerified).count,
        ]
        let data = try JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys])
        print("LIVE_INVENTORY_AGGREGATE " + String(decoding: data, as: UTF8.self))
        XCTAssertEqual(result.profiles.count, LocalAgentProduct.allCases.count)
        XCTAssertFalse(result.instances.contains(where: \.runtimeVerified))
        XCTAssertEqual(result.assets.count, result.instances.count)
        for p in result.profiles {
            XCTAssertEqual(result.confirmedCount(profileID: p.id), Set(result.exposures(profileID: p.id).compactMap(\.instanceID)).count)
        }
    }
}

private final class InventoryProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [InventoryScanProgress] = []
    func record(_ event: InventoryScanProgress) { lock.withLock { events.append(event) } }
    var values: [InventoryScanProgress] { lock.withLock { events } }
}

private final class InventoryOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var performed = false
    func perform(_ body: () -> Void) {
        lock.withLock {
            guard !performed else { return }
            performed = true
            body()
        }
    }
}

private final class InventoryReadPause: @unchecked Sendable {
    private let lock = NSLock()
    private let release = DispatchSemaphore(value: 0)
    private var paused = false
    private var mainThread = false
    var isPaused: Bool { lock.withLock { paused } }
    var wasMainThread: Bool { lock.withLock { mainThread } }
    func pause(entered: XCTestExpectation) {
        lock.withLock { paused = true; mainThread = Thread.isMainThread }
        entered.fulfill()
        _ = release.wait(timeout: .now() + 2)
        lock.withLock { paused = false }
    }
    func resume() { release.signal() }
}
