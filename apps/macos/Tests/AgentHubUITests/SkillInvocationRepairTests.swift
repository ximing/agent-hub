import AgentHubContract
import AgentHubCore
@testable import AgentHubUI
import Foundation
import XCTest

@MainActor
final class SkillInvocationRepairTests: XCTestCase {
    func testNewAuthorDraftFollowsNativeBooleanAndExistingRevisionDoesNotLower() async throws {
        let fake = FakeHub(); let app = try await makeModelTestApp(fake: fake)
        app.editor.beginNewDraft(kind: .skill)
        XCTAssertEqual(try invocation(app.editor.content), "modelSelectable")
        app.editor.body = "---\nname: new-skill\ndescription: Test\ndisable-model-invocation: true\n---\nBody\n"
        app.editor.addSkillFile(relativePath: "references/test.md", text: "test", executable: false)
        XCTAssertEqual(try invocation(app.editor.content), "userOnly")
        app.editor.body = app.editor.body.replacingOccurrences(of: "invocation: true", with: "invocation: false")
        app.editor.addSkillFile(relativePath: "references/two.md", text: "test", executable: false)
        XCTAssertEqual(try invocation(app.editor.content), "modelSelectable")
        let asset = try ModelTestFixtures.asset(id:ModelTestIDs.skillAsset,kind:"skill",head:ModelTestIDs.revision1)
        let existing = try ModelTestFixtures.skillRevision(assetID:asset.id.raw,id:ModelTestIDs.revision1,
            body:"---\nname: review\ndescription: Existing\n---\nExisting body\n")
        fake.assetResults[asset.id.raw] = .success(asset)
        fake.revisionResults["\(asset.id.raw)/\(ModelTestIDs.revision1)"] = .success(existing)
        await app.editor.load(assetID:asset.id.raw)
        XCTAssertEqual(try invocation(app.editor.content), "userOnly")
        app.editor.addSkillFile(relativePath:"references/existing.md",text:"Existing edit",executable:false)
        XCTAssertEqual(try invocation(app.editor.content), "userOnly", "editing a saved revision never silently lowers its requirements")
    }

    func testPreflightMismatchOffersConfirmationBeforeAnyInstallationMutation() async throws {
        let t = try await setup(); defer { try? FileManager.default.removeItem(at:t.root) }
        t.fake.installationReadinessResult = .success(try readiness())
        t.fake.createDeviceResult = .failure(HubClientError.invalidRequest("DEVICE_STAGE_REACHED"))
        await t.model.install(asset:t.asset,product:.claude)
        XCTAssertEqual(t.model.phase,.idle); XCTAssertNil(t.model.failure)
        XCTAssertTrue(t.model.canRepairInvocation)
        XCTAssertEqual(t.model.invocationRepairReview?.baseHeadID,ModelTestIDs.revision1)
        XCTAssertTrue(t.fake.profileRequests.isEmpty); XCTAssertTrue(t.fake.bindingRequests.isEmpty)
        XCTAssertTrue(t.fake.revisionRequests.isEmpty); XCTAssertTrue(t.fake.subscriptionRequests.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath:t.root.appendingPathComponent("state/installation-workflows.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath:t.root.appendingPathComponent("state/skill-invocation-repairs.json").path))
        XCTAssertTrue(t.model.records.isEmpty)
    }

    func testPreflightOrdinarySkillContinuesAndExplicitOrUnknownNativeRestrictionIsNotRepaired() async throws {
        for native in ["ordinary", "true", "quoted"] {
            let t = try await setup(); defer { try? FileManager.default.removeItem(at:t.root) }
            t.fake.installationReadinessResult = .success(try readiness())
            t.fake.createDeviceResult = .failure(HubClientError.invalidRequest("DEVICE_STAGE_REACHED"))
            let flag = native == "true" ? "disable-model-invocation: true\n" : (native == "quoted" ? "disable-model-invocation: \"true\"\n" : "")
            let revision = try repairRevision(assetID:t.asset.id.raw,id:ModelTestIDs.revision1,files:[
                (path:"SKILL.md",text:"---\nname: review\ndescription: Test\n" + flag + "---\nBody\n",mediaType:"text/markdown",executable:false)])
            var value = try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(revision)) as? [String:Any])
            if native == "ordinary" {
                var content = try XCTUnwrap(value["content"] as? [String:Any])
                var required = try XCTUnwrap(content["requiredSemantics"] as? [String:Any])
                required["invocation"] = "modelSelectable"; content["requiredSemantics"] = required; value["content"] = content
            }
            t.fake.revisionResults["\(t.asset.id.raw)/\(ModelTestIDs.revision1)"] = .success(try modelDecode(Revision.self,value))
            await t.model.install(asset:t.asset,product:.claude)
            XCTAssertFalse(t.model.canRepairInvocation,native)
            XCTAssertEqual(t.model.failure?.message,"DEVICE_STAGE_REACHED",native)
            XCTAssertTrue(t.fake.bindingRequests.isEmpty)
        }
    }

    func testPreflightKeepsExistingPinnedSelectionWhenHeadAdvances() async throws {
        let t = try await setup(); defer { try? FileManager.default.removeItem(at:t.root) }
        t.fake.installationReadinessResult = .success(try readiness())
        try LocalInstallationStore(directory:t.root.appendingPathComponent("state")).record(serviceURL:t.session.rememberedServiceURL!,
            accountID:t.session.accountID!,deviceID:ModelTestIDs.device)
        let intent = InstallationIntent(id:UUID().uuidString,service:LocalInstallationStore.normalizeServiceURL(t.session.rememberedServiceURL!),
            accountID:t.session.accountID!,deviceID:ModelTestIDs.device,assetID:t.asset.id.raw,assetName:t.asset.title,slug:t.asset.slug,
            product:.claude,projectPath:nil,automaticUpdates:false,pinnedRevisionID:ModelTestIDs.revision1,projectID:nil,
            localInstanceID:ModelTestIDs.device,deviceProjectID:nil,mappingGeneration:"0",profileID:UUID().uuidString,
            bindingID:nil,createKey:UUID().uuidString,installationID:nil,subscriptionUncertain:false,pendingReceipt:nil)
        try await t.model.workflowStore.save(intent)
        t.fake.assetResults[t.asset.id.raw] = .success(try ModelTestFixtures.asset(id:t.asset.id.raw,kind:"skill",head:ModelTestIDs.revision2))
        // Only the immutable pinned version exists in this fake. Reading latest would fail.
        await t.model.install(asset:t.asset,product:.claude,automaticUpdates:false)
        XCTAssertEqual(t.model.phase,.idle); XCTAssertNil(t.model.failure)
        XCTAssertTrue(t.model.canRepairInvocation)
        XCTAssertEqual(t.model.invocationRepairReview?.baseHeadID,ModelTestIDs.revision1)
        XCTAssertTrue(t.fake.profileRequests.isEmpty); XCTAssertTrue(t.fake.bindingRequests.isEmpty)
    }

    func testCancelledGenerationCannotRegisterDeviceFromStaleContext() async throws {
        let t = try await setup(); defer { try? FileManager.default.removeItem(at:t.root) }
        let epoch = t.session.sessionEpoch, capturedGeneration = t.model.operationGeneration
        let api = try XCTUnwrap(t.session.api), account = try XCTUnwrap(t.session.accountID)
        let service = try XCTUnwrap(t.session.rememberedServiceURL)
        t.fake.createDeviceResult = .failure(HubClientError.invalidRequest("unexpected device registration"))
        t.model.cancelReadsOrOperations()
        do {
            // The real repository returns nil; its post-await generation check must
            // reject this canceled request before it can register a remote device.
            _ = try await t.model.installationContext(api:api,service:service,accountID:account,
                epoch:epoch,generation:capturedGeneration)
            XCTFail("a stale context must be canceled")
        } catch is CancellationError { }
        catch { XCTFail("stale lookup reached an unauthorized mutation: \(error)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath:t.root.appendingPathComponent("state/installations.json").path),
            "a canceled context must not record a new device")
        XCTAssertTrue(t.fake.profileRequests.isEmpty); XCTAssertTrue(t.fake.bindingRequests.isEmpty)
    }

    func testPreflightAccountChangeRejectsLateReadWithoutOfferOrMutation() async throws {
        let t = try await setup(); defer { try? FileManager.default.removeItem(at:t.root) }
        t.fake.installationReadinessResult = .success(try readiness())
        let entered = expectation(description:"read entered")
        var continuation: CheckedContinuation<Asset,Error>?
        t.fake.assetHandler = { _ in try await withCheckedThrowingContinuation { continuation = $0; entered.fulfill() } }
        let operation = Task { await t.model.install(asset:t.asset,product:.claude) }
        await fulfillment(of:[entered],timeout:2)
        await t.session.logout(); t.model.invalidateAccountScope()
        continuation?.resume(returning:t.asset)
        await operation.value
        XCTAssertFalse(t.model.canRepairInvocation); XCTAssertNil(t.model.invocationRepairReview)
        XCTAssertEqual(t.model.phase,.idle); XCTAssertNil(t.model.failure)
        XCTAssertTrue(t.fake.profileRequests.isEmpty); XCTAssertTrue(t.fake.bindingRequests.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath:t.root.appendingPathComponent("state/installation-workflows.json").path))
    }

    func testReviewedHeadCASStopsBeforeAnyUpload() async throws {
        let t = try await setup(); defer { try? FileManager.default.removeItem(at: t.root) }
        t.fake.assetResults[t.asset.id.raw] = .success(try ModelTestFixtures.asset(id: t.asset.id.raw, kind: "skill", head: ModelTestIDs.revision2))
        var uploads = 0
        t.fake.uploadHandler = { _, _ in uploads += 1; throw HubClientError.transport("should not upload") }
        await t.model.repairInvocationAndInstall(asset: t.asset, product: .claude)
        XCTAssertEqual(t.model.failure?.code, "CONFLICT"); XCTAssertEqual(uploads, 0)
        XCTAssertTrue(t.model.canRepairInvocation)
    }

    func testUnknownFinalizeAndRestartResumeSameUploadAndKeyWithoutDuplicatePublication() async throws {
        let t = try await setup(); defer { try? FileManager.default.removeItem(at: t.root) }
        var uploads = 0, puts = 0, finalizes: [(String, String?)] = []
        var requestSnapshot: CreateUploadRequest?
        t.fake.uploadHandler = { request, _ in requestSnapshot = request; uploads += 1; return try self.upload(request) }
        t.fake.uploadSessionHandler = { _ in try self.upload(try XCTUnwrap(requestSnapshot)).upload }
        t.fake.putUploadHandler = { _, _ in puts += 1 }
        t.fake.finalizeUploadHandler = { id, key in
            finalizes.append((id,key)); throw HubClientError.transport("unknown finalize outcome")
        }
        await t.model.repairInvocationAndInstall(asset: t.asset, product: .claude)
        XCTAssertEqual(uploads, 1); XCTAssertEqual(puts, 1)
        let restarted = InstallationModel(session: t.session, stateDirectory: t.root.appendingPathComponent("state"), homeDirectory: t.root.appendingPathComponent("home"))
        restarted.canRepairInvocation = true; restarted.invocationRepairReview = t.model.invocationRepairReview
        await restarted.repairInvocationAndInstall(asset: t.asset, product: .claude)
        XCTAssertEqual(uploads, 1); XCTAssertEqual(puts, 1); XCTAssertEqual(finalizes.count, 2)
        XCTAssertEqual(finalizes[0].0, finalizes[1].0); XCTAssertEqual(finalizes[0].1, finalizes[1].1)
        let disk = try Data(contentsOf: t.root.appendingPathComponent("state/skill-invocation-repairs.json"))
        let diskText = String(decoding: disk, as: UTF8.self)
        XCTAssertFalse(diskText.contains("SKILL.md")); XCTAssertFalse(diskText.contains("signed.invalid")); XCTAssertFalse(diskText.contains("Package body"))
    }

    func testAuthoritativeExpiredUploadStartsFreshSessionAndKeepsReviewedHeadCAS() async throws {
        let t = try await setup(); defer { try? FileManager.default.removeItem(at:t.root) }
        var uploads = 0, puts = 0, finalizes = 0
        var snapshot: CreateUploadRequest?
        t.fake.uploadHandler = { request, _ in uploads += 1; snapshot = request; return try self.upload(request) }
        t.fake.putUploadHandler = { _, _ in puts += 1 }
        t.fake.finalizeUploadHandler = { _, _ in finalizes += 1; throw HubClientError.transport("unknown finalize") }
        await t.model.repairInvocationAndInstall(asset:t.asset,product:.claude)
        t.fake.uploadSessionHandler = { _ in
            let response = try self.upload(try XCTUnwrap(snapshot))
            var value = try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(response.upload)) as? [String:Any])
            value["state"] = "expired"
            return try modelDecode(UploadSession.self,value)
        }
        await t.model.repairInvocationAndInstall(asset:t.asset,product:.claude)
        XCTAssertEqual(uploads,2); XCTAssertEqual(puts,2); XCTAssertEqual(finalizes,2)
        XCTAssertEqual(snapshot?.baseRevisionId,ModelTestIDs.revision1)
    }

    func testUnconfirmedPutRetriesFreshOpenSessionBeforeFinalize() async throws {
        let t = try await setup(); defer { try? FileManager.default.removeItem(at: t.root) }
        var uploads = 0, puts = 0, finalized = 0
        t.fake.uploadHandler = { request, _ in uploads += 1; return try self.upload(request) }
        t.fake.putUploadHandler = { _, _ in puts += 1; if puts == 1 { throw HubClientError.transport("PUT uncertain") } }
        t.fake.finalizeUploadHandler = { _, _ in finalized += 1; throw HubClientError.transport("stop after PUT") }
        await t.model.repairInvocationAndInstall(asset: t.asset, product: .claude)
        XCTAssertEqual(finalized, 0)
        await t.model.repairInvocationAndInstall(asset: t.asset, product: .claude)
        XCTAssertEqual(uploads, 2); XCTAssertEqual(puts, 2); XCTAssertEqual(finalized, 1)
    }

    func testDuplicateClickAndAccountSwitchRejectLateUploadBeforePutOrFinalize() async throws {
        let t = try await setup(); defer { try? FileManager.default.removeItem(at: t.root) }
        let entered = expectation(description: "upload entered")
        var continuation: CheckedContinuation<CreateUploadResponse, Error>?
        var uploads = 0, puts = 0
        t.fake.uploadHandler = { request, _ in
            uploads += 1
            return try await withCheckedThrowingContinuation { continuation = $0; entered.fulfill() }
        }
        t.fake.putUploadHandler = { _, _ in puts += 1 }
        let operation = Task { await t.model.repairInvocationAndInstall(asset: t.asset, product: .claude) }
        await fulfillment(of: [entered], timeout: 2)
        await t.model.repairInvocationAndInstall(asset: t.asset, product: .claude)
        XCTAssertEqual(uploads, 1)
        t.model.invalidateAccountScope()
        continuation?.resume(returning: try upload(CreateUploadRequest(assetId: t.asset.id.raw, baseRevisionId: ModelTestIDs.revision1,
            contentDigest: String(repeating: "a", count: 64), byteLength: 1, fileCount: 1, content: .null)))
        await operation.value
        XCTAssertEqual(puts, 0); XCTAssertFalse(t.model.canRepairInvocation); XCTAssertEqual(t.model.phase, .idle)
    }

    func testTypedInvocationDiagnosticRequiredAndArchivePreservesExecutableBytes() async throws {
        let t = try await setup(); defer { try? FileManager.default.removeItem(at: t.root) }
        let diagnostic: [String:Any] = ["code":"CROSS_READER_SEMANTIC_GAP","reader":"claude","semantic":"invocation:userOnly",
            "expression":"unknown","evidenceKind":NSNull(),"message":"unverified", "requiredSemantics":["invocation":"userOnly","toolAuthorization":false,"subAgent":false,"dynamicPreprocess":false]]
        let details = try JSONDecoder().decode(JSONValue.self, from: JSONSerialization.data(withJSONObject: ["diagnostics":[diagnostic]]))
        let error = HubClientError.conflict(HubServerError(status:409,code:"CROSS_READER_SEMANTIC_GAP",message:"gap",details:details))
        XCTAssertTrue(InstallationModel.hasInvocationDiagnostic(error))
        XCTAssertTrue(InstallationModel.semanticGapMessage(error).contains("Claude Code：仅用户调用"))
        XCTAssertEqual(InstallationModel.semanticDiagnostics(error).count,1)
        XCTAssertFalse(InstallationModel.hasInvocationDiagnostic(HubClientError.conflict(HubServerError(status:409,code:"CROSS_READER_SEMANTIC_GAP",message:"invocation:userOnly",details:nil))))
        guard case let .skill(content) = t.original.content else { return XCTFail() }
        let archive = try InstallationModel.repairArchive(content)
        XCTAssertTrue(String(decoding: archive, as: UTF8.self).contains("Package body"))
        // The executable script retains its source bytes and ustar mode.
        let scriptHeader = try XCTUnwrap(archive.range(of: Data("scripts/run.sh".utf8)))
        XCTAssertEqual(String(decoding: archive[(scriptHeader.lowerBound+100)..<(scriptHeader.lowerBound+107)], as:UTF8.self), "0000755")
    }

    private func invocation(_ value: JSONValue?) throws -> String {
        guard case let .object(fields)? = value, case let .object(required)? = fields["requiredSemantics"], case let .string(mode)? = required["invocation"] else { throw HubClientError.decoding("semantics missing") }
        return mode
    }

    private func setup() async throws -> (model: InstallationModel, session: SessionModel, fake: FakeHub, root: URL, asset: Asset, original: Revision) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("invocation-repair-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("home"), withIntermediateDirectories:true)
        let fake = FakeHub(); _ = try await makeModelTestApp(fake:fake)
        let credentials = try SessionCredentialConfiguration(serviceURL: URL(string: "https://repair.invalid")!, store: InMemoryCredentialStore(), preferences: MemorySessionAccountPreferences())
        let session = SessionModel(credentials: credentials) { _ in fake }
        await session.signIn(displayName:"test",password:"test")
        let model = InstallationModel(session:session,stateDirectory:root.appendingPathComponent("state"),homeDirectory:root.appendingPathComponent("home"))
        let asset = try ModelTestFixtures.asset(id:ModelTestIDs.skillAsset,kind:"skill",head:ModelTestIDs.revision1)
        let original = try repairRevision(assetID:asset.id.raw,id:ModelTestIDs.revision1,files:[
            (path:"SKILL.md",text:"---\nname: review\ndescription: Test\n---\nPackage body\n",mediaType:"text/markdown",executable:false),
            (path:"scripts/run.sh",text:"#!/bin/sh\necho test\n",mediaType:"text/x-shellscript",executable:true)])
        fake.assetResults[asset.id.raw] = .success(asset)
        fake.revisionResults["\(asset.id.raw)/\(ModelTestIDs.revision1)"] = .success(original)
        model.invocationRepairReview = InvocationRepairReview(service:LocalInstallationStore.normalizeServiceURL(session.rememberedServiceURL!),accountID:session.accountID!,assetID:asset.id.raw,baseHeadID:ModelTestIDs.revision1)
        model.canRepairInvocation = true
        return (model,session,fake,root,asset,original)
    }

    private func readiness() throws -> InstallationReadiness {
        try modelDecode(InstallationReadiness.self,["protocolVersion":1,"adapterVersion":"2026-11-22","exactRevisionCompile":true,
            "nativeSkillEntry":"native-skill-directory","nativeSkillTargets":[["product":"claude","scope":"user","logicalRoot":"claudeUserSkills","deploymentEnabled":true,"profileVersion":"fixture"]]])
    }

    private func upload(_ request: CreateUploadRequest) throws -> CreateUploadResponse {
        try modelDecode(CreateUploadResponse.self,["upload":["id":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","userId":"11111111-1111-4111-8111-111111111111","state":"open","baseRevisionId":request.baseRevisionId as Any,"contentDigest":request.contentDigest,"byteLength":request.byteLength,"fileCount":request.fileCount,"expiresAt":"2099-01-01T00:00:00Z","createdAt":"2026-11-25T00:00:00Z"],"put":["method":"PUT","url":"https://signed.invalid/example","expiresAt":"2099-01-01T00:00:00Z","contentType":"application/x-tar"]])
    }
}

private func repairRevision(assetID: String, id: String, files: [(path:String,text:String,mediaType:String,executable:Bool)]) throws -> Revision {
    try modelDecode(Revision.self,["id":id,"assetId":assetID,"kind":"skill","baseRevisionId":NSNull(),"contentDigest":ModelTestFixtures.digest,"sourceObjectKey":NSNull(),"manifest":[],"createdAt":ModelTestFixtures.timestamp,"content":["kind":"skill","description":"Imported","requiredSemantics":["invocation":"userOnly","toolAuthorization":false,"subAgent":false,"dynamicPreprocess":false],"optionalExtensions":[],"files":files.map { ["relativePath":$0.path,"byteLength":$0.text.utf8.count,"digest":HubDigest.sha256Hex(Data($0.text.utf8)),"mediaType":$0.mediaType,"executable":$0.executable,"text":$0.text] }]])
}
