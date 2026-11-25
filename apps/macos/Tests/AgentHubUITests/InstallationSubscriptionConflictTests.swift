import AgentHubContract
import AgentHubCore
@testable import AgentHubUI
import Foundation
import XCTest

@MainActor
final class InstallationSubscriptionConflictTests: XCTestCase {
    func testReviewDoesNotMutateAndConfirmationRemovesOnlyThisMembership() async throws {
        let t = try await setup(); defer { try? FileManager.default.removeItem(at:t.root) }
        try await t.model.reviewLegacySubscriptionConflict(intent:t.intent,context:t.context,logicalRoot:"agentsUserSkills")
        XCTAssertEqual(t.model.legacySubscriptionConflicts.count,4)
        XCTAssertTrue(t.model.canResolveLegacySubscriptions)
        XCTAssertTrue(t.fake.subscriptionRequests.isEmpty); XCTAssertTrue(t.fake.bindingRequests.isEmpty)
        let bindings = t.state.bindings
        await t.model.resolveLegacySubscriptionsAndInstall(asset:t.asset,product:.grok)
        XCTAssertEqual(t.state.putBindings.count,4)
        XCTAssertEqual(try JSONSerialization.data(withJSONObject:t.state.bindings,options:.sortedKeys),
            try JSONSerialization.data(withJSONObject:bindings,options:.sortedKeys),"global bindings remain unchanged")
        for value in t.state.subscriptions where value["bindingId"] as? String != t.intent.bindingID {
            XCTAssertFalse((value["localInstanceIds"] as? [String] ?? []).contains(t.intent.localInstanceID))
            XCTAssertTrue(value["tombstonedAt"] is NSNull)
        }
        let first = try XCTUnwrap(t.state.subscriptions.first { $0["bindingId"] as? String == t.state.legacyIDs[0] })
        XCTAssertEqual(first["localInstanceIds"] as? [String],[t.state.otherInstance])
        XCTAssertEqual(first["enabled"] as? Bool,true)
        XCTAssertTrue(t.fake.bindingRequests.isEmpty)
    }

    func testLostResponseRetrySkipsCommittedSubscription() async throws {
        let t = try await setup(); defer { try? FileManager.default.removeItem(at:t.root) }
        try await t.model.reviewLegacySubscriptionConflict(intent:t.intent,context:t.context,logicalRoot:"agentsUserSkills")
        var lost = false
        t.fake.subscriptionIdentityHandler = { device,binding,request in
            let response = try t.state.apply(device:device,binding:binding,request:request)
            if !lost { lost = true; throw HubClientError.transport("response lost") }
            return response
        }
        await t.model.resolveLegacySubscriptionsAndInstall(asset:t.asset,product:.grok)
        XCTAssertEqual(t.state.putBindings.count,1); XCTAssertTrue(t.model.canResolveLegacySubscriptions)
        await t.model.resolveLegacySubscriptionsAndInstall(asset:t.asset,product:.grok)
        XCTAssertEqual(t.state.putBindings.count,4)
        XCTAssertEqual(Set(t.state.putBindings).count,4,"completed removal must never be PUT again")
        XCTAssertTrue(t.fake.bindingRequests.isEmpty)
    }

    func testPartialFailureAndRestartReviewOnlyRemainingSettings() async throws {
        let t = try await setup(); defer { try? FileManager.default.removeItem(at:t.root) }
        try await t.model.reviewLegacySubscriptionConflict(intent:t.intent,context:t.context,logicalRoot:"agentsUserSkills")
        var successful = 0
        t.fake.subscriptionIdentityHandler = { device,binding,request in
            if successful == 2 { throw HubClientError.transport("offline after two") }
            successful += 1
            return try t.state.apply(device:device,binding:binding,request:request)
        }
        await t.model.resolveLegacySubscriptionsAndInstall(asset:t.asset,product:.grok)
        XCTAssertEqual(t.state.putBindings.count,2)
        let restarted = InstallationModel(session:t.session,stateDirectory:t.root.appendingPathComponent("state"),homeDirectory:t.root.appendingPathComponent("home"))
        let context = InstallationContext(api:t.fake,identity:t.context.identity,epoch:t.session.sessionEpoch,generation:restarted.operationGeneration)
        t.fake.subscriptionIdentityHandler = { device,binding,request in try t.state.apply(device:device,binding:binding,request:request) }
        try await restarted.reviewLegacySubscriptionConflict(intent:t.intent,context:context,logicalRoot:"agentsUserSkills")
        XCTAssertEqual(restarted.legacySubscriptionConflicts.count,2)
        await restarted.resolveLegacySubscriptionsAndInstall(asset:t.asset,product:.grok)
        XCTAssertEqual(t.state.putBindings.count,4); XCTAssertEqual(Set(t.state.putBindings).count,4)
        XCTAssertTrue(t.fake.bindingRequests.isEmpty)
    }

    func testChangedGenerationOrTargetRejectsConfirmationWithoutPut() async throws {
        let t = try await setup(); defer { try? FileManager.default.removeItem(at:t.root) }
        try await t.model.reviewLegacySubscriptionConflict(intent:t.intent,context:t.context,logicalRoot:"agentsUserSkills")
        t.state.bindings[0]["generation"] = "2"
        await t.model.resolveLegacySubscriptionsAndInstall(asset:t.asset,product:.grok)
        XCTAssertTrue(t.state.putBindings.isEmpty)
        XCTAssertFalse(t.model.canResolveLegacySubscriptions)
        XCTAssertEqual(t.model.failure?.code,"CONFLICT")
        try await t.model.reviewLegacySubscriptionConflict(intent:t.intent,context:t.context,logicalRoot:"agentsUserSkills")
        await t.model.resolveLegacySubscriptionsAndInstall(asset:t.asset,product:.codex)
        XCTAssertTrue(t.state.putBindings.isEmpty)
        XCTAssertFalse(t.model.canResolveLegacySubscriptions)
    }

    func testAccountChangeRejectsLateConfirmationRead() async throws {
        let t = try await setup(); defer { try? FileManager.default.removeItem(at:t.root) }
        try await t.model.reviewLegacySubscriptionConflict(intent:t.intent,context:t.context,logicalRoot:"agentsUserSkills")
        let entered = expectation(description:"confirmation read")
        var continuation: CheckedContinuation<DesiredState,Error>?
        t.fake.desiredStateHandler = { _ in try await withCheckedThrowingContinuation { continuation = $0; entered.fulfill() } }
        let pending = Task { await t.model.resolveLegacySubscriptionsAndInstall(asset:t.asset,product:.grok) }
        await fulfillment(of:[entered],timeout:2)
        await t.session.logout(); t.model.invalidateAccountScope()
        continuation?.resume(returning:try t.state.desired())
        await pending.value
        XCTAssertTrue(t.state.putBindings.isEmpty); XCTAssertFalse(t.model.canResolveLegacySubscriptions)
        XCTAssertEqual(t.model.phase,.idle)
    }

    func testCurrentNativeMembershipsArePreservedAndRemoteTargetDriftIsRejected() async throws {
        let t = try await setup(); defer { try? FileManager.default.removeItem(at:t.root) }
        let index = try XCTUnwrap(t.state.subscriptions.firstIndex { $0["bindingId"] as? String == t.intent.bindingID })
        t.state.subscriptions[index]["localInstanceIds"] = [t.intent.localInstanceID,t.state.otherInstance]
        var intent = t.intent
        try await t.model.prepareRelations(intent:&intent,context:t.context)
        XCTAssertTrue(t.fake.subscriptionRequests.isEmpty,"an existing selected membership must not replace other memberships")
        XCTAssertEqual(t.state.subscriptions[index]["localInstanceIds"] as? [String],[t.intent.localInstanceID,t.state.otherInstance])
        let bindingIndex = try XCTUnwrap(t.state.bindings.firstIndex { $0["id"] as? String == t.intent.bindingID })
        t.state.bindings[bindingIndex]["targets"] = [["product":"claude","surface":"user","nativeEntry":"native-skill-directory"]]
        do { try await t.model.prepareRelations(intent:&intent,context:t.context); XCTFail("changed target must be rejected") }
        catch { XCTAssertEqual(HubFailureMap.present(error).code,"CONFLICT") }
        XCTAssertTrue(t.fake.patchBindingRequests.isEmpty); XCTAssertTrue(t.fake.subscriptionRequests.isEmpty)
    }

    func testExistingNativeSharedSettingBlocksOneClickResolution() async throws {
        let t = try await setup(); defer { try? FileManager.default.removeItem(at:t.root) }
        let binding = try t.state.binding(id:"55555555-5555-4555-8555-555555555555",product:"codex",entry:"native-skill-directory")
        t.state.bindings.append(binding)
        t.state.subscriptions.append(t.state.subscription(id:"56565656-5656-4565-8565-565656565656",binding:binding["id"] as! String))
        try await t.model.reviewLegacySubscriptionConflict(intent:t.intent,context:t.context,logicalRoot:"agentsUserSkills")
        XCTAssertFalse(t.model.canResolveLegacySubscriptions)
        await t.model.resolveLegacySubscriptionsAndInstall(asset:t.asset,product:.grok)
        XCTAssertTrue(t.state.putBindings.isEmpty)
    }

    private func setup() async throws -> (model:InstallationModel,session:SessionModel,fake:FakeHub,state:LegacyConflictTestState,root:URL,intent:InstallationIntent,context:InstallationContext,asset:Asset) {
        let fake = FakeHub(); _ = try await makeModelTestApp(fake:fake)
        let credentials = try SessionCredentialConfiguration(serviceURL:URL(string:"https://legacy-conflict.invalid")!,store:InMemoryCredentialStore(),preferences:MemorySessionAccountPreferences())
        let session = SessionModel(credentials:credentials) { _ in fake }
        await session.signIn(displayName:"test",password:"test")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("legacy-subscriptions-\(UUID().uuidString)")
        let model = InstallationModel(session:session,stateDirectory:root.appendingPathComponent("state"),homeDirectory:root.appendingPathComponent("home"))
        let asset = try ModelTestFixtures.asset(id:ModelTestIDs.skillAsset,kind:"skill",head:ModelTestIDs.revision2)
        let state = try LegacyConflictTestState(asset:asset)
        let identity = ManagedInstallationIdentity(serviceURL:session.rememberedServiceURL!,accountID:session.accountID!,deviceID:state.device)
        let context = InstallationContext(api:fake,identity:identity,epoch:session.sessionEpoch,generation:model.operationGeneration)
        let intent = InstallationIntent(id:UUID().uuidString,service:identity.serviceURL,accountID:identity.accountID,deviceID:identity.deviceID,
            assetID:asset.id.raw,assetName:asset.title,slug:asset.slug,product:.grok,projectPath:nil,automaticUpdates:true,
            pinnedRevisionID:ModelTestIDs.revision2,projectID:nil,localInstanceID:state.device,deviceProjectID:nil,mappingGeneration:"0",
            profileID:UUID().uuidString,bindingID:state.currentBindingID,createKey:UUID().uuidString,installationID:nil,subscriptionUncertain:false,pendingReceipt:nil)
        try await model.workflowStore.save(intent)
        model.resolvedDeviceID = state.device
        fake.desiredStateHandler = { _ in try state.desired() }
        fake.assetResults[asset.id.raw] = .success(asset)
        fake.subscriptionIdentityHandler = { device,binding,request in try state.apply(device:device,binding:binding,request:request) }
        return (model,session,fake,state,root,intent,context,asset)
    }
}

@MainActor
private final class LegacyConflictTestState {
    let device = ModelTestIDs.device
    let otherInstance = "88888888-8888-4888-8888-888888888888"
    let currentBindingID = "99999999-9999-4999-8999-999999999999"
    let asset:Asset
    var bindings:[[String:Any]] = []
    var subscriptions:[[String:Any]] = []
    var putBindings:[String] = []
    var legacyIDs:[String] = []
    init(asset:Asset) throws {
        self.asset = asset
        for (index,product) in ["claude","codex","grok","antigravity"].enumerated() {
            let id = String(format:"%08d-1111-4111-8111-%012d",index+1,index+1)
            legacyIDs.append(id)
            bindings.append(try binding(id:id,product:product,entry:"skill"))
            var sub = subscription(id:String(format:"%08d-2222-4222-8222-%012d",index+1,index+1),binding:id)
            if index == 0 { sub["localInstanceIds"] = [device,otherInstance] }
            subscriptions.append(sub)
        }
        bindings.append(try binding(id:currentBindingID,product:"grok",entry:"native-skill-directory"))
        subscriptions.append(subscription(id:"77777777-7777-4777-8777-777777777777",binding:currentBindingID))
    }
    func binding(id:String,product:String,entry:String) throws -> [String:Any] {
        ["id":id,"assetId":asset.id.raw,"scope":"user","projectId":NSNull(),"targets":[["product":product,"surface":"user","nativeEntry":entry]],
         "revisionSelector":entry == "skill" ? ["kind":"pinned","revisionId":ModelTestIDs.revision1] : ["kind":"followLatest","revisionId":NSNull()],
         "enabled":true,"generation":"1","requiredSemantics":NSNull(),"createdAt":ModelTestFixtures.timestamp,"updatedAt":ModelTestFixtures.timestamp]
    }
    func subscription(id:String,binding:String) -> [String:Any] {
        ["id":id,"deviceId":device,"bindingId":binding,"localInstanceIds":[device],"enabled":true,"generation":"1","tombstonedAt":NSNull(),"updatedAt":ModelTestFixtures.timestamp]
    }
    func desired() throws -> DesiredState {
        try modelDecode(DesiredState.self,["deviceId":device,"cursor":"1","generatedAt":ModelTestFixtures.timestamp,
            "bindings":bindings,"subscriptions":subscriptions,"deviceProjects":[],"agentProfiles":[[
                "id":"66666666-6666-4666-8666-666666666666","deviceId":device,"product":"grok","surface":"cli","version":"unknown",
                "adapterVersion":"2026-11-22","generation":"1","support":"native","evidence":[],"runtimeVerified":false,
                "capabilitiesDigest":NSNull(),"createdAt":ModelTestFixtures.timestamp,"updatedAt":ModelTestFixtures.timestamp]],"artifacts":[]])
    }
    func apply(device:String,binding:String,request:SubscriptionBody) throws -> DeviceSubscription {
        guard device == self.device, let index = subscriptions.firstIndex(where: { $0["bindingId"] as? String == binding }) else { throw HubClientError.invalidRequest("wrong subscription") }
        XCTAssertEqual(subscriptions[index]["generation"] as? String,request.baseGeneration)
        XCTAssertFalse(request.tombstone)
        putBindings.append(binding)
        subscriptions[index]["localInstanceIds"] = request.localInstanceIds
        subscriptions[index]["enabled"] = request.enabled
        subscriptions[index]["generation"] = String((Int(request.baseGeneration) ?? 0)+1)
        return try modelDecode(DeviceSubscription.self,subscriptions[index])
    }
}
