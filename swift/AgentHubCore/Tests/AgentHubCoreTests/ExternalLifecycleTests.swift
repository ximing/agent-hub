import AgentHubContract
import FileBackend
import Foundation
import XCTest
@testable import AgentHubCore

final class ExternalLifecycleTests: XCTestCase, @unchecked Sendable {
    private func temporary() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("external-lifecycle-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func sourcePackage(in root: URL, slug: String = "sample-skill") throws -> URL {
        let source = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let body = "---\nname: \(slug)\ndescription: upstream-private-description\n---\nPrivate skill body.\n"
        try Data(body.utf8).write(to: source.appendingPathComponent("SKILL.md"))
        return source
    }

    private func installed(product: LocalAgentProduct = .claude, automaticUpdates: Bool = true) async throws -> (home: URL, state: URL, source: URL, record: ManagedInstallationRecord, package: ExternalSkillPackage) {
        let root = try temporary()
        let home = root.appendingPathComponent("home")
        let state = root.appendingPathComponent("state")
        let source = try sourcePackage(in: root)
        let installer = LocalExternalSkillInstaller(stateDirectory: state)
        let request = LocalExternalSkillInstallRequest(pluginID: "example-skills", externalID: "external-1", externalName: "sample",
            upstreamVersion: "1", title: "Sample", sourceDirectory: source, authorization: try ManagedInstallationAuthorization(home: home, product: product), automaticUpdates: automaticUpdates)
        let record = try await installer.apply(request)
        return (home, state, source, record, try ExternalSkillPackageReader.read(url: source))
    }

    private func registration(enabled: Bool, capabilities: [String]) -> PluginRegistration {
        PluginRegistration(manifest: PluginManifest(id: "example-skills", displayName: "Example", version: "1", executable: "adapter.sh", capabilities: capabilities),
            sourceSpec: .localDirectory(url: URL(fileURLWithPath: "/tmp/example-skills"), developmentLink: false),
            resolvedRevision: nil, packageDigest: String(repeating: "ab", count: 32), enabled: enabled)
    }

    private func asset(id: String = "22222222-2222-4222-8222-222222222222", slug: String, plugin: String, external: String) throws -> Asset {
        let object: [String: Any] = [
            "id": id, "kind": "skill", "storageMode": "externalReference",
            "externalReference": ["pluginId": plugin, "externalId": external, "externalName": "sample", "upstreamVersion": NSNull(), "expectedDigest": NSNull(), "locatorHints": [:]],
            "slug": slug, "title": slug, "description": NSNull(), "tags": [], "favorite": false,
            "headRevisionId": NSNull(), "source": NSNull(), "createdAt": "2026-11-20T10:00:00Z", "updatedAt": "2026-11-20T10:00:00Z",
        ]
        return try JSONDecoder().decode(Asset.self, from: JSONSerialization.data(withJSONObject: object))
    }

    func testInstallAgentsMergesSharedRootAndKeepsEarlierCopies() async throws {
        let root = try temporary()
        let home = root.appendingPathComponent("home")
        let state = root.appendingPathComponent("state")
        let source = try sourcePackage(in: root)
        let package = try ExternalSkillPackageReader.read(url: source)
        let installer = LocalExternalSkillInstaller(stateDirectory: state)
        let model = ExternalInstallSource(pluginID: "example-skills", externalID: "external-1", externalName: "sample",
            title: "Sample", slug: package.suggestedSlug, upstreamVersion: nil, sourceDirectory: source)
        var calls: [LocalAgentProduct] = []
        let batch = try await ExternalLifecycle.installAgents(source: model, products: [.codex, .grok, .claude, .cursor],
            projectDirectory: nil, home: home, identity: .localOnly, automaticUpdates: false, replacePolicy: .preserveUnmanaged, records: []) { request in
            calls.append(request.authorization.product)
            if calls.count == 2 { throw ManagedInstallationError.io("disk full") }
            return try await installer.apply(request)
        }
        XCTAssertEqual(calls, [.claude, .codex])
        XCTAssertEqual(batch.records.map(\.product), [.claude])
        XCTAssertEqual(batch.items.map(\.status), ["completed", "failed", "pending"])
        XCTAssertEqual(batch.items[1].agents, ["codex", "grok"])
        XCTAssertEqual(batch.items[2].message, "前一项未完成，未开始。")
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude/skills/sample-skill/SKILL.md").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".agents/skills/sample-skill").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".cursor/skills/sample-skill").path))
        let described = ExternalLifecycle.describe(ManagedInstallationError.io("disk full"))
        XCTAssertEqual(described.code, "INSTALLATION_ERROR")
        XCTAssertTrue(described.message.contains("disk full"))
    }

    func testReplaceSelectedReplacesDistinctDirectoriesAndGroupsSharedEntries() async throws {
        let root = try temporary()
        let source = try sourcePackage(in: root)
        let model = ExternalInstallSource(pluginID: "example-skills", externalID: "external-1", externalName: "sample",
            title: "Sample", slug: "sample-skill", upstreamVersion: nil, sourceDirectory: source)
        let home = root.appendingPathComponent("home")
        let targets = [".claude", ".agents"].map { home.appendingPathComponent($0 + "/skills/sample-skill") }
        for target in targets {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            try Data("old".utf8).write(to: target.appendingPathComponent("SKILL.md"))
        }
        let installer = LocalExternalSkillInstaller(stateDirectory: root.appendingPathComponent("state"))
        let batch = try await ExternalLifecycle.installAgents(source: model, products: [.claude, .codex, .grok], projectDirectory: nil,
            home: home, identity: .localOnly, automaticUpdates: true, replacePolicy: .replaceSelectedDirectory, records: []) {
            try await installer.apply($0)
        }
        XCTAssertEqual(batch.items.map(\.agents), [["claude"], ["codex", "grok"]])
        XCTAssertEqual(batch.items.map(\.status), ["completed", "completed"])
        let expected = try Data(contentsOf: source.appendingPathComponent("SKILL.md"))
        for target in targets {
            XCTAssertNoThrow(try FileManager.default.destinationOfSymbolicLink(atPath: target.path))
            XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("SKILL.md")), expected)
        }
        do {
            _ = try await ExternalLifecycle.installAgents(source: model, products: [], projectDirectory: nil, home: root, identity: .localOnly,
                automaticUpdates: true, replacePolicy: .preserveUnmanaged, records: []) { _ in throw ManagedInstallationError.invalidPlan }
            XCTFail("expected no agent")
        } catch ExternalLifecycleError.noAgent {}
    }

    func testRemoteUpdateProbeFallsBackAndDoesNotCallAMissingStatusCurrent() async throws {
        let same = try await ExternalLifecycle.remoteHasUpdate(externalID: "external-1", externalName: "sample", upstreamVersion: "1",
            installedDigest: "abc", capabilities: ["search", "fetch"], checkUpdates: { _ in
                XCTFail("fetch fallback must not call checkUpdates")
                return []
            }, fetchDigest: { "abc" })
        XCTAssertFalse(same)
        let newer = try await ExternalLifecycle.remoteHasUpdate(externalID: "external-1", externalName: "sample", upstreamVersion: "1",
            installedDigest: "abc", capabilities: ["search", "fetch"], checkUpdates: { _ in [] }, fetchDigest: { "def" })
        XCTAssertTrue(newer)
        let current = try await ExternalLifecycle.remoteHasUpdate(externalID: "external-1", externalName: "sample", upstreamVersion: "1",
            installedDigest: "abc", capabilities: ["search", "fetch", "checkUpdates"],
            checkUpdates: { _ in [ExternalSkillUpdate(externalId: "external-1", latestVersion: "1", hasUpdate: false)] },
            fetchDigest: { XCTFail("a negative probe must not fetch"); return "def" })
        XCTAssertFalse(current)
        for (baseline, latest, verify) in [(nil, "2", false), ("1", nil, false), ("1", "1", true)] as [(String?, String?, Bool)] {
            let changed = try await ExternalLifecycle.remoteHasUpdate(externalID: "external-1", externalName: "sample",
                upstreamVersion: baseline, installedDigest: "abc", capabilities: ["checkUpdates"], verifyContent: verify,
                checkUpdates: { _ in [.init(externalId: "external-1", latestVersion: latest, hasUpdate: false)] },
                fetchDigest: { "changed" })
            XCTAssertTrue(changed)
        }
        do {
            _ = try await ExternalLifecycle.remoteHasUpdate(externalID: "external-1", externalName: "sample", upstreamVersion: nil,
                installedDigest: "abc", capabilities: ["checkUpdates"], checkUpdates: { _ in [] }, fetchDigest: { "def" })
            XCTFail("missing status")
        } catch let error as PluginError {
            XCTAssertEqual(error.code, "INVALID_RESPONSE")
            XCTAssertEqual(error.message, "来源没有返回此 Skill 的更新状态。")
        }
    }

    func testGateAndOwnership() {
        XCTAssertEqual(ExternalLifecycle.gate(nil), .missing)
        XCTAssertEqual(ExternalLifecycle.gate(registration(enabled: false, capabilities: ["search", "fetch"])), .disabled)
        XCTAssertEqual(ExternalLifecycle.gate(registration(enabled: true, capabilities: ["search", "fetch"])), .ready)
        let local = ManagedInstallationIdentity.localOnly
        let record = ManagedInstallationRecord(id: "local", identity: local, assetID: "asset", assetName: "Sample", slug: "sample-skill",
            bindingID: nil, revisionID: "revision", automaticUpdates: true, product: .claude, scope: .global,
            homeDirectory: URL(fileURLWithPath: "/tmp"), projectDirectory: nil, configurationRoot: URL(fileURLWithPath: "/tmp"),
            rootURL: URL(fileURLWithPath: "/tmp"), entityURL: URL(fileURLWithPath: "/tmp/sample-skill"), logicalRoot: "skills",
            outputDigest: String(repeating: "a", count: 64), fileHashes: [:], filesystemIdentity: FileIdentity(device: 1, inode: 1, fsidA: 0, fsidB: 0, mode: 0, linkCount: 1, kind: .directory),
            fileIdentities: [:], updatedAt: Date(), planID: "plan", operationID: "operation", attemptID: "attempt",
            ownerSetDigest: String(repeating: "b", count: 64), targetGroupID: "group", receiptPending: false)
        XCTAssertTrue(ExternalLifecycle.mayManage(record, serviceURL: nil, accountID: nil, deviceID: nil))
        let foreign = ManagedInstallationIdentity(serviceURL: "https://Example.Test/", accountID: "account", deviceID: "device")
        var bound = record
        bound = ManagedInstallationRecord(id: record.id, identity: foreign, assetID: record.assetID, assetName: record.assetName, slug: record.slug,
            bindingID: nil, revisionID: record.revisionID, automaticUpdates: false, product: .claude, scope: .global,
            homeDirectory: record.homeDirectory, projectDirectory: nil, configurationRoot: record.configurationRoot,
            rootURL: record.rootURL, entityURL: record.entityURL, logicalRoot: record.logicalRoot, outputDigest: record.outputDigest,
            fileHashes: [:], filesystemIdentity: record.filesystemIdentity, fileIdentities: [:], updatedAt: record.updatedAt,
            planID: record.planID, operationID: record.operationID, attemptID: record.attemptID, ownerSetDigest: record.ownerSetDigest,
            targetGroupID: record.targetGroupID, receiptPending: false)
        XCTAssertFalse(ExternalLifecycle.mayManage(bound, serviceURL: nil, accountID: nil, deviceID: nil))
        XCTAssertTrue(ExternalLifecycle.mayManage(bound, serviceURL: "https://example.test", accountID: "account", deviceID: "device"))
        XCTAssertFalse(ExternalLifecycle.mayManage(bound, serviceURL: "https://other.test", accountID: "account", deviceID: "device"))
        XCTAssertFalse(ExternalLifecycle.mayManage(bound, serviceURL: "https://example.test", accountID: "other-account", deviceID: "device"))
        XCTAssertFalse(ExternalLifecycle.mayManage(bound, serviceURL: "https://example.test", accountID: "account", deviceID: "other-device"))
    }

    func testOutboxIsPrivateUntilSendAndAccountsStaySeparate() async throws {
        let installed = try await installed()
        let home = installed.home
        let store = ExternalMetadataOutboxStore(home: home)
        let loaded = try store.load()
        XCTAssertTrue(loaded.entries.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL.path))
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Data("{".utf8).write(to: store.fileURL)
        XCTAssertThrowsError(try store.load()) { XCTAssertEqual($0 as? ExternalMetadataError, .corrupt) }
        try? FileManager.default.removeItem(at: store.fileURL)

        let policy = PluginManifest.MetadataSyncPolicy(allowTitle: false, allowTags: false, allowDescription: false, allowDigest: true)
        let entry = try ExternalMetadataSync.makeEntry(record: installed.record, policy: policy, title: "Upstream Title", tags: ["secret"],
            note: "  my note  ", pluginID: "example-skills", externalID: "external-1", externalName: "sample", upstreamVersion: "1.2.0",
            digest: installed.record.outputDigest, locatorHints: ["path": "/tmp/skill", "route": "private-route", "pat": "hidden", "label": "kept", "spaceId": "12"],
            serviceURL: "https://Example.Test/", accountID: "11111111-1111-4111-8111-111111111111")
        XCTAssertEqual(entry.title, installed.record.slug)
        XCTAssertEqual(entry.tags, [])
        XCTAssertEqual(entry.note, "my note")
        XCTAssertEqual(entry.reference.locatorHints, ["spaceId": "12"])
        XCTAssertThrowsError(try ExternalMetadataSync.makeEntry(record: installed.record, policy: policy, title: "t", tags: [],
            note: String(repeating: "n", count: 4001), pluginID: "example-skills", externalID: "external-1", externalName: "sample",
            upstreamVersion: nil, digest: installed.record.outputDigest, locatorHints: [:], serviceURL: "https://example.test", accountID: "a")) {
            XCTAssertEqual($0 as? ExternalMetadataError, .noteTooLong)
        }
        try store.enqueue(entry)
        let mode = try FileManager.default.attributesOfItem(atPath: store.fileURL.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.uint16Value, 0o600)
        let directoryMode = try FileManager.default.attributesOfItem(atPath: store.directory.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(directoryMode?.uint16Value, 0o700)
        let raw = try String(contentsOf: store.fileURL, encoding: .utf8)
        XCTAssertFalse(raw.contains("Private skill body"))
        XCTAssertFalse(raw.contains("upstream-private-description"))
        XCTAssertFalse(raw.contains("private-route"))
        XCTAssertFalse(raw.contains("/tmp/skill"))
        XCTAssertFalse(raw.contains("\\/tmp\\/skill"))
        XCTAssertFalse(raw.contains("\"label\""))
        XCTAssertTrue(raw.contains("\"spaceId\":\"12\""))
        let other = try ExternalMetadataSync.makeEntry(id: "other-entry", record: installed.record, policy: policy, title: installed.record.slug, tags: [],
            note: "", pluginID: "example-skills", externalID: "external-1", externalName: "sample", upstreamVersion: nil,
            digest: installed.record.outputDigest, locatorHints: [:], serviceURL: "https://example.test", accountID: "44444444-4444-4444-8444-444444444444")
        try store.enqueue(other)
        XCTAssertEqual(try store.load().entries.map(\.accountID).sorted(), ["11111111-1111-4111-8111-111111111111", "44444444-4444-4444-8444-444444444444"])
        let listed = LockedBox(false)
        do {
            _ = try await ExternalMetadataSync.publish(entry: entry, serviceURL: "https://example.test", accountID: "44444444-4444-4444-8444-444444444444",
                isCurrent: { true }, listAssets: { _ in listed.value = true; return try emptyAssetPage() }, fetchAsset: { _ in throw CancellationError() },
                createAsset: { _, _ in throw CancellationError() }, updateAsset: { _, _, _ in throw CancellationError() },
                rememberHubAssetID: { _ in }, link: { _ in })
            XCTFail("cross-account publish")
        } catch ExternalMetadataError.accountMismatch {}
        XCTAssertFalse(listed.value)
        XCTAssertEqual(try store.load().entries.count, 2)

        let created = LockedBox<CreateAssetRequest?>(nil)
        let idempotency = LockedBox<String?>(nil)
        let asset = try asset(slug: entry.slug, plugin: "example-skills", external: "external-1")
        let published = try await ExternalMetadataSync.publish(entry: entry, serviceURL: "https://example.test",
            accountID: "11111111-1111-4111-8111-111111111111", isCurrent: { true },
            listAssets: { _ in try emptyAssetPage() }, fetchAsset: { _ in asset },
            createAsset: { request, key in created.value = request; idempotency.value = key; return asset },
            updateAsset: { _, _, _ in throw CancellationError() }, rememberHubAssetID: { _ in }, link: { _ in }, emptyDescriptionIsNull: false)
        XCTAssertEqual(published.id.raw, asset.id.raw)
        XCTAssertEqual(idempotency.value, entry.id)
        let encoded = try JSONEncoder().encode(try XCTUnwrap(created.value))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(object["description"] as? String, "my note")
        XCTAssertNil(object["content"])
        let wire = String(decoding: encoded, as: UTF8.self)
        XCTAssertFalse(wire.contains("Private skill body"))
        XCTAssertFalse(wire.contains("upstream-private-description"))
        XCTAssertFalse(wire.contains("private-route"))
        try store.drop(entryID: entry.id)
        XCTAssertEqual(try store.load().entries.map(\.id), ["other-entry"])
        try store.revoke(installationID: installed.record.id)
        XCTAssertTrue(try store.load().entries.isEmpty)
    }

    func testLocatorHintsStayOutOfOutboxAndHTTPBody() async throws {
        let installed = try await installed()
        let hints = [
            "spaceId": "12",
            "url": "https://cdn.example.test/skill?X-Amz-Signature=synthetic-sign&ref=main",
            "revision": "ghp_syntheticexample",
            "path": "/tmp/skill-secret-path",
            "label": "free-text-not-safe",
            "route": "https://alice:synthetic-pass@example.test/repo",
            "SpaceId": "not-the-allowlisted-key",
        ]
        let cleaned = ExternalMetadataSync.sanitizedLocatorHints(hints)
        XCTAssertEqual(cleaned["spaceId"], "12")
        XCTAssertEqual(Set(cleaned.keys), ["spaceId", "url"])
        let safeURL = try XCTUnwrap(cleaned["url"])
        XCTAssertTrue(safeURL.contains("cdn.example.test"))
        XCTAssertTrue(safeURL.contains("ref=main"))
        XCTAssertFalse(safeURL.contains("@"))
        XCTAssertNil(ExternalMetadataSync.sanitizedLocatorHints(["url": "https://alice:synthetic-pass@example.test/repo"])["url"])
        XCTAssertNil(ExternalMetadataSync.sanitizedLocatorHints(["revision": "ghp_syntheticexample"])["revision"])
        XCTAssertNil(ExternalMetadataSync.sanitizedLocatorHints(["spaceId": "ghp_syntheticexample"])["spaceId"])
        XCTAssertNil(ExternalMetadataSync.sanitizedLocatorHints(["url": "https://cdn.example.test/obj?ref=main&note=free-text-not-safe"])["url"])
        let signatureOnly = ExternalMetadataSync.sanitizedLocatorHints(["url": "https://cdn.example.test/skill?X-Amz-Signature=synthetic-sign"])["url"]
        XCTAssertNotNil(signatureOnly)
        XCTAssertFalse(signatureOnly?.contains("synthetic-sign") ?? true)

        let reference = try ExternalReference(
            pluginId: "example-skills", externalId: "external-1", externalName: "sample",
            upstreamVersion: "1.2.0", expectedDigest: nil, locatorHints: hints)
        var entry = ExternalMetadataEntry(
            id: "locator-entry", installationID: installed.record.id, identity: installed.record.identity,
            serviceURL: "https://example.test", accountID: "11111111-1111-4111-8111-111111111111",
            hubAssetID: nil, slug: "sample", title: "Sample", tags: [], note: "visible note", reference: reference)
        let store = ExternalMetadataOutboxStore(home: installed.home)
        try store.enqueue(entry)
        let stored = try Data(contentsOf: store.fileURL)
        assertLocatorBytes(stored, safeURL: safeURL)
        let snapshot = try JSONDecoder().decode(ExternalMetadataSnapshot.self, from: stored)
        XCTAssertEqual(snapshot.entries.first { $0.id == "locator-entry" }?.reference.locatorHints, cleaned)

        let transport = RecordingTransport()
        let client = HubAPIClient(baseURL: URL(string: "https://hub.example.test")!, bearerToken: "synthetic-bearer", transport: transport)
        let assetID = "22222222-2222-4222-8222-222222222222"
        let created = try await ExternalMetadataSync.publish(
            entry: entry, serviceURL: entry.serviceURL, accountID: entry.accountID, isCurrent: { true },
            listAssets: { _ in try emptyAssetPage() }, fetchAsset: { _ in try self.asset(id: assetID, slug: entry.slug, plugin: "example-skills", external: "external-1") },
            createAsset: { request, key in try await client.createAsset(request, idempotencyKey: key) },
            updateAsset: { id, request, key in try await client.updateAsset(id: id, request: request, idempotencyKey: key) },
            rememberHubAssetID: { id in try store.rememberHubAssetID(entryID: entry.id, hubAssetID: id) },
            link: { _ in })
        XCTAssertEqual(created.id.raw, assetID)
        entry.hubAssetID = assetID
        _ = try await ExternalMetadataSync.publish(
            entry: entry, serviceURL: entry.serviceURL, accountID: entry.accountID, isCurrent: { true },
            listAssets: { _ in try emptyAssetPage() }, fetchAsset: { _ in try self.asset(id: assetID, slug: entry.slug, plugin: "example-skills", external: "external-1") },
            createAsset: { request, key in try await client.createAsset(request, idempotencyKey: key) },
            updateAsset: { id, request, key in try await client.updateAsset(id: id, request: request, idempotencyKey: key) },
            rememberHubAssetID: { id in try store.rememberHubAssetID(entryID: entry.id, hubAssetID: id) },
            link: { _ in })
        let requests = transport.recorded
        XCTAssertEqual(requests.map(\.httpMethod), ["POST", "PATCH"])
        XCTAssertEqual(requests.map { $0.url?.path }, ["/api/v1/assets", "/api/v1/assets/\(assetID)"])
        for request in requests {
            let body = try XCTUnwrap(request.httpBody)
            assertLocatorBytes(body, safeURL: safeURL)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let wire = try XCTUnwrap(object["externalReference"] as? [String: Any])
            let wireHints = try XCTUnwrap(wire["locatorHints"] as? [String: String])
            XCTAssertEqual(wireHints, cleaned)
        }
        let afterRemember = try Data(contentsOf: store.fileURL)
        assertLocatorBytes(afterRemember, safeURL: safeURL)
        XCTAssertTrue(String(decoding: afterRemember, as: UTF8.self).contains(assetID))
    }

    func testEmptyNoteEncodesNullOnlyWhenRequested() async throws {
        let installed = try await installed()
        let policy = PluginManifest.MetadataSyncPolicy(allowTitle: true, allowTags: true, allowDescription: false, allowDigest: false)
        let entry = try ExternalMetadataSync.makeEntry(record: installed.record, policy: policy, title: "Sample", tags: [], note: "",
            pluginID: "example-skills", externalID: "external-1", externalName: "sample", upstreamVersion: nil, digest: "not-a-digest",
            locatorHints: [:], serviceURL: "https://example.test", accountID: "11111111-1111-4111-8111-111111111111")
        let asset = try asset(slug: entry.slug, plugin: "example-skills", external: "external-1")
        let created = LockedBox<CreateAssetRequest?>(nil)
        _ = try await ExternalMetadataSync.publish(entry: entry, serviceURL: entry.serviceURL, accountID: entry.accountID, isCurrent: { true },
            listAssets: { _ in try emptyAssetPage() }, fetchAsset: { _ in asset },
            createAsset: { request, _ in created.value = request; return asset }, updateAsset: { _, _, _ in asset },
            rememberHubAssetID: { _ in }, link: { _ in }, emptyDescriptionIsNull: true)
        let data = try JSONEncoder().encode(try XCTUnwrap(created.value))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertTrue(object["description"] is NSNull)
        created.value = nil
        _ = try await ExternalMetadataSync.publish(entry: entry, serviceURL: entry.serviceURL, accountID: entry.accountID, isCurrent: { true },
            listAssets: { _ in try emptyAssetPage() }, fetchAsset: { _ in asset },
            createAsset: { request, _ in created.value = request; return asset }, updateAsset: { _, _, _ in asset },
            rememberHubAssetID: { _ in }, link: { _ in })
        XCTAssertEqual(created.value?.description, "")
    }

    func testCheckoutSyncIgnoresAutomaticUpdatesAndKeepsModifiedCopies() async throws {
        let installed = try await installed(automaticUpdates: false)
        XCTAssertFalse(installed.record.automaticUpdates)
        XCTAssertEqual(installed.record.outputDigest, installed.package.treeDigest)
        let store = LocalExternalSkillCheckoutStore(home: installed.home)
        let packageFiles = checkoutFiles(installed.package)
        XCTAssertNil(ExternalCheckoutSync.remember(store: store, pluginID: "example-skills", externalID: "external-1",
            slug: installed.package.suggestedSlug, files: packageFiles))
        let visible = installed.home.appendingPathComponent(".agent-hub/external/example-skills/sample-skill/SKILL.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: visible.path))
        XCTAssertEqual(ExternalCheckoutSync.removeIfUnused(store: store, pluginID: "example-skills", externalID: "external-1", records: [installed.record]), .stillReferenced)

        let fetches = LockedBox(0)
        let ready = sampleRegistration(enabled: true, capabilities: ["search", "fetch", "checkUpdates"])
        let paused = await ExternalCheckoutSync.sync(records: [installed.record], listIsComplete: false, mayManage: { _ in true },
            registration: { _ in ready },
            checkUpdates: { _, _ in [ExternalSkillUpdate(externalId: "external-1", latestVersion: "1", hasUpdate: false)] },
            fetch: { _, _, _, _ in fetches.value += 1; return ExternalCheckoutPayload(digest: "different", slug: "sample-skill", files: []) },
            store: store, stillReferenced: { _, _ in true })
        XCTAssertEqual(fetches.value, 0)
        XCTAssertEqual(paused.items.first?.status, "current")

        let disabledRegistration = sampleRegistration(enabled: false, capabilities: ["search", "fetch"])
        let disabled = await ExternalCheckoutSync.sync(records: [installed.record], listIsComplete: false, mayManage: { _ in true },
            registration: { _ in disabledRegistration },
            checkUpdates: { _, _ in [] },
            fetch: { _, _, _, _ in fetches.value += 1; throw PluginError(code: "INVALID_RESPONSE", message: "unused") },
            store: store, stillReferenced: { _, _ in true })
        XCTAssertEqual(fetches.value, 0)
        XCTAssertEqual(disabled.items.first?.message, ExternalCheckoutSync.disabledMessage)

        let missing = await ExternalCheckoutSync.sync(records: [installed.record], listIsComplete: false, mayManage: { _ in true },
            registration: { _ in nil }, checkUpdates: { _, _ in [] },
            fetch: { _, _, _, _ in fetches.value += 1; throw PluginError(code: "INVALID_RESPONSE", message: "unused") },
            store: store, stillReferenced: { _, _ in true })
        XCTAssertEqual(fetches.value, 0)
        XCTAssertEqual(missing.items.first?.message, ExternalCheckoutSync.missingMessage)

        let other = Data("---\nname: other-skill\ndescription: other\n---\nOther.\n".utf8)
        let otherFiles = [LocalExternalSkillCheckoutFile(relativePath: "SKILL.md", data: other, executable: false)]
        XCTAssertNil(ExternalCheckoutSync.remember(store: store, pluginID: "example-skills", externalID: "unused", slug: "other-skill", files: otherFiles))
        let otherURL = installed.home.appendingPathComponent(".agent-hub/external/example-skills/other-skill/SKILL.md")
        try Data("user edit\n".utf8).write(to: otherURL)
        let searchable = sampleRegistration(enabled: true, capabilities: ["search", "fetch"])
        let payload = ExternalCheckoutPayload(digest: installed.package.treeDigest, slug: "sample-skill", files: packageFiles)
        let pruned = await ExternalCheckoutSync.sync(records: [installed.record], listIsComplete: true, mayManage: { _ in true },
            registration: { _ in searchable }, checkUpdates: { _, _ in [] },
            fetch: { _, _, _, _ in payload }, store: store, stillReferenced: { _, _ in true })
        XCTAssertEqual(pruned.keptModified, ["example-skills\nunused"])
        XCTAssertEqual(try String(contentsOf: otherURL, encoding: .utf8), "user edit\n")

        let removed = ExternalCheckoutSync.removeIfUnused(store: store, pluginID: "example-skills", externalID: "external-1", records: [])
        XCTAssertEqual(removed, .removed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: visible.path))
        XCTAssertNil(store.record(pluginID: "example-skills", externalID: "external-1"))
        XCTAssertEqual(try String(contentsOf: otherURL, encoding: .utf8), "user edit\n")
    }

    func testRevokeDuringListDoesNotCreate() async throws {
        let fixture = try await installed()
        let store = ExternalMetadataOutboxStore(home: fixture.home)
        let entry = try consentedEntry(fixture)
        try store.enqueue(entry)
        let generation = try XCTUnwrap(try store.load().consents[entry.installationID]).generation
        let created = LockedBox(0)
        let updated = LockedBox(0)
        let installationID = entry.installationID
        let cloud = try asset(slug: entry.slug, plugin: "example-skills", external: "external-1")
        do {
            _ = try await publish(entry, store: store, generation: generation, asset: cloud, created: created, updated: updated,
                list: { _ in
                    try store.revoke(installationID: installationID)
                    return try emptyAssetPage()
                }, fetch: { _ in cloud })
            XCTFail("revoked consent must not publish")
        } catch ExternalMetadataError.consentRevoked {}
        XCTAssertEqual(created.value, 0)
        XCTAssertEqual(updated.value, 0)
        XCTAssertNil(try store.load().consents[entry.installationID])
    }

    func testRevokeDuringFetchDoesNotUpdate() async throws {
        let fixture = try await installed()
        let store = ExternalMetadataOutboxStore(home: fixture.home)
        var entry = try consentedEntry(fixture)
        entry.hubAssetID = "22222222-2222-4222-8222-222222222222"
        try store.enqueue(entry)
        let generation = try XCTUnwrap(try store.load().consents[entry.installationID]).generation
        let created = LockedBox(0)
        let updated = LockedBox(0)
        let installationID = entry.installationID
        let cloud = try asset(slug: entry.slug, plugin: "example-skills", external: "external-1")
        do {
            _ = try await publish(entry, store: store, generation: generation, asset: cloud, created: created, updated: updated,
                list: { _ in try emptyAssetPage() },
                fetch: { _ in
                    try store.revoke(installationID: installationID)
                    return cloud
                })
            XCTFail("revoked consent must not update")
        } catch ExternalMetadataError.consentRevoked {}
        XCTAssertEqual(created.value, 0)
        XCTAssertEqual(updated.value, 0)
    }

    func testRevokeDuringFinalCurrentDoesNotCreateAndRefreshDoesNotResurrect() async throws {
        let fixture = try await installed()
        let store = ExternalMetadataOutboxStore(home: fixture.home)
        let entry = try consentedEntry(fixture)
        try store.enqueue(entry)
        let consent = try XCTUnwrap(try store.load().consents[entry.installationID])
        let stale = ExternalMetadataAuthorization(installationID: entry.installationID, serviceURL: consent.serviceURL,
            accountID: consent.accountID, generation: consent.generation)
        let created = LockedBox(0)
        let reads = LockedBox(0)
        let refreshed = LockedBox(true)
        let installationID = entry.installationID
        let cloud = try asset(slug: entry.slug, plugin: "example-skills", external: "external-1")
        do {
            _ = try await ExternalMetadataSync.publish(entry: entry, serviceURL: entry.serviceURL, accountID: entry.accountID,
                isCurrent: {
                    reads.value += 1
                    if reads.value == 3 {
                        do {
                            try store.revoke(installationID: installationID)
                            refreshed.value = try store.refresh(entry, expected: stale)
                        } catch {
                            refreshed.value = true
                        }
                    }
                    return true
                },
                listAssets: { _ in try emptyAssetPage() }, fetchAsset: { _ in cloud },
                createAsset: { _, _ in created.value += 1; return cloud },
                updateAsset: { _, _, _ in created.value += 1; return cloud },
                rememberHubAssetID: { _ in }, link: { _ in },
                mutationAuthorized: {
                    store.allowsSubmission(entryID: entry.id, installationID: entry.installationID, serviceURL: entry.serviceURL,
                        accountID: entry.accountID, generation: consent.generation)
                })
            XCTFail("revoking before create must not publish")
        } catch ExternalMetadataError.consentRevoked {}
        XCTAssertEqual(reads.value, 3)
        XCTAssertEqual(created.value, 0)
        XCTAssertFalse(refreshed.value)
        XCTAssertNil(try store.load().consents[entry.installationID])
    }

    func testRevokeDuringFinalCurrentDoesNotUpdate() async throws {
        let fixture = try await installed()
        let store = ExternalMetadataOutboxStore(home: fixture.home)
        var draft = try consentedEntry(fixture)
        draft.hubAssetID = "22222222-2222-4222-8222-222222222222"
        let entry = draft
        try store.enqueue(entry)
        let generation = try XCTUnwrap(try store.load().consents[entry.installationID]).generation
        let updated = LockedBox(0)
        let reads = LockedBox(0)
        let entryID = entry.id
        let installationID = entry.installationID
        let serviceURL = entry.serviceURL
        let accountID = entry.accountID
        let cloud = try asset(slug: entry.slug, plugin: "example-skills", external: "external-1")
        do {
            _ = try await ExternalMetadataSync.publish(entry: entry, serviceURL: serviceURL, accountID: accountID,
                isCurrent: {
                    reads.value += 1
                    if reads.value == 3 {
                        do { try store.revoke(installationID: installationID) } catch { reads.value = -1 }
                    }
                    return true
                },
                listAssets: { _ in try emptyAssetPage() }, fetchAsset: { _ in cloud },
                createAsset: { _, _ in updated.value += 1; return cloud },
                updateAsset: { _, _, _ in updated.value += 1; return cloud },
                rememberHubAssetID: { _ in }, link: { _ in },
                mutationAuthorized: {
                    store.allowsSubmission(entryID: entryID, installationID: installationID, serviceURL: serviceURL,
                        accountID: accountID, generation: generation)
                })
            XCTFail("revoking before update must not publish")
        } catch ExternalMetadataError.consentRevoked {}
        XCTAssertEqual(reads.value, 3)
        XCTAssertEqual(updated.value, 0)
        XCTAssertNil(try store.load().consents[entry.installationID])
    }

    func testRefreshDoesNotResurrectRevokedConsentAndRegrantUsesANewerGeneration() async throws {
        let fixture = try await installed()
        let store = ExternalMetadataOutboxStore(home: fixture.home)
        let entry = try consentedEntry(fixture)
        try store.enqueue(entry)
        let staleConsent = try XCTUnwrap(try store.load().consents[entry.installationID])
        let stale = ExternalMetadataAuthorization(installationID: entry.installationID, serviceURL: staleConsent.serviceURL,
            accountID: staleConsent.accountID, generation: staleConsent.generation)
        try store.revoke(installationID: entry.installationID)
        XCTAssertFalse(try store.refresh(entry, expected: stale))
        XCTAssertNil(try store.load().consents[entry.installationID])
        XCTAssertFalse(try store.load().entries.contains { $0.id == entry.id })
        try store.enqueue(entry)
        let granted = try XCTUnwrap(try store.load().consents[entry.installationID])
        XCTAssertGreaterThan(granted.generation, stale.generation)
        XCTAssertFalse(store.allowsSubmission(entryID: entry.id, installationID: entry.installationID, serviceURL: entry.serviceURL,
            accountID: entry.accountID, generation: stale.generation))
        XCTAssertTrue(store.allowsSubmission(entryID: entry.id, installationID: entry.installationID, serviceURL: entry.serviceURL,
            accountID: entry.accountID, generation: granted.generation))
        XCTAssertFalse(try store.refresh(entry, expected: stale))
        XCTAssertEqual(try store.load().consents[entry.installationID]?.generation, granted.generation)
        let created = LockedBox(0)
        let updated = LockedBox(0)
        let cloud = try asset(slug: entry.slug, plugin: "example-skills", external: "external-1")
        _ = try await publish(entry, store: store, generation: granted.generation, asset: cloud, created: created, updated: updated,
            list: { _ in try emptyAssetPage() }, fetch: { _ in cloud })
        XCTAssertEqual(created.value, 1)
        XCTAssertEqual(updated.value, 0)
    }

    func testOldConsentWithoutGenerationDecodesAsOne() throws {
        let json = #"{"schemaVersion":1,"entries":[],"consents":{"inst":{"serviceURL":"https://example.test","accountID":"11111111-1111-4111-8111-111111111111"}}}"#
        let snapshot = try JSONDecoder().decode(ExternalMetadataSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(snapshot.consents["inst"]?.generation, 1)
        XCTAssertEqual(snapshot.revokedGenerations, [:])
    }

    private func consentedEntry(_ fixture: (home: URL, state: URL, source: URL, record: ManagedInstallationRecord, package: ExternalSkillPackage)) throws -> ExternalMetadataEntry {
        let policy = PluginManifest.MetadataSyncPolicy(allowTitle: true, allowTags: false, allowDescription: false, allowDigest: false)
        return try ExternalMetadataSync.makeEntry(id: "entry-1", record: fixture.record, policy: policy, title: "Sample", tags: [], note: "",
            pluginID: "example-skills", externalID: "external-1", externalName: "sample", upstreamVersion: nil,
            digest: fixture.record.outputDigest, locatorHints: [:], serviceURL: "https://example.test",
            accountID: "11111111-1111-4111-8111-111111111111")
    }

    private func publish(_ entry: ExternalMetadataEntry, store: ExternalMetadataOutboxStore, generation: UInt64, asset: Asset,
                         created: LockedBox<Int>, updated: LockedBox<Int>,
                         list: @escaping @MainActor (AssetListQuery) async throws -> AssetPage,
                         fetch: @escaping @MainActor (String) async throws -> Asset) async throws -> Asset {
        try await ExternalMetadataSync.publish(entry: entry, serviceURL: entry.serviceURL, accountID: entry.accountID, isCurrent: { true },
            listAssets: list, fetchAsset: fetch,
            createAsset: { _, _ in created.value += 1; return asset },
            updateAsset: { _, _, _ in updated.value += 1; return asset },
            rememberHubAssetID: { _ in }, link: { _ in },
            mutationAuthorized: {
                store.allowsSubmission(entryID: entry.id, installationID: entry.installationID, serviceURL: entry.serviceURL,
                    accountID: entry.accountID, generation: generation)
            })
    }
}

private func assertLocatorBytes(_ data: Data, safeURL: String, file: StaticString = #filePath, line: UInt = #line) {
    let text = String(decoding: data, as: UTF8.self)
    let secrets = [
        "synthetic-pass", "ghp_syntheticexample", "synthetic-sign", "free-text-not-safe",
        "/tmp/skill-secret-path", "\\/tmp\\/skill-secret-path", "alice:",
    ]
    for secret in secrets {
        XCTAssertFalse(text.contains(secret), secret, file: file, line: line)
    }
    let escapedURL = safeURL.replacingOccurrences(of: "/", with: "\\/")
    XCTAssertTrue(text.contains(safeURL) || text.contains(escapedURL), text, file: file, line: line)
    XCTAssertTrue(text.contains("\"spaceId\":\"12\"") || text.contains("\"spaceId\" : \"12\""), file: file, line: line)
}

private func emptyAssetPage() throws -> AssetPage {
    try JSONDecoder().decode(AssetPage.self, from: JSONSerialization.data(withJSONObject: ["items": [], "nextCursor": NSNull()]))
}

private func checkoutFiles(_ package: ExternalSkillPackage) -> [LocalExternalSkillCheckoutFile] {
    package.files.map { LocalExternalSkillCheckoutFile(relativePath: $0.relativePath, data: $0.data, executable: $0.executable) }
}

private func sampleRegistration(enabled: Bool, capabilities: [String]) -> PluginRegistration {
    PluginRegistration(manifest: PluginManifest(id: "example-skills", displayName: "Example", version: "1", executable: "adapter.sh", capabilities: capabilities),
        sourceSpec: .localDirectory(url: URL(fileURLWithPath: "/tmp/example-skills"), developmentLink: false),
        resolvedRevision: nil, packageDigest: String(repeating: "ab", count: 32), enabled: enabled)
}

private final class RecordingTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        record(request)
        let body = """
        {"id":"22222222-2222-4222-8222-222222222222","kind":"skill","storageMode":"externalReference","externalReference":{"pluginId":"example-skills","externalId":"external-1","externalName":"sample","upstreamVersion":null,"expectedDigest":null,"locatorHints":{}},"slug":"sample","title":"sample","description":null,"tags":[],"favorite":false,"headRevisionId":null,"source":null,"createdAt":"2026-11-20T10:00:00Z","updatedAt":"2026-11-20T10:00:00Z"}
        """
        let response = HTTPURLResponse(url: request.url!, statusCode: request.httpMethod == "POST" ? 201 : 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        return (Data(body.utf8), response)
    }

    private func record(_ request: URLRequest) {
        lock.lock()
        requests.append(request)
        lock.unlock()
    }

    var recorded: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
