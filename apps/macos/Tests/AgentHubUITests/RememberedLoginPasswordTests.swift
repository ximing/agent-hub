import Foundation
import Observation
import Security
import XCTest
@testable import AgentHubAppUI

@MainActor final class RememberedLoginPasswordTests: XCTestCase {
    private let serviceURL = URL(string: "https://password-test.invalid/api/")!

    func testSlowSecurityReadDoesNotBlockMainActorAndRevokedResultIsDiscarded() async throws {
        let security = FakeRememberedPasswordSecurity()
        security.blockRead = true
        let store = QueuedLoginPasswordStore(security: security)
        let authorization = LoginPasswordAuthorization()
        let request = Task { await store.read(serviceURL: serviceURL, displayName: "original", authorization: authorization) }
        await fulfillment(of: [security.entered], timeout: 2)
        // This executes on the main actor while fake Security is still blocked.
        authorization.invalidate()
        security.release.signal()
        let result = await request.value
        XCTAssertNil(result)
        XCTAssertFalse(security.wasMainThread)
    }

    func testEpochOrInputChangeInvalidatesQueuedSaveWithoutAffectingAnotherAccount() async throws {
        for changesEpoch in [true, false] {
            let security = FakeRememberedPasswordSecurity()
            security.blockRead = true
            let store = QueuedLoginPasswordStore(security: security)
            let first = Task { await store.read(serviceURL: serviceURL, displayName: "first", authorization: LoginPasswordAuthorization()) }
            await fulfillment(of: [security.entered], timeout: 2)
            let state = RememberedPasswordInput()
            let authorization = LoginPasswordAuthorization.trackingChanges { _ = state.epoch; _ = state.name }
            let queued = Task { await store.save(password: "fake-password", serviceURL: serviceURL, displayName: state.name, authorization: authorization) }
            if changesEpoch { state.epoch += 1 } else { state.name = "another-account" }
            security.release.signal()
            _ = await first.value
            await queued.value
            XCTAssertTrue(security.mutationAccounts.isEmpty)
        }
    }

    func testAsyncSaveKeepsExistingServiceAndCapturedAccountIdentity() async {
        let security = FakeRememberedPasswordSecurity()
        let store = QueuedLoginPasswordStore(security: security)
        await store.save(password: "fake-password", serviceURL: serviceURL, displayName: " original ", authorization: LoginPasswordAuthorization())
        XCTAssertEqual(security.mutationServices, ["com.ximing.agenthub.login-password", "com.ximing.agenthub.login-password"])
        XCTAssertEqual(security.mutationAccounts, ["https://password-test.invalid/api\noriginal", "https://password-test.invalid/api\noriginal"])
        XCTAssertFalse(security.wasMainThread)
    }

    func testRevocationDuringFailedUpdatePreventsFallbackAdd() async {
        let authorization = LoginPasswordAuthorization()
        let security = FakeRememberedPasswordSecurity()
        security.onUpdate = { authorization.invalidate() }
        let store = QueuedLoginPasswordStore(security: security)
        await store.save(password: "fake-password", serviceURL: serviceURL, displayName: "original", authorization: authorization)
        XCTAssertEqual(security.mutationAccounts.count, 1)
        XCTAssertEqual(security.addCount, 0)
    }
}

@Observable private final class RememberedPasswordInput {
    var epoch = 1
    var name = "original"
}

private final class FakeRememberedPasswordSecurity: LoginPasswordSecurity, @unchecked Sendable {
    private let lock = NSLock()
    let entered = XCTestExpectation(description: "fake Security entered")
    let release = DispatchSemaphore(value: 0)
    var blockRead = false
    var onUpdate: (@Sendable () -> Void)?
    private var accounts: [String] = []
    private var services: [String] = []
    private var mainThread = false
    private var adds = 0
    var mutationAccounts: [String] { lock.withLock { accounts } }
    var mutationServices: [String] { lock.withLock { services } }
    var wasMainThread: Bool { lock.withLock { mainThread } }
    var addCount: Int { lock.withLock { adds } }
    func copyMatching(_ query: [String: Any]) -> (OSStatus, Data?) {
        lock.withLock { mainThread = mainThread || Thread.isMainThread }
        if blockRead { entered.fulfill(); release.wait() }
        return (errSecSuccess, Data("fake-password".utf8))
    }
    func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus {
        record(query)
        onUpdate?()
        return errSecItemNotFound
    }
    func add(_ attributes: [String: Any]) -> OSStatus {
        record(attributes)
        lock.withLock { adds += 1 }
        return errSecSuccess
    }
    private func record(_ query: [String: Any]) {
        lock.withLock {
            mainThread = mainThread || Thread.isMainThread
            accounts.append(query[kSecAttrAccount as String] as? String ?? "")
            services.append(query[kSecAttrService as String] as? String ?? "")
        }
    }
}
