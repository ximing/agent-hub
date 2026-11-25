import AgentHubContract
import AgentHubCore
@testable import AgentHubUI
import Foundation
import XCTest

@MainActor
final class BindingManagementTests: XCTestCase {
    func testPagingUsesSnapshotAndPreservesRowsAfterPageFailure() async throws {
        let fake = FakeHub(); let app = try await makeModelTestApp(fake: fake)
        let first = try page([item()], next: "1", total: 2, snapshot: "999999999999999999")
        fake.bindingListHandler = { query in
            if query.cursor != nil { throw HubClientError.transport("offline") }
            return first
        }
        let model = app.bindingManagement
        model.search = "中文"; await model.refresh(assetID: ModelTestIDs.skillAsset)
        await model.loadMore()
        XCTAssertEqual(model.items.count, 1); XCTAssertEqual(model.total, 2); XCTAssertEqual(model.nextCursor, "1")
        XCTAssertEqual(fake.bindingListQueries.last?.snapshotCursor, "999999999999999999")
        XCTAssertEqual(fake.bindingListQueries.last?.assetId, ModelTestIDs.skillAsset)
        XCTAssertEqual(model.failure?.code, "TRANSPORT")
    }

    func testStalePaginationRestartsOnlyOneGetAndDoesNotMixPages() async throws {
        let fake = FakeHub(); let app = try await makeModelTestApp(fake: fake)
        var count = 0
        let initial = try page([item()], next: "1", total: 2)
        fake.bindingListHandler = { _ in
            count += 1
            if count == 1 { return initial }
            throw HubClientError.conflict(HubServerError(status: 409, code: "CONFLICT", message: "changed",
                details: .object(["reason": .string("BINDING_LIST_STALE")])))
        }
        let model = app.bindingManagement
        await model.refresh(); await model.loadMore()
        XCTAssertEqual(count, 3); XCTAssertTrue(model.items.isEmpty); XCTAssertEqual(model.failure?.code, "CONFLICT")
        XCTAssertNil(fake.bindingListQueries.last?.cursor)
    }

    func testOldSearchCannotPublishAfterRefresh() async throws {
        let fake = FakeHub(); let app = try await makeModelTestApp(fake: fake)
        let entered = expectation(description: "old read")
        var continuation: CheckedContinuation<BindingManagementPage, Error>?
        let empty = try page([])
        fake.bindingListHandler = { query in
            if query.q == "old" {
                return try await withCheckedThrowingContinuation { continuation = $0; entered.fulfill() }
            }
            return empty
        }
        let model = app.bindingManagement; model.search = "old"
        let old = Task { await model.refresh() }
        await fulfillment(of: [entered], timeout: 1)
        model.search = "new"; await model.refresh()
        continuation?.resume(returning: try page([item()]))
        await old.value
        XCTAssertTrue(model.items.isEmpty); XCTAssertNil(model.failure); XCTAssertFalse(model.isLoading)
    }

    func testLogoutClearsOverlayAndLateReadsCannotRestoreIt() async throws {
        let fake = FakeHub(); let app = try await makeModelTestApp(fake: fake)
        let entered = expectation(description: "read")
        var continuation: CheckedContinuation<BindingManagementPage, Error>?
        fake.bindingListHandler = { _ in try await withCheckedThrowingContinuation { continuation = $0; entered.fulfill() } }
        let oldModel = app.bindingManagement
        let task = Task { await oldModel.refresh() }
        await fulfillment(of: [entered], timeout: 1)
        await app.session.logout()
        continuation?.resume(returning: try page([item()]))
        await task.value
        XCTAssertTrue(app.bindingManagement.items.isEmpty); XCTAssertTrue(oldModel.items.isEmpty)
    }

    func testOnlyRoute404IndicatesOldServer() async throws {
        let fake = FakeHub(); let app = try await makeModelTestApp(fake: fake)
        let model = app.bindingManagement
        for (status, message, needsUpgrade) in [(404,"Route not found.",true),(404,"Device not found.",false),(401,"Unauthorized",false),(500,"Internal",false)] {
            fake.bindingListHandler = { _ in throw HubClientError.http(HubServerError(status: status, code: "NOT_FOUND", message: message, details: nil)) }
            await model.refresh(); XCTAssertEqual(model.serverNeedsUpgrade, needsUpgrade)
        }
    }

    func testTargetRemovalPreservesOtherProductsAndNativeEntries() async throws {
        let fake = FakeHub(); let app = try await makeModelTestApp(fake: fake)
        let row = try item(targets: [["product":"claude","surface":"user","nativeEntry":"skill"],["product":"codex","surface":"project","nativeEntry":"native-slot"]])
        let empty = try page([]); fake.bindingListHandler = { _ in empty }
        fake.patchBindingResult = .success(try ModelTestFixtures.binding(generation: "2"))
        await app.bindingManagement.removeTarget(row, index: 0)
        XCTAssertEqual(fake.patchBindingRequests.first?.baseGeneration, "1")
        XCTAssertEqual(fake.patchBindingRequests.first?.targets, [BindingTargetBody(product: "codex", surface: "project", nativeEntry: "native-slot")])
    }

    func testUnknownTargetsCanOnlyBeDisabledAndDeletedWithoutReencodingTargets() async throws {
        let fake = FakeHub(); let app = try await makeModelTestApp(fake: fake)
        let row = try item(targets: [["product":"future-agent","surface":"user","nativeEntry":"preserve-me"]])
        fake.patchBindingResult = .success(try ModelTestFixtures.binding(generation: "2", enabled: false))
        let empty = try page([]); fake.bindingListHandler = { _ in empty }
        XCTAssertFalse(BindingManagementModel.canEditTargets(row))
        await app.bindingManagement.removeTarget(row, index: 0)
        await app.bindingManagement.setRevision(row, pinnedRevisionID: ModelTestIDs.revision1)
        XCTAssertTrue(fake.patchBindingRequests.isEmpty)
        await app.bindingManagement.setEnabled(row, enabled: false)
        XCTAssertEqual(fake.patchBindingRequests.count, 1); XCTAssertNil(fake.patchBindingRequests.first?.targets)
        XCTAssertEqual(fake.patchBindingRequests.first?.enabled, false)
    }

    func testConditionalDeleteChecksCurrentGenerationAndDoesNotRetryMutations() async throws {
        let fake = FakeHub(); let app = try await makeModelTestApp(fake: fake)
        let row = try item(); let deleted = try page([item(tombstone: true)])
        fake.bindingResult = .success(row.binding)
        fake.deleteBindingResult = .failure(URLError(.timedOut))
        fake.bindingListHandler = { _ in deleted }
        await app.bindingManagement.remove(row)
        XCTAssertEqual(fake.conditionalDeleteGenerations, ["1"])
        XCTAssertNil(app.bindingManagement.failure)
        XCTAssertTrue(app.bindingManagement.status.contains("确认"))
    }

    private func item(targets: [[String:String]]? = nil, tombstone: Bool = false) throws -> BindingManagementItem {
        let binding = try ModelTestFixtures.binding(generation: "1")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(binding)) as? [String:Any])
        if let targets { object["targets"] = targets }
        return try modelDecode(BindingManagementItem.self, [
            "binding": object, "tombstonedAt": tombstone ? ModelTestFixtures.timestamp : NSNull(),
            "resolvedRevisionId": NSNull(), "asset": NSNull(), "subscription": NSNull(),
        ])
    }
    private func page(_ items: [BindingManagementItem], next: String? = nil, total: Int? = nil,
                      snapshot: String = "1") throws -> BindingManagementPage {
        let values = try items.map { item -> [String:Any] in
            let binding = try JSONSerialization.jsonObject(with: JSONEncoder().encode(item.binding))
            return ["binding":binding,"tombstonedAt":item.tombstonedAt?.raw ?? NSNull(),
                    "resolvedRevisionId":NSNull(),"asset":NSNull(),"subscription":NSNull()]
        }
        return try modelDecode(BindingManagementPage.self, ["items":values,"nextCursor":next ?? NSNull(),
            "total":total ?? items.count,"deviceId":NSNull(),"snapshotCursor":snapshot])
    }
}
