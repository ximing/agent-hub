import AgentHubContract
import Foundation
import XCTest
@testable import AgentHubCore

final class ManagedAssetInstallerTests: XCTestCase, @unchecked Sendable {
    private func assertEqual<T: Equatable>(_ actual: T, _ expected: T, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual, expected, file: file, line: line)
    }
    private func assertTrue(_ actual: Bool, file: StaticString = #filePath, line: UInt = #line) { XCTAssertTrue(actual, file: file, line: line) }
    private func assertFalse(_ actual: Bool, file: StaticString = #filePath, line: UInt = #line) { XCTAssertFalse(actual, file: file, line: line) }
    private func unwrap<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) throws -> T { try XCTUnwrap(value, file: file, line: line) }
    private let instant = Date(timeIntervalSince1970: 1_893_456_000)
    private let device = "66666666-6666-4666-8666-666666666666"
    private let account = "11111111-1111-4111-8111-111111111111"
    private let asset = "22222222-2222-4222-8222-222222222222"
    private let revision = "33333333-3333-4333-8333-333333333333"
    private let operation = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
    private func temporary() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("managed-production-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    private var identity: ManagedInstallationIdentity { .init(serviceURL: "https://hub.example", accountID: account, deviceID: device) }
    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    private func request(_ installer: ManagedAssetInstaller, authorization: ManagedInstallationAuthorization,
                         existing: ManagedInstallationRecord? = nil, body: String = "first", access: LocalInstallationAccess? = nil,
                         preflight captured: ManagedInstallationPreflight? = nil) async throws -> ManagedInstallationRequest {
        let preflight: ManagedInstallationPreflight
        if let captured { preflight = captured }
        else { preflight = try await installer.preflight(authorization: authorization, slug: "review", identity: identity,
            existingInstallationID: existing?.id, access: access) }
        let texts = ["SKILL.md": "---\nname: review\ndescription: 中文正式安装\n---\n\(body)\n", "references/note.txt": body]
        let digest = ContractCanonical.artifactTreeDigestV1(texts.map { ArtifactTreeDigestEntry(path: $0.key, text: $0.value) })
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("tests/fixtures/contract/deployment-plan.json"))
        var object = (try JSONSerialization.jsonObject(with: data) as! [String: Any])["value"] as! [String: Any]
        object["expiresAt"] = ISO8601DateFormatter().string(from: instant.addingTimeInterval(600))
        object["deviceId"] = device
        object["rootIdentityDigest"] = preflight.rootIdentityDigest
        var owners = object["ownerSet"] as! [[String: Any]]
        for index in owners.indices { owners[index]["resolvedRevisionId"] = revision }
        object["ownerSet"] = owners
        let decodedOwners = try JSONDecoder().decode([OwnerSetMember].self, from: JSONSerialization.data(withJSONObject: owners))
        object["ownerSetDigest"] = OwnerSetCanonical.hex(decodedOwners.map {
            .init(ownerId: $0.ownerId.raw, generation: $0.generation.raw, resolvedRevisionId: $0.resolvedRevisionId.raw,
                digest: $0.digest.raw, semantics: $0.semantics)
        })
        var op = (object["operations"] as! [[String: Any]])[0]
        op["kind"] = "replaceManagedDirectory"
        op["logicalPath"] = ["root": preflight.logicalRoot, "relativePath": preflight.relativePath]
        op["expectedExistingState"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(preflight.expectedState))
        op["outputDigest"] = digest
        op["artifactId"] = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
        op["adapterDigest"] = String(repeating: "d", count: 64)
        object["operations"] = [op]
        let plan = try JSONDecoder().decode(DeploymentPlan.self, from: JSONSerialization.data(withJSONObject: object))
        let expectation = try FrozenArtifactExpectation(plan: plan, operationID: operation)
        let ticketData = try JSONSerialization.data(withJSONObject: ["artifactId": "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa", "revisionId": revision,
            "url": "https://objects.example/verified", "digest": digest, "expiresAt": ISO8601DateFormatter().string(from: instant.addingTimeInterval(600))])
        let ticket = try JSONDecoder().decode(ArtifactDownloadTicket.self, from: ticketData)
        let envelope = try JSONSerialization.data(withJSONObject: ["layout": "tree", "files": texts])
        let payload = try await ArtifactDownloader(transport: ManagedPayloadTransport(bytes: envelope), now: { self.instant })
            .download(expectation: expectation, ticket: ticket)
        return ManagedInstallationRequest(identity: identity, assetID: asset, assetName: "Review", slug: "review",
            bindingID: nil, revisionID: revision, authorization: authorization, payload: payload, plan: plan,
            begin: .accepted(attemptId: "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee", startBefore: instant.addingTimeInterval(600)),
            existingInstallationID: existing?.id, access: access)
    }

    func testProductionTypedApplyInstallsEveryNativeProductAndBothScopesPersistsAcrossRestart() async throws {
        for product in LocalAgentProduct.allCases {
            for projectScope in [false, true] {
                let root = try temporary(), state = root.appendingPathComponent("state"), home = root.appendingPathComponent("home")
                let authorization = try ManagedInstallationAuthorization(home: home, product: product,
                    projectDirectory: projectScope ? root.appendingPathComponent("project") : nil)
                let installer = ManagedAssetInstaller(stateDirectory: state, now: { self.instant })
                let input = try await request(installer, authorization: authorization)
                let record = try await installer.apply(input)
                assertEqual(record.product, product)
                assertEqual(record.entityURL.path, authorization.rootURL.appendingPathComponent("review").path)
                assertEqual(try String(contentsOf: record.entityURL.appendingPathComponent("references/note.txt"), encoding: .utf8), "first")
                assertEqual(await installer.status(record: record), .intact)
                let saved = try await ManagedInstallationStore(directory: state).records(identity: identity)
                assertEqual(saved, [record])
                assertTrue(saved[0].receiptPending)
                assertEqual(saved[0].planID, input.plan.id.raw)
                if product == .antigravity && !projectScope {
                    let manifest = try Data(contentsOf: authorization.manifestURL!)
                    let object = try JSONSerialization.jsonObject(with: manifest) as! [String: Any]
                    assertTrue((object["entries"] as! [[String: String]]).contains { $0["path"] == authorization.rootURL.path })
                }
            }
        }
    }

    func testFormalDeploymentCoreTypedEntryDoesNotUseLegacyFixtureExecutor() async throws {
        let root = try temporary(), state = root.appendingPathComponent("state")
        let authorization = try ManagedInstallationAuthorization(home: root.appendingPathComponent("home"), product: .claude)
        let installer = ManagedAssetInstaller(stateDirectory: state)
        let input = try await request(installer, authorization: authorization)
        let record = try await DeploymentCore(stateDirectory: state).apply(request: input)
        assertEqual(try await ManagedInstallationStore(directory: state).records().count, 1)
        assertEqual(record.logicalRoot, "claudeUserSkills")
        assertTrue(FileManager.default.fileExists(atPath: record.entityURL.appendingPathComponent("SKILL.md").path))
    }

    func testUpdateReplacesOnlyOwnedUnmodifiedTreeAndRetainsNativeRecoveryJournal() async throws {
        let root = try temporary(), state = root.appendingPathComponent("state")
        let authorization = try ManagedInstallationAuthorization(home: root.appendingPathComponent("home"), product: .codex)
        let installer = ManagedAssetInstaller(stateDirectory: state, now: { self.instant })
        let first = try await installer.apply(request(installer, authorization: authorization))
        let next = try await installer.apply(request(installer, authorization: authorization, existing: first, body: "second"))
        assertEqual(next.id, first.id)
        XCTAssertNotEqual(next.fileHashes, first.fileHashes)
        assertEqual(try String(contentsOf: next.entityURL.appendingPathComponent("references/note.txt"), encoding: .utf8), "second")
        assertEqual(await installer.status(record: next), .intact)
        let journals = authorization.rootURL.appendingPathComponent(".filebackend/journal")
        assertFalse(try FileManager.default.contentsOfDirectory(atPath: journals.path).isEmpty)
    }

    func testUserModifiedFileAndSameBytesNewInodeBothBlockUpdate() async throws {
        let root = try temporary(), state = root.appendingPathComponent("state")
        let authorization = try ManagedInstallationAuthorization(home: root.appendingPathComponent("home"), product: .claude)
        let installer = ManagedAssetInstaller(stateDirectory: state, now: { self.instant })
        let first = try await installer.apply(request(installer, authorization: authorization))
        let input = try await request(installer, authorization: authorization, existing: first, body: "second")
        let file = first.entityURL.appendingPathComponent("references/note.txt")
        try write("User modification", to: file)
        do { _ = try await installer.apply(input); XCTFail("Must preserve user change") }
        catch ManagedInstallationError.modifiedTarget {}
        assertEqual(await installer.status(record: first), .modified)
        assertEqual(try String(contentsOf: file, encoding: .utf8), "User modification")
        // Restoring bytes does not restore the recorded physical file identity.
        try FileManager.default.removeItem(at: file)
        try write("first", to: file)
        assertEqual(await installer.status(record: first), .modified)
        assertEqual(try await ManagedInstallationStore(directory: state).records().first, first)
    }

    func testUnownedCopySharedTargetOtherAccountAndOtherDeviceAreNeverAdopted() async throws {
        let root = try temporary(), state = root.appendingPathComponent("state"), home = root.appendingPathComponent("home")
        let authorization = try ManagedInstallationAuthorization(home: home, product: .codex)
        let installer = ManagedAssetInstaller(stateDirectory: state, now: { self.instant })
        let first = try await installer.apply(request(installer, authorization: authorization))
        let other = ManagedInstallationIdentity(serviceURL: "https://other.example", accountID: account, deviceID: device)
        do { _ = try await installer.preflight(authorization: authorization, slug: "review", identity: other, existingInstallationID: first.id); XCTFail() }
        catch ManagedInstallationError.ownershipMismatch {}
        let anotherMac = ManagedInstallationIdentity(serviceURL: identity.serviceURL, accountID: account, deviceID: "99999999-9999-4999-8999-999999999999")
        do { _ = try await installer.preflight(authorization: authorization, slug: "review", identity: anotherMac, existingInstallationID: first.id); XCTFail() }
        catch ManagedInstallationError.ownershipMismatch {}
        let grok = try ManagedInstallationAuthorization(home: home, product: .grok)
        do { _ = try await installer.preflight(authorization: grok, slug: "review", identity: identity); XCTFail() }
        catch ManagedInstallationError.unownedTarget {}
        assertTrue(try await ManagedInstallationStore(directory: state).records(identity: other).isEmpty)
        let manual = try ManagedInstallationAuthorization(home: root.appendingPathComponent("manual"), product: .claude)
        try FileManager.default.createDirectory(at: manual.rootURL, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: first.entityURL, to: manual.rootURL.appendingPathComponent("review"))
        do { _ = try await installer.preflight(authorization: manual, slug: "review", identity: identity); XCTFail() }
        catch ManagedInstallationError.unownedTarget {}
    }

    func testSymlinkRootAndPermissionDeniedNeverCreateSuccessfulRecord() async throws {
        let root = try temporary(), home = root.appendingPathComponent("home"), outside = root.appendingPathComponent("outside"), state = root.appendingPathComponent("state")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(".claude"), withDestinationURL: outside)
        let installer = ManagedAssetInstaller(stateDirectory: state), authorization = try ManagedInstallationAuthorization(home: home, product: .claude)
        do { _ = try await installer.preflight(authorization: authorization, slug: "review", identity: identity); XCTFail() }
        catch ManagedInstallationError.invalidAuthorization {}
        assertTrue(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
        assertTrue(try await ManagedInstallationStore(directory: state).records().isEmpty)
        let denied = try ManagedInstallationAuthorization(home: root.appendingPathComponent("denied"), product: .codex)
        try FileManager.default.createDirectory(at: denied.rootURL, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: denied.rootURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: denied.rootURL.path) }
        do { _ = try await installer.preflight(authorization: denied, slug: "review", identity: identity); XCTFail() }
        catch {}
        assertTrue(try await ManagedInstallationStore(directory: state).records().isEmpty)
    }

    func testAntigravityPreservesOtherEntriesAndUserRemovalDisablesManagedUpdate() async throws {
        let root = try temporary(), state = root.appendingPathComponent("state")
        let authorization = try ManagedInstallationAuthorization(home: root.appendingPathComponent("home"), product: .antigravity)
        try write("{\"custom\":{\"keep\":true},\"entries\":[{\"path\":\"/third-party/skills\",\"custom\":7}]}", to: authorization.manifestURL!)
        let installer = ManagedAssetInstaller(stateDirectory: state, now: { self.instant })
        let first = try await installer.apply(request(installer, authorization: authorization))
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: authorization.manifestURL!)) as! [String: Any]
        assertEqual((object["custom"] as! [String: Bool])["keep"], true)
        assertEqual((object["entries"] as! [[String: Any]]).first?["custom"] as? Int, 7)
        try write("{\"entries\":[{\"path\":\"/third-party/skills\"}]}", to: authorization.manifestURL!)
        assertEqual(await installer.status(record: first), .modified)
        do { _ = try await installer.preflight(authorization: authorization, slug: "review", identity: identity, existingInstallationID: first.id); XCTFail() }
        catch ManagedInstallationError.modifiedTarget {}
        assertEqual(try await ManagedInstallationStore(directory: state).records().count, 1)
        let remaining = try String(contentsOf: authorization.manifestURL!, encoding: .utf8)
        assertFalse(remaining.contains(authorization.rootURL.path))
    }

    func testCorruptAntigravityManifestPreventsPackagePublicationAndRecord() async throws {
        let root = try temporary(), state = root.appendingPathComponent("state")
        let authorization = try ManagedInstallationAuthorization(home: root.appendingPathComponent("home"), product: .antigravity)
        try write("{broken", to: authorization.manifestURL!)
        let installer = ManagedAssetInstaller(stateDirectory: state)
        do { _ = try await installer.preflight(authorization: authorization, slug: "review", identity: identity); XCTFail() }
        catch ManagedInstallationError.modifiedTarget {}
        assertFalse(FileManager.default.fileExists(atPath: authorization.rootURL.appendingPathComponent("review").path))
        assertTrue(try await ManagedInstallationStore(directory: state).records().isEmpty)
        assertEqual(try String(contentsOf: authorization.manifestURL!, encoding: .utf8), "{broken")
    }

    func testAfterCommitInterruptionRecoversRecordAndPreflightReportsRecoveredIDWithoutRewriting() async throws {
        let root = try temporary(), state = root.appendingPathComponent("state")
        let authorization = try ManagedInstallationAuthorization(home: root.appendingPathComponent("home"), product: .claude)
        let interrupted = ManagedAssetInstaller(stateDirectory: state, now: { self.instant }, hooks: ManagedInstallerHooks(afterCommit: { throw ManagedInstallationError.recoveryRequired }))
        let input = try await request(interrupted, authorization: authorization)
        do { _ = try await interrupted.apply(input); XCTFail() } catch ManagedInstallationError.recoveryRequired {}
        let store = ManagedInstallationStore(directory: state)
        assertTrue(try await store.records().isEmpty)
        assertTrue(try await store.hasPendingRecovery())
        let restarted = ManagedAssetInstaller(stateDirectory: state, now: { self.instant })
        let preflight = try await restarted.preflight(authorization: authorization, slug: "review", identity: identity)
        XCTAssertNotNil(preflight.recoveredInstallationID)
        let record = try unwrap(try await store.records().first)
        assertEqual(record.id, preflight.recoveredInstallationID)
        assertFalse(try await store.hasPendingRecovery())
        assertEqual(await restarted.status(record: record), .intact)
        assertTrue(record.receiptPending)
    }

    func testRevokedAccessBeforeCommitLeavesStagingAndNoPublishedInstallation() async throws {
        let root = try temporary(), state = root.appendingPathComponent("state"), access = LocalInstallationAccess()
        let authorization = try ManagedInstallationAuthorization(home: root.appendingPathComponent("home"), product: .claude)
        let installer = ManagedAssetInstaller(stateDirectory: state, now: { self.instant }, hooks: ManagedInstallerHooks(beforeCommit: { access.invalidate() }))
        let input = try await request(installer, authorization: authorization, access: access)
        do { _ = try await installer.apply(input); XCTFail() } catch is CancellationError {}
        assertTrue(try await ManagedInstallationStore(directory: state).records().isEmpty)
        assertFalse(FileManager.default.fileExists(atPath: authorization.rootURL.appendingPathComponent("review").path))
        assertTrue(try FileManager.default.contentsOfDirectory(atPath: authorization.rootURL.path).contains { $0.hasPrefix(".agenthub-stage-") })
    }

    func testPreparedInterruptionCanRetryWithoutDeletingRecoveryEvidence() async throws {
        let root = try temporary(), state = root.appendingPathComponent("state")
        let authorization = try ManagedInstallationAuthorization(home: root.appendingPathComponent("home"), product: .claude)
        let broken = ManagedAssetInstaller(stateDirectory: state, now: { self.instant }, hooks: ManagedInstallerHooks(afterPrepared: { throw ManagedInstallationError.recoveryRequired }))
        let input = try await request(broken, authorization: authorization)
        do { _ = try await broken.apply(input); XCTFail() } catch ManagedInstallationError.recoveryRequired {}
        let installer = ManagedAssetInstaller(stateDirectory: state, now: { self.instant })
        let next = try await request(installer, authorization: authorization)
        let record = try await installer.apply(next)
        assertEqual(await installer.status(record: record), .intact)
        let data = try Data(contentsOf: state.appendingPathComponent("managed-installations.json"))
        assertTrue(String(decoding: data, as: UTF8.self).contains("abandoned"))
        assertFalse(try await ManagedInstallationStore(directory: state).hasPendingRecovery())
    }

    func testInterruptedStagedUpdateRetainsOldVersionAndRequiresFreshAdmission() async throws {
        let root = try temporary(), state = root.appendingPathComponent("state")
        let authorization = try ManagedInstallationAuthorization(home: root.appendingPathComponent("home"), product: .codex)
        let installer = ManagedAssetInstaller(stateDirectory: state, now: { self.instant })
        let first = try await installer.apply(request(installer, authorization: authorization))
        let broken = ManagedAssetInstaller(stateDirectory: state, now: { self.instant }, hooks: ManagedInstallerHooks(afterStaging: { throw ManagedInstallationError.recoveryRequired }))
        let update = try await request(broken, authorization: authorization, existing: first, body: "second")
        do { _ = try await broken.apply(update); XCTFail() } catch ManagedInstallationError.recoveryRequired {}
        assertEqual(try String(contentsOf: first.entityURL.appendingPathComponent("references/note.txt"), encoding: .utf8), "first")
        assertEqual(await installer.status(record: first), .intact)
        let records = try await installer.recover(identity: identity, authorization: authorization)
        assertEqual(records.count, 1)
        assertEqual(try String(contentsOf: first.entityURL.appendingPathComponent("references/note.txt"), encoding: .utf8), "first")
        assertEqual(await installer.status(record: records[0]), .intact)
        let fresh = try await request(installer, authorization: authorization, existing: first, body: "second")
        let updated = try await installer.apply(fresh)
        assertEqual(await installer.status(record: updated), .intact)
        assertEqual(try String(contentsOf: first.entityURL.appendingPathComponent("references/note.txt"), encoding: .utf8), "second")
    }

    func testRevokedQueuedPreflightDoesNotCreateNativeTargetAndStoreSettingsAreScoped() async throws {
        let root = try temporary(), state = root.appendingPathComponent("state"), access = LocalInstallationAccess()
        let authorization = try ManagedInstallationAuthorization(home: root.appendingPathComponent("home"), product: .claude)
        access.invalidate()
        let installer = ManagedAssetInstaller(stateDirectory: state, now: { self.instant })
        do { _ = try await installer.preflight(authorization: authorization, slug: "review", identity: identity, access: access); XCTFail() }
        catch is CancellationError {}
        assertFalse(FileManager.default.fileExists(atPath: authorization.rootURL.path))
        let record = try await installer.apply(request(installer, authorization: authorization))
        let store = ManagedInstallationStore(directory: state)
        try await store.setAutomaticUpdates(id: record.id, identity: identity, enabled: false)
        assertEqual(try await store.records().first?.automaticUpdates, false)
        try await store.markReceiptDelivered(id: record.id, identity: identity, planID: record.planID)
        assertEqual(try await store.records().first?.receiptPending, false)
    }

    func testManifestFailureAfterPackageCommitDoesNotPublishSuccessAndRecoveryPreservesUserFields() async throws {
        let root = try temporary(), state = root.appendingPathComponent("state")
        let authorization = try ManagedInstallationAuthorization(home: root.appendingPathComponent("home"), product: .antigravity)
        let url = authorization.manifestURL!
        let installer = ManagedAssetInstaller(stateDirectory: state, now: { self.instant }, hooks: ManagedInstallerHooks(beforeCommit: {
            // A concurrent config creator wins; the installer cannot overwrite it.
            try Data("{\"custom\":99,\"entries\":[{\"path\":\"/other/tool\"}]}".utf8).write(to: url)
        }))
        let input = try await request(installer, authorization: authorization)
        do { _ = try await installer.apply(input); XCTFail("Package alone is not installation success") } catch {}
        let store = ManagedInstallationStore(directory: state)
        assertTrue(try await store.records().isEmpty)
        assertTrue(try await store.hasPendingRecovery())
        assertTrue(FileManager.default.fileExists(atPath: authorization.rootURL.appendingPathComponent("review/SKILL.md").path))
        let retry = ManagedAssetInstaller(stateDirectory: state, now: { self.instant })
        let records = try await retry.recover(identity: identity, authorization: authorization)
        assertEqual(records.count, 1)
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        assertEqual(object["custom"] as? Int, 99)
        assertTrue((object["entries"] as! [[String: Any]]).contains { $0["path"] as? String == "/other/tool" })
        assertEqual(await retry.status(record: records[0]), .intact)
    }

    func testTurningOffAutomaticUpdatesInvalidatesAnAlreadyDownloadedUpdateIntent() async throws {
        let root = try temporary(), state = root.appendingPathComponent("state")
        let authorization = try ManagedInstallationAuthorization(home: root.appendingPathComponent("home"), product: .claude)
        let installer = ManagedAssetInstaller(stateDirectory: state, now: { self.instant })
        let record = try await installer.apply(request(installer, authorization: authorization))
        let oldIntent = try await request(installer, authorization: authorization, existing: record, body: "later")
        let store = ManagedInstallationStore(directory: state)
        try await store.setAutomaticUpdates(id: record.id, identity: identity, enabled: false)
        do { _ = try await installer.apply(oldIntent); XCTFail() } catch ManagedInstallationError.invalidPlan {}
        assertEqual(try await store.records().first?.automaticUpdates, false)
        assertEqual(try String(contentsOf: record.entityURL.appendingPathComponent("references/note.txt"), encoding: .utf8), "first")
        XCTAssertThrowsError(try ManagedInstallationAuthorization(home: root, product: .claude, projectDirectory: root))
    }
}

private struct ManagedPayloadTransport: BoundedHTTPTransport {
    let bytes: Data
    func read(_ request: URLRequest, budget: HTTPReadBudget) async throws -> BoundedHTTPResponse {
        .init(data: bytes, response: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, receivedBytes: bytes.count)
    }
}
