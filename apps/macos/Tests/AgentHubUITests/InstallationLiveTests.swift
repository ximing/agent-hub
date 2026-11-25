import AgentHubContract
import AgentHubCore
@testable import AgentHubUI
import CryptoKit
import Foundation
import XCTest

/// Opt-in: launched by the isolated test PostgreSQL/S3/HTTP/worker harness.
/// No real account, real Agent directory or credential is used.
@MainActor
final class InstallationLiveTests: XCTestCase {
    func testRealHTTPWorkerAndS3InstallUpdateAndPin() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let rawURL = env["AGENT_HUB_INSTALL_E2E_BASE_URL"], let base = URL(string: rawURL),
              let name = env["AGENT_HUB_INSTALL_E2E_ACCOUNT"], let password = env["AGENT_HUB_INSTALL_E2E_PASSWORD"],
              let assetID = env["AGENT_HUB_INSTALL_E2E_ASSET_ID"] else { throw XCTSkip("isolated installation HTTP harness is not active") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("managed-live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let (session, model) = try await client(base: base, account: name, password: password, root: root.appendingPathComponent("mac-a"))
        let api = try XCTUnwrap(session.api)
        var initial = try await api.asset(id: assetID)
        let incorrectRevisionID = try XCTUnwrap(initial.headRevisionId?.raw)
        let incorrectRevision = try await api.revision(assetId:assetID, revisionId:incorrectRevisionID)
        guard case let .skill(incorrectContent) = incorrectRevision.content else { return XCTFail("test skill required") }
        XCTAssertEqual(incorrectContent.requiredSemantics.invocation.raw, "userOnly")
        var originalRevision = incorrectRevisionID
        var callbacks = 0; model.onInstallationChanged = { callbacks += 1 }
        var legacyBindings: [Binding] = []
        var legacyOtherDevice: String?
        var otherLegacyState: DesiredState?
        let otherMembership = UUID().uuidString.lowercased()
        for product in [LocalAgentProduct.claude, .grok, .antigravity] {
            if product == .grok {
                let other = try await api.createDevice(CreateDeviceRequest(name:"isolated old distribution second Mac"),idempotencyKey:UUID().uuidString)
                legacyOtherDevice = other.id.raw
                let thisDevice = try XCTUnwrap(session.thisDeviceID ?? model.resolvedDeviceID)
                for legacyProduct in ["claude","codex","grok","antigravity"] {
                    let binding = try await api.createBinding(BindingCreateRequest(assetId:assetID,scope:"user",projectId:nil,
                        targets:[BindingTargetBody(product:legacyProduct,surface:"user",nativeEntry:"skill")],
                        revisionSelector:RevisionSelectorBody(kind:"pinned",revisionId:incorrectRevisionID),enabled:true,generation:"0",requiredSemantics:nil),
                        idempotencyKey:UUID().uuidString)
                    legacyBindings.append(binding)
                    _ = try await api.putSubscription(deviceId:thisDevice,bindingId:binding.id.raw,
                        request:SubscriptionBody(baseGeneration:"0",localInstanceIds:[thisDevice,otherMembership],enabled:true,tombstone:false),idempotencyKey:UUID().uuidString)
                    _ = try await api.putSubscription(deviceId:other.id.raw,bindingId:binding.id.raw,
                        request:SubscriptionBody(baseGeneration:"0",localInstanceIds:[other.id.raw],enabled:true,tombstone:false),idempotencyKey:UUID().uuidString)
                }
                otherLegacyState = try await api.desiredState(deviceId:other.id.raw)
            }
            await model.install(asset: initial, product: product)
            if product == .claude {
                XCTAssertEqual(model.phase,.idle)
                XCTAssertNil(model.failure, "old mismatched metadata offers confirmation without a red installation failure")
                XCTAssertTrue(model.canRepairInvocation, "read-only preflight must offer an explicit repair")
                let untouchedBindings = try await api.listBindings(BindingListQuery(assetId:assetID,deviceId:session.thisDeviceID))
                XCTAssertEqual(untouchedBindings.total,0,"preflight must not create any installation relationship")
                let beforeRepair = try await api.asset(id:assetID)
                XCTAssertEqual(beforeRepair.headRevisionId?.raw, incorrectRevisionID,
                    "normal install must never silently rewrite incorrect metadata")
                XCTAssertTrue(model.records.isEmpty)
                await model.repairInvocationAndInstall(asset:initial, product:product)
                if env["AGENT_HUB_INSTALL_E2E_FAULT_SUBSCRIPTION_ONCE"] == "true" {
                    XCTAssertEqual(model.failure?.code,"E2E_SUBSCRIPTION_RETRY")
                    let beforeRetry = try await api.listBindings(BindingListQuery(assetId:assetID,deviceId:session.thisDeviceID))
                    XCTAssertEqual(beforeRetry.total,1)
                    let bindingID = beforeRetry.items.first?.binding.id
                    await model.install(asset:initial,product:product)
                    let afterRetry = try await api.listBindings(BindingListQuery(assetId:assetID,deviceId:session.thisDeviceID))
                    XCTAssertEqual(afterRetry.total,1)
                    XCTAssertEqual(afterRetry.items.first?.binding.id,bindingID)
                }
                initial = try await api.asset(id:assetID)
                originalRevision = try XCTUnwrap(initial.headRevisionId?.raw)
                XCTAssertNotEqual(originalRevision, incorrectRevisionID)
                let repaired = try await api.revision(assetId:assetID, revisionId:originalRevision)
                XCTAssertEqual(repaired.baseRevisionId?.raw, incorrectRevisionID)
                XCTAssertNotNil(repaired.sourceObjectKey, "repair must publish an official source object")
                guard case let .skill(repairedContent) = repaired.content else { return XCTFail("repaired skill required") }
                XCTAssertEqual(repairedContent.requiredSemantics.invocation.raw, "modelSelectable")
                XCTAssertEqual(repairedContent.files, incorrectContent.files, "repair preserves every source byte and executable metadata")
                XCTAssertEqual(repairedContent.optionalExtensions, incorrectContent.optionalExtensions)
                let old = try await api.revision(assetId:assetID,revisionId:incorrectRevisionID)
                XCTAssertEqual(old, incorrectRevision, "old immutable revision remains unchanged")
            }
            if product == .grok {
                XCTAssertEqual(model.failure?.code,"TARGET_PATH_CONFLICT")
                XCTAssertTrue(model.canResolveLegacySubscriptions)
                XCTAssertEqual(model.legacySubscriptionConflicts.count,4)
                let thisDevice = try XCTUnwrap(session.thisDeviceID ?? model.resolvedDeviceID)
                let before = try await api.desiredState(deviceId:thisDevice)
                let native = try XCTUnwrap(before.bindings.first { $0.targets.first?.product.raw == "grok" && $0.targets.first?.nativeEntry == "native-skill-directory" })
                let nativeSubscription = try XCTUnwrap(before.subscriptions.first { $0.bindingId == native.id })
                // A later added membership belongs to this same subscription and must
                // survive the ordinary install retry as well as legacy resolution.
                _ = try await api.putSubscription(deviceId:thisDevice,bindingId:native.id.raw,
                    request:SubscriptionBody(baseGeneration:nativeSubscription.generation.raw,
                        localInstanceIds:[thisDevice,otherMembership],enabled:true,tombstone:false),idempotencyKey:UUID().uuidString)
                await model.install(asset:initial,product:product)
                XCTAssertEqual(model.failure?.code,"TARGET_PATH_CONFLICT")
                XCTAssertTrue(model.canResolveLegacySubscriptions)
                let untouched = try await api.desiredState(deviceId:thisDevice)
                XCTAssertTrue(untouched.subscriptions.filter { legacyBindings.map(\.id).contains($0.bindingId) }.allSatisfy { $0.enabled && $0.localInstanceIds.map(\.raw).contains(thisDevice) })
                await model.resolveLegacySubscriptionsAndInstall(asset:initial,product:product)
                let after = try await api.desiredState(deviceId:thisDevice)
                let keptNative = try XCTUnwrap(after.bindings.first { $0.id == native.id })
                XCTAssertEqual(keptNative,native,"resolution reuses the current native binding")
                XCTAssertEqual(after.subscriptions.first { $0.bindingId == native.id }?.localInstanceIds.map(\.raw).sorted(),[thisDevice,otherMembership].sorted())
                for old in legacyBindings {
                    let unchangedBinding = try await api.binding(id:old.id.raw)
                    XCTAssertEqual(unchangedBinding,old,"global legacy binding remains unchanged")
                    let sub = try XCTUnwrap(after.subscriptions.first { $0.bindingId == old.id })
                    XCTAssertEqual(sub.localInstanceIds.map(\.raw),[otherMembership]); XCTAssertTrue(sub.enabled); XCTAssertNil(sub.tombstonedAt)
                }
                let otherAfter = try await api.desiredState(deviceId:try XCTUnwrap(legacyOtherDevice))
                XCTAssertEqual(otherAfter.bindings,otherLegacyState?.bindings)
                XCTAssertEqual(otherAfter.subscriptions,otherLegacyState?.subscriptions,"second Mac subscriptions remain unchanged")
            }
            XCTAssertEqual(model.phase, .installed, model.failure?.message ?? model.status)
        }
        let project = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        await model.install(asset: initial, product: .codex, projectDirectory: project, automaticUpdates: false)
        XCTAssertEqual(model.phase, .installed, model.failure?.message ?? model.status)
        XCTAssertEqual(model.records.count, 4); XCTAssertEqual(model.installedCount, 4)
        XCTAssertEqual(callbacks, 4)
        let committed = try await ManagedInstallationStore(directory: root.appendingPathComponent("mac-a/state")).records()
        XCTAssertTrue(committed.allSatisfy { !$0.receiptPending }, "real HTTP receipts must be accepted and durably acknowledged")
        XCTAssertTrue(model.records.allSatisfy { !$0.receiptPending })
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("mac-a/home/.gemini/config/skills.json").path))

        let policyRecord = try XCTUnwrap(model.records.first { $0.product == .grok })
        await model.setAutomaticUpdates(recordID: policyRecord.id, enabled: false)
        XCTAssertNil(model.failure)
        XCTAssertEqual(model.records.first { $0.id == policyRecord.id }?.automaticUpdates, false)
        let fixedBinding = try await api.binding(id: try XCTUnwrap(policyRecord.bindingID))
        XCTAssertEqual(fixedBinding.revisionSelector.kind.raw, "pinned")
        XCTAssertEqual(fixedBinding.revisionSelector.revisionId?.raw, originalRevision)
        let secondRevision = try await publish(api: api, session:session, assetID: assetID, suffix: "second")
        await model.checkForUpdates()
        XCTAssertEqual(model.records.filter(\.automaticUpdates).map(\.revisionID), Array(repeating: secondRevision, count: 2))
        XCTAssertEqual(model.records.first { $0.id == policyRecord.id }?.revisionID, originalRevision,
            "an independent global pinned native location must not block or follow other native copies")
        let pinned = try XCTUnwrap(model.records.first { $0.product == .codex && $0.projectDirectory != nil })
        XCTAssertEqual(pinned.revisionID, originalRevision)
        XCTAssertEqual(pinned.entityURL, project.appendingPathComponent(".agents/skills/\(initial.slug)"))
        await model.setAutomaticUpdates(recordID: policyRecord.id, enabled: true)
        XCTAssertNil(model.failure)
        XCTAssertEqual(model.records.first { $0.id == policyRecord.id }?.automaticUpdates, true)
        let followingBinding = try await api.binding(id: try XCTUnwrap(policyRecord.bindingID))
        XCTAssertEqual(followingBinding.revisionSelector.kind.raw, "followLatest")
        await model.checkForUpdates()
        XCTAssertEqual(model.records.first { $0.id == policyRecord.id }?.revisionID, secondRevision)

        let restarted = InstallationModel(session: session, stateDirectory: root.appendingPathComponent("mac-a/state"), homeDirectory: root.appendingPathComponent("mac-a/home"))
        await restarted.refreshRecords()
        XCTAssertEqual(restarted.installedCount, 4)
        let changed = try XCTUnwrap(restarted.records.first { $0.product == .claude })
        let skillFile = changed.entityURL.appendingPathComponent("SKILL.md")
        let changedBytes = Data("user-owned local modification\n".utf8)
        try changedBytes.write(to: skillFile)
        let thirdRevision = try await publish(api: api, session:session, assetID: assetID, suffix: "third")
        await restarted.checkForUpdates()
        XCTAssertEqual(try Data(contentsOf: skillFile), changedBytes)
        XCTAssertEqual(restarted.localStates[changed.id], .modified)
        XCTAssertEqual(restarted.records.first { $0.id == changed.id }?.revisionID, secondRevision)
        XCTAssertTrue(restarted.records.filter { $0.automaticUpdates && $0.product != .claude }.allSatisfy { $0.revisionID == thirdRevision })
        XCTAssertEqual(restarted.records.first { !$0.automaticUpdates }?.revisionID, originalRevision)
        let updatedRecords = try await ManagedInstallationStore(directory: root.appendingPathComponent("mac-a/state")).records()
        XCTAssertTrue(updatedRecords.allSatisfy { !$0.receiptPending }, "updated versions must have real accepted receipts")

        // Two distinct device identities, independent temporary homes, same real account/server asset.
        let (otherSession, otherMac) = try await client(base: base, account: name, password: password, root: root.appendingPathComponent("mac-b"))
        let current = try await api.asset(id: assetID)
        await otherMac.install(asset: current, product: .claude, automaticUpdates: false)
        XCTAssertEqual(otherMac.phase, .installed, otherMac.failure?.message ?? otherMac.status)
        XCTAssertNotEqual(otherSession.thisDeviceID, session.thisDeviceID)
        XCTAssertEqual(otherMac.records.count, 1)
        XCTAssertEqual(otherMac.records.first?.revisionID, thirdRevision)
        XCTAssertEqual(try Data(contentsOf: skillFile), changedBytes)
        await session.logout()
        restarted.invalidateAccountScope(); await restarted.refreshRecords()
        XCTAssertEqual(restarted.records.count, 4)
        XCTAssertFalse(restarted.records.contains { restarted.canManage(record: $0) })
    }

    private func client(base: URL, account: String, password: String, root: URL) async throws -> (SessionModel, InstallationModel) {
        let home = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let credentials = try SessionCredentialConfiguration(serviceURL: base, store: InMemoryCredentialStore(), preferences: MemorySessionAccountPreferences())
        let session = SessionModel(credentials: credentials, installationStore: LocalInstallationStore(directory: root.appendingPathComponent("identity"))) {
            LiveHubAPI(baseURL: base, bearerToken: $0)
        }
        await session.signIn(displayName: account, password: password)
        XCTAssertTrue(session.authenticated, session.failure?.message ?? "test login failed")
        return (session, InstallationModel(session: session, stateDirectory: root.appendingPathComponent("state"), homeDirectory: home))
    }

    private func publish(api: any HubAPI, session: SessionModel, assetID: String, suffix: String) async throws -> String {
        let asset = try await api.asset(id: assetID)
        let revision = try await api.revision(assetId: assetID, revisionId: try XCTUnwrap(asset.headRevisionId?.raw))
        guard case let .skill(content) = revision.content else { throw HubClientError.invalidRequest("test asset is not a skill") }
        var files: [UstarArchive.File] = []
        let wireFiles: [JSONValue] = try content.files.map { file in
            let originalText = try XCTUnwrap(file.text, "isolated publication fixture must contain UTF-8 text")
            let text = originalText + (file.relativePath == "SKILL.md" ? "\nLive installation update \(suffix).\n" : "")
            let bytes = Data(text.utf8); files.append(.init(path: file.relativePath, bytes: bytes, executable:file.executable))
            return .object(["relativePath":.string(file.relativePath),"byteLength":.number(Double(bytes.count)),
                "digest":.string(HubDigest.sha256Hex(bytes)),"mediaType":.string(file.mediaType),"executable":.bool(file.executable),"text":.string(text)])
        }
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(content)) as? [String: Any])
        let jsonFiles = try JSONSerialization.jsonObject(with: JSONEncoder().encode(wireFiles))
        json["files"] = jsonFiles
        var wire = try JSONDecoder().decode(JSONValue.self, from: JSONSerialization.data(withJSONObject: json))
        if suffix == "second" {
            // Exercise the actual GUI authoring default rather than a handcrafted
            // permissive semantics fixture. Publish that content through real upload.
            let editor = AssetEditorModel(session:session)
            editor.beginNewDraft(kind:.skill)
            editor.title = asset.title; editor.slug = asset.slug; editor.summary = content.description
            for file in content.files where file.relativePath != "SKILL.md" {
                editor.addSkillFile(relativePath:file.relativePath,text:try XCTUnwrap(file.text),executable:file.executable)
            }
            editor.replaceSkillFile(relativePath:"SKILL.md", text:try XCTUnwrap(content.files.first { $0.relativePath == "SKILL.md" }?.text) + "\nLive installation update \(suffix).\n")
            wire = try XCTUnwrap(editor.content)
            let authored = try JSONDecoder().decode(SkillContent.self,from:JSONEncoder().encode(wire))
            XCTAssertEqual(authored.requiredSemantics.invocation.raw,"modelSelectable")
            files = authored.files.map { .init(path:$0.relativePath,bytes:Data(($0.text ?? "").utf8),executable:$0.executable) }
        }
        let archive = try UstarArchive.encode(files: files)
        let upload = try await api.createUpload(CreateUploadRequest(assetId: assetID, baseRevisionId: asset.headRevisionId?.raw,
            contentDigest: HubDigest.sha256Hex(archive), byteLength: archive.count, fileCount: files.count, content: wire), idempotencyKey: UUID().uuidString)
        try await api.putUploadBytes(archive, to: upload.put.url)
        let job = try await api.finalizeUpload(id: upload.upload.id.raw, idempotencyKey: UUID().uuidString)
        for _ in 0..<120 {
            let status = try await api.job(id: job.id.raw)
            if status.status.raw == "failed" { throw HubClientError.invalidRequest("isolated upload verification failed") }
            if status.status.raw == "succeeded" {
                let updated = try await api.asset(id: assetID)
                return try XCTUnwrap(updated.headRevisionId?.raw)
            }
            try await Task.sleep(for: .seconds(1))
        }
        throw HubClientError.transport("isolated publication deadline exceeded")
    }
}
