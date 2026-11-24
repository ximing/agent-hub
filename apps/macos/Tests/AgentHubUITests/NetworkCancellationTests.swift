import AgentHubContract
import AgentHubCore
import AgentHubUI
import Foundation
import XCTest

@MainActor
final class NetworkCancellationTests: XCTestCase {
    func testCancellationMappingSuppressesReadPresentationButKeepsMutationUncertain() {
        for error: any Error in [CancellationError(), URLError(.cancelled)] {
            XCTAssertTrue(HubFailureMap.isCancellation(error))
            XCTAssertNil(HubFailureMap.presentRead(error))
            let mutation = HubFailureMap.present(error)
            XCTAssertEqual(mutation.code, "CANCELLED")
            XCTAssertTrue(mutation.message.contains("写入结果需另行确认"))
            XCTAssertFalse(mutation.message.contains("回滚"))
        }
        XCTAssertNotNil(HubFailureMap.presentRead(URLError(.timedOut)))
        XCTAssertEqual(HubFailureMap.present(HTTPTransportError.deadlineExceeded).code, "TRANSPORT")
    }

    func testAssetAndRevisionReadCancellationDoesNotPresentOrRecordFailure() async throws {
        for error: any Error in [CancellationError(), URLError(.cancelled)] {
            let (session, fake) = try await signedInSession()
            let activity = ActivityModel(session: session)
            let browser = AssetBrowserModel(session: session, activity: activity)
            fake.listError = error
            await browser.load()
            XCTAssertEqual(browser.phase, .idle)
            XCTAssertNil(browser.failure)
            XCTAssertTrue(activity.events.isEmpty)

            let revisions = RevisionListModel(session: session, activity: activity)
            fake.revisionListError = error
            revisions.open(assetID: "22222222-2222-4222-8222-222222222222")
            await revisions.load()
            XCTAssertEqual(revisions.phase, .idle)
            XCTAssertNil(revisions.failure)
            XCTAssertTrue(activity.events.isEmpty)
        }
    }

    func testBindingReadCancellationIsSilentAndMutationRemainsExplicit() async throws {
        let (session, fake) = try await signedInSession()
        let activity = ActivityModel(session: session)
        let binding = BindingModel(session: session, activity: activity)
        fake.bindingResult = .failure(URLError(.cancelled))
        let result = await binding.refreshBinding(id: "11111111-1111-4111-8111-111111111111")
        XCTAssertNil(result)
        XCTAssertNil(binding.failure)
        XCTAssertTrue(activity.events.isEmpty)
        let browser = AssetBrowserModel(session: session)
        fake.updateAssetResult = .failure(CancellationError())
        let updated = await browser.setFavorite(assetID: "22222222-2222-4222-8222-222222222222", favorite: true)
        XCTAssertFalse(updated)
        XCTAssertEqual(browser.failure?.code, "CANCELLED")
    }

    private func signedInSession() async throws -> (SessionModel, FakeHub) {
        let fake = FakeHub()
        fake.loginResult = .success(LoginResponse(token: "session"))
        fake.issueResult = .success(try JSONDecoder().decode(IssueAccessTokenResponse.self, from: Data(#"{"accessToken":{"id":"12121212-1212-4121-8121-121212121212","userId":"11111111-1111-4111-8111-111111111111","deviceId":null,"preview":"test","createdAt":"2026-11-22T12:00:00.000Z","revokedAt":null},"token":"ah_pat_network_test_0123456789"}"#.utf8)))
        fake.meResult = .success(try JSONDecoder().decode(Me.self, from: Data(#"{"account":{"id":"11111111-1111-4111-8111-111111111111","displayName":"test","createdAt":"2026-11-22T12:00:00.000Z"},"devices":[]}"#.utf8)))
        let session = SessionModel { _ in fake }
        await session.signIn(displayName: "test", password: "test")
        XCTAssertTrue(session.authenticated)
        return (session, fake)
    }
}
