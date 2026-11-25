import AgentHubContract
import Foundation
import XCTest
@testable import AgentHubCore

final class LegacySkillSubscriptionConflictTests: XCTestCase {
    private typealias Logic = LegacySkillSubscriptionConflict
    private let timestamp = "2026-11-25T00:00:00Z"
    private func id(_ number: Int) -> String { String(format: "00000000-0000-4000-8000-%012d", number) }
    private var context: Logic.Context {
        .init(deviceID: id(1), localInstanceID: id(1), assetID: id(2),
            scope: "user", projectID: nil, logicalRoot: "agentsUserSkills")
    }
    private func projectContext() -> Logic.Context {
        .init(deviceID: id(1), localInstanceID: id(20), assetID: id(2),
            scope: "project", projectID: id(21), logicalRoot: "agentsProjectSkills")
    }

    func testOnlyExactLegacyAssetIsOfferedAndCurrentBindingIsPreserved() throws {
        let current = binding(3, products: ["grok"], entry: "native-skill-directory")
        let old = binding(4, products: ["claude", "codex", "grok", "antigravity"])
        let context = Logic.Context(deviceID: id(1), localInstanceID: id(1), assetID: id(2), currentBindingID: id(3),
            scope: "user", projectID: nil, logicalRoot: "agentsUserSkills")
        let desired = try state(bindings: [current, old], subscriptions: [subscription(30, binding: 3), subscription(31, binding: 4)])
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let before = try encoder.encode(desired)
        let review = try Logic.review(desired: desired, context: context)
        XCTAssertTrue(review.canUnsubscribe)
        XCTAssertEqual(review.candidates.map(\.bindingID), [id(4)])
        XCTAssertEqual(review.candidates[0].products, ["antigravity", "claude", "codex", "grok"])
        XCTAssertEqual(review.candidates[0].revision.kind.raw, "pinned")
        XCTAssertEqual(try Logic.mutations(review: review, desired: desired).map(\.bindingID), [id(4)])
        XCTAssertEqual(before, try encoder.encode(desired), "pure review never changes source distribution state")
    }

    func testRemovingOnlySelectedMembershipKeepsOtherInstancesEnabled() throws {
        let desired = try state(bindings: [binding(4)], subscriptions: [subscription(31, binding: 4, instances: [1, 50, 51])])
        let review = try Logic.review(desired: desired, context: context)
        let mutation = try XCTUnwrap(Logic.mutations(review: review, desired: desired).first)
        XCTAssertEqual(mutation.deviceID, id(1)); XCTAssertEqual(mutation.subscriptionID, id(31))
        XCTAssertEqual(mutation.request.baseGeneration, "1")
        XCTAssertEqual(mutation.request.localInstanceIds, [id(50), id(51)])
        XCTAssertTrue(mutation.request.enabled); XCTAssertFalse(mutation.request.tombstone)
        let sole = try state(bindings: [binding(4)], subscriptions: [subscription(31, binding: 4)])
        let soleReview = try Logic.review(desired: sole, context: context)
        let request = try XCTUnwrap(Logic.mutations(review: soleReview, desired: sole).first?.request)
        XCTAssertEqual(request.localInstanceIds, []); XCTAssertFalse(request.enabled); XCTAssertFalse(request.tombstone)
    }

    func testDifferentDeviceProjectAssetAndDisabledEntriesAreUntouched() throws {
        let desired = try state(bindings: [binding(4), binding(5, asset: 9), binding(6, scope: "project", project: 21), binding(7, enabled: false)],
            subscriptions: [subscription(31, binding: 4, device: 8), subscription(32, binding: 5),
                subscription(33, binding: 6), subscription(34, binding: 7), subscription(35, binding: 4, enabled: false)])
        let review = try Logic.review(desired: desired, context: context)
        XCTAssertTrue(review.candidates.isEmpty); XCTAssertTrue(review.blockers.isEmpty); XCTAssertFalse(review.canUnsubscribe)
    }

    func testProjectScopeRequiresExactCurrentMappingAndDoesNotTouchOtherProjects() throws {
        let desired = try state(bindings: [binding(4, scope: "project", project: 21), binding(5, scope: "project", project: 22), binding(6)],
            subscriptions: [subscription(31, binding: 4, instances: [20, 23]), subscription(32, binding: 5, instances: [20]), subscription(33, binding: 6, instances: [20])],
            mappings: [mapping()])
        let review = try Logic.review(desired: desired, context: projectContext())
        XCTAssertEqual(review.candidates.map(\.bindingID), [id(4)])
        XCTAssertEqual(try Logic.mutations(review: review, desired: desired).first?.request.localInstanceIds, [id(23)])
        let changedMapping = try state(bindings: [binding(4, scope: "project", project: 21)],
            subscriptions: [subscription(31, binding: 4, instances: [20])], mappings: [mapping(generation: "2")])
        XCTAssertThrowsError(try Logic.mutations(review: review, desired: changedMapping))
    }

    func testUnknownAndMixedTargetsCannotBeAutomaticallyUnsubscribed() throws {
        let variants: [[String: Any]] = [
            binding(4, products: ["future-agent"]), binding(4, scope: "future-scope"),
            binding(4, entry: "future-entry"), binding(4, targetSurface: "future-surface"),
            binding(4, selector: "future-selector"), binding(4, invocation: "future-invocation"),
            binding(4, extraTargets: [["product":"claude", "surface":"user", "nativeEntry":"native-skill-directory"]])
        ]
        for value in variants {
            let desired = try state(bindings: [value], subscriptions: [subscription(31, binding: 4)])
            let review = try Logic.review(desired: desired, context: context)
            XCTAssertFalse(review.canUnsubscribe); XCTAssertTrue(review.candidates.isEmpty); XCTAssertEqual(review.blockers.count, 1)
            XCTAssertThrowsError(try Logic.mutations(review: review, desired: desired))
        }
    }

    func testKnownNativeSharedTargetsBlockButIndependentNativeRootsDoNot() throws {
        for product in ["codex", "grok"] {
            let desired = try state(bindings: [binding(4), binding(5, products: [product], entry: "native-skill-directory")],
                subscriptions: [subscription(31, binding: 4), subscription(32, binding: 5)])
            let review = try Logic.review(desired: desired, context: context)
            XCTAssertFalse(review.canUnsubscribe); XCTAssertEqual(review.blockers.first?.reason, .nativeSharedTarget)
        }
        let independent = try state(bindings: [binding(4), binding(5, products: ["claude", "antigravity"], entry: "native-skill-directory")],
            subscriptions: [subscription(31, binding: 4), subscription(32, binding: 5)])
        XCTAssertTrue(try Logic.review(desired: independent, context: context).canUnsubscribe)
        let agyProject = try state(bindings: [binding(4, products: ["antigravity"], entry: "native-skill-directory", scope: "project", project: 21)],
            subscriptions: [subscription(31, binding: 4, instances: [20])], mappings: [mapping()])
        XCTAssertEqual(try Logic.review(desired: agyProject, context: projectContext()).blockers.first?.reason, .nativeSharedTarget)
    }

    func testSameNameOtherAssetIsABlockerAndNeverADeletionCandidate() throws {
        let named = Logic.Context(deviceID: id(1), localInstanceID: id(1), assetID: id(2),
            scope: "user", projectID: nil, logicalRoot: "agentsUserSkills", assetSlug: "review")
        let desired = try state(bindings: [binding(4), binding(5, asset: 9)],
            subscriptions: [subscription(31, binding: 4), subscription(32, binding: 5)])
        let colliding = try Logic.review(desired: desired, context: named, assets: [asset(2), asset(9)])
        XCTAssertEqual(colliding.candidates.map(\.bindingID), [id(4)])
        XCTAssertEqual(colliding.blockers.first?.reason, .differentAssetSameSlug)
        XCTAssertFalse(colliding.canUnsubscribe)
        let missing = try Logic.review(desired: desired, context: named, assets: [asset(2)])
        XCTAssertEqual(missing.blockers.first?.reason, .missingAssetMetadata)
        let unrelated = try Logic.review(desired: desired, context: named, assets: [asset(2), asset(9, slug: "different")])
        XCTAssertTrue(unrelated.canUnsubscribe)
        XCTAssertEqual(try Logic.mutations(review: unrelated, desired: desired, assets: [asset(2), asset(9, slug: "different")]).map(\.bindingID), [id(4)])
        let command = try Logic.review(desired: desired, context: named, assets: [asset(2), asset(9, kind: "command")])
        XCTAssertTrue(command.canUnsubscribe)
    }

    func testBindingSubscriptionGenerationAndMembershipDriftRejectWithoutRebasing() throws {
        let original = try state(bindings: [binding(4)], subscriptions: [subscription(31, binding: 4)])
        let review = try Logic.review(desired: original, context: context)
        let changes = [
            try state(bindings: [binding(4, generation: "2")], subscriptions: [subscription(31, binding: 4)]),
            try state(bindings: [binding(4)], subscriptions: [subscription(31, binding: 4, generation: "2")]),
            try state(bindings: [binding(4)], subscriptions: [subscription(31, binding: 4, instances: [1, 50])]),
            try state(bindings: [binding(4, asset: 9)], subscriptions: [subscription(31, binding: 4)])
        ]
        for change in changes {
            XCTAssertThrowsError(try Logic.mutations(review: review, desired: change)) { XCTAssertEqual($0 as? Logic.ReviewError, .changedSinceReview) }
        }
    }

    func testPartiallyRemovedSubscriptionsAreSkippedAndNeverReactivated() throws {
        let original = try state(bindings: [binding(4), binding(5)], subscriptions: [subscription(31, binding: 4), subscription(32, binding: 5)])
        let review = try Logic.review(desired: original, context: context)
        let completedStates: [[String: Any]?] = [nil,
            subscription(31, binding: 4, enabled: false, generation: "2"),
            subscription(31, binding: 4, enabled: false, generation: "2", tombstone: true),
            subscription(31, binding: 4, instances: [50], generation: "2")]
        for completed in completedStates {
            let remaining = [completed, subscription(32, binding: 5)].compactMap { $0 }
            let fresh = try state(bindings: [binding(4), binding(5)], subscriptions: remaining)
            let mutations = try Logic.mutations(review: review, desired: fresh)
            XCTAssertEqual(mutations.map(\.bindingID), [id(5)])
            XCTAssertFalse(mutations[0].request.enabled)
        }
        let none = try state(bindings: [], subscriptions: [])
        XCTAssertTrue(try Logic.mutations(review: review, desired: none).isEmpty)
    }

    func testNewConflictAfterConfirmationMustBeReviewedAndUnrelatedCursorDoesNotMatter() throws {
        let original = try state(bindings: [binding(4)], subscriptions: [subscription(31, binding: 4)])
        let review = try Logic.review(desired: original, context: context)
        let added = try state(bindings: [binding(4), binding(5)], subscriptions: [subscription(31, binding: 4), subscription(32, binding: 5)])
        XCTAssertThrowsError(try Logic.mutations(review: review, desired: added)) { XCTAssertEqual($0 as? Logic.ReviewError, .changedSinceReview) }
        let unrelated = try state(bindings: [binding(4), binding(5, asset: 9)], subscriptions: [subscription(31, binding: 4), subscription(32, binding: 5)], cursor: "42")
        XCTAssertEqual(try Logic.review(desired: unrelated, context: context).fingerprint, review.fingerprint)
        XCTAssertEqual(try Logic.mutations(review: review, desired: unrelated).count, 1)
    }

    func testWrongDeviceUnsupportedRootMissingMappingAndDuplicateStateFailClosed() throws {
        let desired = try state(bindings: [binding(4)], subscriptions: [subscription(31, binding: 4)])
        let bad = [
            Logic.Context(deviceID:id(8),localInstanceID:id(1),assetID:id(2),scope:"user",projectID:nil,logicalRoot:"agentsUserSkills"),
            Logic.Context(deviceID:id(1),localInstanceID:id(1),assetID:id(2),scope:"user",projectID:nil,logicalRoot:"claudeUserSkills"), projectContext()
        ]
        for context in bad { XCTAssertThrowsError(try Logic.review(desired:desired,context:context)) }
        let duplicate = try state(bindings:[binding(4),binding(4)],subscriptions:[subscription(31,binding:4)])
        XCTAssertThrowsError(try Logic.review(desired:duplicate,context:context)) { XCTAssertEqual($0 as? Logic.ReviewError,.ambiguousState) }
    }

    func testCurrentNativeBindingAndSubscriptionAreFrozenBeforeRemovingLegacySettings() throws {
        let selected = Logic.Context(deviceID:id(1),localInstanceID:id(1),assetID:id(2),currentBindingID:id(3),
            scope:"user",projectID:nil,logicalRoot:"agentsUserSkills")
        let native = binding(3,products:["grok"],entry:"native-skill-directory")
        let original = try state(bindings:[native,binding(4)],subscriptions:[subscription(30,binding:3),subscription(31,binding:4)])
        let review = try Logic.review(desired:original,context:selected)
        let changedBinding = try state(bindings:[binding(3,products:["grok"],entry:"native-skill-directory",generation:"2"),binding(4)],
            subscriptions:[subscription(30,binding:3),subscription(31,binding:4)])
        let changedSubscription = try state(bindings:[native,binding(4)],
            subscriptions:[subscription(30,binding:3,generation:"2"),subscription(31,binding:4)])
        for changed in [changedBinding,changedSubscription] {
            XCTAssertThrowsError(try Logic.mutations(review:review,desired:changed)) { XCTAssertEqual($0 as? Logic.ReviewError,.changedSinceReview) }
        }
        let foreign = try state(bindings:[binding(3,asset:9,products:["grok"],entry:"native-skill-directory"),binding(4)],
            subscriptions:[subscription(30,binding:3),subscription(31,binding:4)])
        XCTAssertThrowsError(try Logic.review(desired:foreign,context:selected))
    }

    private func state(bindings: [[String: Any]], subscriptions: [[String: Any]], mappings: [[String: Any]] = [], cursor: String = "0") throws -> DesiredState {
        try decode(["deviceId":id(1),"cursor":cursor,"generatedAt":timestamp,"bindings":bindings,
            "subscriptions":subscriptions,"deviceProjects":mappings,"agentProfiles":[],"artifacts":[]])
    }
    private func binding(_ number: Int, asset: Int = 2, products: [String] = ["claude"], entry: String = "skill",
        scope: String = "user", project: Int? = nil, enabled: Bool = true, generation: String = "1",
        targetSurface: String? = nil, selector: String = "pinned", invocation: String? = nil,
        extraTargets: [[String: String]] = []) -> [String: Any] {
        ["id":id(number),"assetId":id(asset),"scope":scope,"projectId":project.map(id) as Any? ?? NSNull(),
            "targets":products.map { ["product":$0,"surface":targetSurface ?? scope,"nativeEntry":entry] } + extraTargets,
            "revisionSelector":["kind":selector,"revisionId":id(90)],"enabled":enabled,"generation":generation,
            "requiredSemantics":invocation.map { ["invocation":$0,"toolAuthorization":false,"subAgent":false,"dynamicPreprocess":false] as [String:Any] } as Any? ?? NSNull(),
            "createdAt":timestamp,"updatedAt":timestamp]
    }
    private func subscription(_ number: Int, binding: Int, device: Int = 1, instances: [Int] = [1],
        enabled: Bool = true, generation: String = "1", tombstone: Bool = false) -> [String: Any] {
        ["id":id(number),"bindingId":id(binding),"deviceId":id(device),"localInstanceIds":instances.map(id),
            "enabled":enabled,"generation":generation,"tombstonedAt":tombstone ? timestamp as Any : NSNull(),"updatedAt":timestamp]
    }
    private func mapping(generation: String = "1") -> [String: Any] {
        ["id":id(24),"deviceId":id(1),"projectId":id(21),"localInstanceId":id(20),"generation":generation,"createdAt":timestamp,"updatedAt":timestamp]
    }
    private func asset(_ number: Int, slug: String = "review", kind: String = "skill") throws -> Asset {
        try decode(["id":id(number),"kind":kind,"slug":slug,"title":"Review","description":NSNull(),"tags":[],"favorite":false,
            "headRevisionId":id(90),"source":NSNull(),"createdAt":timestamp,"updatedAt":timestamp])
    }
    private func decode<T: Decodable>(_ value: [String: Any]) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject:value))
    }
}
