import AgentHubContract
import Darwin
import Foundation
import XCTest
@testable import AgentHubCore

final class LocalExternalSkillInstallerTests: XCTestCase, @unchecked Sendable {
    private func temporary() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("external-skill-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }; return url
    }
    private func write(_ text: String, _ url: URL, executable: Bool = false) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: executable ? 0o700 : 0o600], ofItemAtPath: url.path)
    }
    private func request(_ root: URL, product: LocalAgentProduct = .claude, project: Bool = false,
                         existing: ManagedInstallationRecord? = nil, body: String = "first", slug: String = "review",
                         replace: ManagedSkillReplacePolicy = .preserveUnmanaged) throws -> LocalExternalSkillInstallRequest {
        let source = root.appendingPathComponent("source-directory-has-another-name")
        try write("---\nname: \(slug)\ndescription: Example external skill\n---\n\(body)\n", source.appendingPathComponent("SKILL.md"))
        try write("#!/bin/sh\necho example\n", source.appendingPathComponent("scripts/check.sh"), executable: true)
        return LocalExternalSkillInstallRequest(pluginID: "example-skills", externalID: "external-123", externalName: "review", title: "Review",
            sourceDirectory: source, authorization: try ManagedInstallationAuthorization(home: root.appendingPathComponent("home"), product: product,
                projectDirectory: project ? root.appendingPathComponent("project") : nil), existingInstallationID: existing?.id,
            replacePolicy: replace)
    }
    func testOfflineInstallUpdateAndUninstallForEveryProductAndScope() async throws {
        for product in LocalAgentProduct.allCases {
            for project in [false, true] {
                let root = try temporary(), state = root.appendingPathComponent("state"), installer = LocalExternalSkillInstaller(stateDirectory: state)
                let input = try request(root, product: product, project: project)
                let first = try await installer.apply(input)
                XCTAssertEqual(first.identity, .localOnly); XCTAssertFalse(first.receiptPending)
                XCTAssertEqual(first.slug, "review")
                guard case .externalPlugin(let plugin, let external, let name, nil, nil, let digest) = first.origin else { return XCTFail("Expected external origin") }
                XCTAssertEqual(plugin, "example-skills"); XCTAssertEqual(external, "external-123"); XCTAssertEqual(name, "review")
                XCTAssertEqual(digest, first.outputDigest)
                let status = await installer.status(record: first); XCTAssertEqual(status, .intact)
                XCTAssertTrue(FileManager.default.isExecutableFile(atPath: first.entityURL.appendingPathComponent("scripts/check.sh").path))
                let nextInput = try request(root, product: product, project: project, existing: first, body: "second")
                let next = try await installer.apply(nextInput)
                XCTAssertEqual(next.id, first.id); XCTAssertNotEqual(next.outputDigest, first.outputDigest)
                let records = try await ManagedInstallationStore(directory: state).records(identity: .localOnly); XCTAssertEqual(records, [next])
                try await installer.uninstall(id: next.id, authorization: nextInput.authorization)
                XCTAssertFalse(FileManager.default.fileExists(atPath: next.entityURL.path))
                let empty = try await ManagedInstallationStore(directory: state).records(); XCTAssertTrue(empty.isEmpty)
                if let manifest = nextInput.authorization.manifestURL {
                    let object = try JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as! [String: Any]
                    XCTAssertEqual((object["entries"] as? [[String: String]])?.count, 0)
                }
            }
        }
    }
    func testUnownedExistingDirectoryCannotBeClaimedEvenWithIdenticalBytes() async throws {
        let root = try temporary(), installer = LocalExternalSkillInstaller(stateDirectory: root.appendingPathComponent("state"))
        let input = try request(root)
        let target = input.authorization.rootURL.appendingPathComponent("review")
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: input.sourceDirectory, to: target)
        do { _ = try await installer.apply(input); XCTFail() }
        catch let error as ManagedInstallationError { XCTAssertEqual(error, .unownedTarget) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.appendingPathComponent("SKILL.md").path))
    }
    func testModifiedTargetStopsUpdateAndUninstallWithoutChangingUserFile() async throws {
        let root = try temporary(), installer = LocalExternalSkillInstaller(stateDirectory: root.appendingPathComponent("state"))
        let first = try await installer.apply(request(root))
        let target = first.entityURL.appendingPathComponent("SKILL.md")
        try write("user changed this", target)
        let modified = await installer.status(record: first); XCTAssertEqual(modified, .modified)
        let update = try request(root, existing: first, body: "second")
        do { _ = try await installer.apply(update); XCTFail() }
        catch let error as ManagedInstallationError { XCTAssertEqual(error, .modifiedTarget) }
        do { try await installer.uninstall(id: first.id, authorization: update.authorization); XCTFail() }
        catch let error as ManagedInstallationError { XCTAssertEqual(error, .modifiedTarget) }
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "user changed this")
    }
    func testWrongIdentityAndProductCannotUpdateOrRemove() async throws {
        let root = try temporary(), state = root.appendingPathComponent("state"), installer = LocalExternalSkillInstaller(stateDirectory: state)
        let first = try await installer.apply(request(root, product: .codex))
        let wrong = try ManagedInstallationAuthorization(home: root.appendingPathComponent("home"), product: .grok)
        do { try await installer.uninstall(id: first.id, authorization: wrong); XCTFail() }
        catch let error as ManagedInstallationError { XCTAssertEqual(error, .ownershipMismatch) }
        let other = ManagedInstallationIdentity(serviceURL: "https://hub.example", accountID: UUID().uuidString, deviceID: UUID().uuidString)
        let right = try ManagedInstallationAuthorization(home: root.appendingPathComponent("home"), product: .codex)
        do { try await installer.uninstall(id: first.id, identity: other, authorization: right); XCTFail() }
        catch let error as ManagedInstallationError { XCTAssertEqual(error, .ownershipMismatch) }
        let status = await installer.status(record: first); XCTAssertEqual(status, .intact)
    }
    func testUnsafeSkillSourcesAndInvalidSlugsAreRefusedWithoutWritingTarget() async throws {
        let root = try temporary(), installer = LocalExternalSkillInstaller(stateDirectory: root.appendingPathComponent("state"))
        let input = try request(root, slug: "Invalid_Name")
        do { _ = try await installer.apply(input); XCTFail() }
        catch is SkillIntakeError { }
        _ = try request(root)
        try FileManager.default.createSymbolicLink(at: input.sourceDirectory.appendingPathComponent("link"), withDestinationURL: root)
        do { _ = try await installer.apply(input); XCTFail() }
        catch let error as SkillIntakeError { XCTAssertEqual(error, .symlinkRejected(path: "link")) }
        try FileManager.default.removeItem(at: input.sourceDirectory.appendingPathComponent("link"))
        try write("---\r\nname: review\r\n---\r\n", input.sourceDirectory.appendingPathComponent("SKILL.md"))
        do { _ = try await installer.apply(input); XCTFail() }
        catch let error as SkillIntakeError { XCTAssertEqual(error, .carriageReturn(path: "SKILL.md")) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: input.authorization.rootURL.appendingPathComponent("review").path))
    }
    func testRecoveryFinishesAdmittedExternalInstallAndKeepsExternalOrigin() async throws {
        let root = try temporary(), state = root.appendingPathComponent("state"), input = try request(root)
        struct Crash: Error { }
        let failing = LocalExternalSkillInstaller(stateDirectory: state, hooks: ManagedInstallerHooks(afterCommit: { throw Crash() }))
        do { _ = try await failing.apply(input); XCTFail() } catch is Crash { }
        let pending = try await ManagedInstallationStore(directory: state).hasPendingRecovery(); XCTAssertTrue(pending)
        let restarted = LocalExternalSkillInstaller(stateDirectory: state)
        let recovered = try await restarted.recover(authorization: input.authorization)
        XCTAssertEqual(recovered.count, 1)
        guard let record = recovered.first, case .externalPlugin = record.origin else { return XCTFail("Lost external origin") }
        XCTAssertFalse(record.receiptPending)
        let status = await restarted.status(record: record); XCTAssertEqual(status, .intact)
        let clear = try await ManagedInstallationStore(directory: state).hasPendingRecovery(); XCTAssertFalse(clear)
    }
    func testUninstallPreservesPreexistingAntigravityEntryAndUnrelatedEntries() async throws {
        let root = try temporary(), state = root.appendingPathComponent("state"), input = try request(root, product: .antigravity)
        let manifest = try XCTUnwrap(input.authorization.manifestURL)
        let text = "{\"entries\":[{\"path\":\"\(input.authorization.rootURL.path)\"},{\"path\":\"/example/unmanaged\",\"custom\":true}],\"other\":123}"
        try write(text, manifest)
        let installer = LocalExternalSkillInstaller(stateDirectory: state), record = try await installer.apply(input)
        try await installer.uninstall(id: record.id, authorization: input.authorization)
        XCTAssertEqual(try String(contentsOf: manifest, encoding: .utf8), text)
    }
    func testSchemaOneMigratesLosslesslyToExplicitHubOriginAndVersionTwo() async throws {
        let root = try temporary(), state = root.appendingPathComponent("state"), installer = LocalExternalSkillInstaller(stateDirectory: state)
        let record = try await installer.apply(request(root))
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as! [String: Any]
        object.removeValue(forKey: "origin"); object.removeValue(forKey: "manifestReferenceOwned")
        object["planID"] = "legacy-plan"; object["operationID"] = "legacy-operation"; object["attemptID"] = "legacy-attempt"
        object["ownerSetDigest"] = String(repeating: "d", count: 64); object["targetGroupID"] = "legacy-group"; object["receiptPending"] = true
        let legacy = try JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "records": [object], "pending": []])
        try ManagedDirectory(url: state, create: false).write(ManagedRecordFiles.fileName, data: legacy)
        let store = ManagedInstallationStore(directory: state), decoded = try await store.records()
        let first = try XCTUnwrap(decoded.first)
        XCTAssertEqual(first.fileHashes, record.fileHashes); XCTAssertEqual(first.fileIdentities, record.fileIdentities)
        XCTAssertEqual(first.filesystemIdentity, record.filesystemIdentity)
        XCTAssertEqual(first.origin, .hubRevision(assetID: record.assetID, revisionID: record.revisionID, bindingID: nil, planID: "legacy-plan",
            operationID: "legacy-operation", attemptID: "legacy-attempt", ownerSetDigest: String(repeating: "d", count: 64), targetGroupID: "legacy-group"))
        try await store.setAutomaticUpdates(id: first.id, identity: first.identity, enabled: false)
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: state.appendingPathComponent(ManagedRecordFiles.fileName))) as! [String: Any]
        XCTAssertEqual(saved["schemaVersion"] as? Int, 3)
        let migrated = try XCTUnwrap((saved["records"] as? [[String: Any]])?.first)
        XCTAssertNotNil(migrated["origin"])
        var expected = first; expected.automaticUpdates = false
        let reloaded = try await store.records(); XCTAssertEqual(reloaded, [expected])
    }
    func testExternalSkillWithBinarySignatureInstallsVerifiesDetectsDriftAndUninstalls() async throws {
        let root = try temporary(), state = root.appendingPathComponent("state"), installer = LocalExternalSkillInstaller(stateDirectory: state)
        let input = try request(root, product: .claude)
        let binaryBytes = Data([0x00, 0xFF, 0x89, 0x50, 0x4E, 0x47, 0xDE, 0xAD, 0xBE, 0xEF])
        try binaryBytes.write(to: input.sourceDirectory.appendingPathComponent("skill.sig"))
        let package = try ExternalSkillPackageReader.read(url: input.sourceDirectory)
        XCTAssertEqual(package.binaryFiles.map(\.relativePath), ["skill.sig"])
        XCTAssertNil(package.file("skill.sig")?.text)
        let installed = try await installer.apply(input)
        let installedSig = installed.entityURL.appendingPathComponent("skill.sig")
        XCTAssertEqual(try Data(contentsOf: installedSig), binaryBytes)
        let intact = await installer.status(record: installed); XCTAssertEqual(intact, .intact)
        try Data([0x01, 0x02]).write(to: installedSig)
        let modified = await installer.status(record: installed); XCTAssertEqual(modified, .modified)
        try binaryBytes.write(to: installedSig)
        try await installer.uninstall(id: installed.id, authorization: input.authorization)
        XCTAssertFalse(FileManager.default.fileExists(atPath: installed.entityURL.path))
    }
    func testTwoExternalAgentsShareOneEntityAndUninstallKeepsTheOther() async throws {
        let root = try temporary(), state = root.appendingPathComponent("state"), installer = LocalExternalSkillInstaller(stateDirectory: state)
        let claude = try await installer.apply(request(root, product: .claude))
        let codex = try await installer.apply(request(root, product: .codex))
        XCTAssertEqual(claude.centralEntityKey, codex.centralEntityKey)
        XCTAssertEqual(try linkTarget(claude.entityURL), try linkTarget(codex.entityURL))
        let updated = try await installer.apply(request(root, product: .claude, existing: claude, body: "second"))
        XCTAssertEqual(try String(contentsOf: codex.entityURL.appendingPathComponent("SKILL.md"), encoding: .utf8).contains("second"), true)
        let follow = externalSkillAddress(pluginID: "example-skills", externalID: "external-123", channel: .follow)
        XCTAssertEqual(claude.centralEntityKey, follow.key)
        XCTAssertNotEqual(updated.outputDigest, claude.outputDigest)
        XCTAssertEqual(updated.centralEntityKey, claude.centralEntityKey)
        try await installer.uninstall(id: claude.id, authorization: try ManagedInstallationAuthorization(home: root.appendingPathComponent("home"), product: .claude))
        XCTAssertFalse(FileManager.default.fileExists(atPath: claude.entityURL.path))
        XCTAssertTrue(try String(contentsOf: codex.entityURL.appendingPathComponent("SKILL.md"), encoding: .utf8).contains("second"))
        let again = try await installer.apply(request(root, product: .codex, existing: codex, body: "second"))
        XCTAssertEqual(again.id, codex.id)
        XCTAssertEqual(try linkTarget(again.entityURL), try linkTarget(codex.entityURL))
    }
    func testExplicitReplaceOverwritesSelectedRealDirectoryAndBackgroundDoesNot() async throws {
        let root = try temporary(), state = root.appendingPathComponent("state"), installer = LocalExternalSkillInstaller(stateDirectory: state)
        let input = try request(root, body: "package")
        let review = input.authorization.rootURL.appendingPathComponent("review")
        let sibling = input.authorization.rootURL.appendingPathComponent("other-skill/SKILL.md")
        try write("local edit", review.appendingPathComponent("SKILL.md"))
        try write("keep me", sibling)
        let outside = root.appendingPathComponent("outside")
        try write("secret", outside.appendingPathComponent("SKILL.md"))
        try FileManager.default.createSymbolicLink(at: input.authorization.rootURL.appendingPathComponent("linked"), withDestinationURL: outside)
        try await installer.migrateOwnedEntries()
        do { _ = try await installer.apply(input); XCTFail() }
        catch let error as ManagedInstallationError { XCTAssertEqual(error, .unownedTarget) }
        XCTAssertEqual(try String(contentsOf: review.appendingPathComponent("SKILL.md"), encoding: .utf8), "local edit")
        let replaced = try await installer.apply(request(root, body: "package", replace: .replaceSelectedDirectory))
        XCTAssertEqual(try linkTarget(replaced.entityURL), try XCTUnwrap(replaced.centralEntityURL).path)
        XCTAssertTrue(try String(contentsOf: replaced.entityURL.appendingPathComponent("SKILL.md"), encoding: .utf8).contains("package"))
        XCTAssertEqual(try String(contentsOf: sibling, encoding: .utf8), "keep me")
        XCTAssertEqual(try String(contentsOf: outside.appendingPathComponent("SKILL.md"), encoding: .utf8), "secret")
        var linked = stat()
        XCTAssertEqual(lstat(input.authorization.rootURL.appendingPathComponent("linked").path, &linked), 0)
        XCTAssertEqual(linked.st_mode & S_IFMT, S_IFLNK)

        let linkRoot = try temporary(), linkInstaller = LocalExternalSkillInstaller(stateDirectory: linkRoot.appendingPathComponent("state"))
        let linkInput = try request(linkRoot, slug: "linked", replace: .replaceSelectedDirectory)
        let linkOutside = linkRoot.appendingPathComponent("outside")
        try write("secret", linkOutside.appendingPathComponent("SKILL.md"))
        try FileManager.default.createDirectory(at: linkInput.authorization.rootURL, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linkInput.authorization.rootURL.appendingPathComponent("linked"), withDestinationURL: linkOutside)
        do { _ = try await linkInstaller.apply(linkInput); XCTFail() }
        catch let error as ManagedInstallationError { XCTAssertEqual(error, .unownedTarget) }
        XCTAssertEqual(try String(contentsOf: linkOutside.appendingPathComponent("SKILL.md"), encoding: .utf8), "secret")

        let legacyRoot = try temporary(), legacyState = legacyRoot.appendingPathComponent("state")
        let legacyInstaller = LocalExternalSkillInstaller(stateDirectory: legacyState)
        let legacy = try await legacyInstaller.apply(request(legacyRoot, body: "recorded"))
        let central = try XCTUnwrap(legacy.centralEntityURL)
        try FileManager.default.removeItem(at: legacy.entityURL)
        try FileManager.default.moveItem(at: central, to: legacy.entityURL)
        let ledger = legacyState.appendingPathComponent(ManagedRecordFiles.fileName)
        var object = try JSONSerialization.jsonObject(with: Data(contentsOf: ledger)) as! [String: Any]
        var records = object["records"] as! [[String: Any]]
        for index in records.indices {
            for key in ["centralEntityKey", "centralEntityURL", "entryIdentity", "linkTarget", "contentChannel", "migrationSourceID"] {
                records[index].removeValue(forKey: key)
            }
        }
        object["records"] = records
        try JSONSerialization.data(withJSONObject: object).write(to: ledger)
        try write("user changed", legacy.entityURL.appendingPathComponent("SKILL.md"))
        try await legacyInstaller.migrateOwnedEntries()
        let storedRecords = try await ManagedInstallationStore(directory: legacyState).records()
        let stored = try XCTUnwrap(storedRecords.first)
        XCTAssertNil(stored.centralEntityKey)
        do { _ = try await legacyInstaller.apply(request(legacyRoot, existing: stored, body: "fresh")); XCTFail() }
        catch let error as ManagedInstallationError { XCTAssertEqual(error, .modifiedTarget) }
        XCTAssertEqual(try String(contentsOf: legacy.entityURL.appendingPathComponent("SKILL.md"), encoding: .utf8), "user changed")
        let forced = try await legacyInstaller.apply(request(legacyRoot, existing: stored, body: "fresh", replace: .replaceSelectedDirectory))
        XCTAssertEqual(forced.centralEntityKey, externalSkillAddress(pluginID: "example-skills", externalID: "external-123", channel: .follow).key)
        XCTAssertEqual(try linkTarget(forced.entityURL), try XCTUnwrap(forced.centralEntityURL).path)
        XCTAssertTrue(try String(contentsOf: forced.entityURL.appendingPathComponent("SKILL.md"), encoding: .utf8).contains("fresh"))
        XCTAssertFalse(try String(contentsOf: forced.entityURL.appendingPathComponent("SKILL.md"), encoding: .utf8).contains("user changed"))
    }
    private func linkTarget(_ url: URL) throws -> String {
        var info = stat()
        XCTAssertEqual(lstat(url.path, &info), 0)
        XCTAssertEqual(info.st_mode & S_IFMT, S_IFLNK)
        return try FileManager.default.destinationOfSymbolicLink(atPath: url.path)
    }
}
