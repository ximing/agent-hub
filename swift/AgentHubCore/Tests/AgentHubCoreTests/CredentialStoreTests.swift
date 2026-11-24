import Foundation
import Security
import XCTest
@testable import AgentHubCore

final class CredentialStoreTests: XCTestCase, @unchecked Sendable {
    private func key(_ url: String = "https://example.invalid/api", _ id: String = "account-a") throws -> CredentialKey {
        try CredentialKey(serviceURL: XCTUnwrap(URL(string: url)), accountID: id)
    }

    func testNormalizationPreservesServiceBasePathAndStableAccount() throws {
        XCTAssertEqual(try key("HTTPS://EXAMPLE.invalid:443/api/"), try key())
        XCTAssertEqual(try key("http://EXAMPLE.invalid:80/"), try key("http://example.invalid"))
        XCTAssertNotEqual(try key(), try key("https://example.invalid/API"))
        XCTAssertNotEqual(try key(), try key("https://example.invalid/api/v2"))
        XCTAssertNotEqual(try key(), try key("https://example.invalid/api", "account-b"))
        for url in ["https://u:p@example.invalid", "https://example.invalid?", "https://example.invalid#", "file:///tmp/a"] {
            XCTAssertThrowsError(try key(url))
        }
    }

    func testMemoryCASAndMonotonicEpoch() async throws {
        let key = try key()
        let store = InMemoryCredentialStore()
        await store.activateEpoch(2)
        await store.activateEpoch(1)
        let first = StoredCredential(token: "test-first")
        let newer = StoredCredential(token: "test-newer")
        let stale = await store.save(first, for: key, epoch: 1, expectedVersion: .absent)
        XCTAssertEqual(stale, .superseded)
        let saved = await store.save(first, for: key, epoch: 2, expectedVersion: .absent)
        XCTAssertEqual(saved, .applied)
        let overwritten = await store.save(newer, for: key, epoch: 2, expectedVersion: .absent)
        XCTAssertEqual(overwritten, .superseded)
        let updated = await store.save(newer, for: key, epoch: 2, expectedVersion: .equals(first.credentialVersion))
        XCTAssertEqual(updated, .applied)
        let removed = await store.remove(key, epoch: 2, expectedVersion: .equals(first.credentialVersion))
        XCTAssertEqual(removed, .superseded)
        let read = await store.read(key)
        XCTAssertEqual(read, newer)
    }

    func testSecurityAttributesNamespacesAndOffMainActor() async throws {
        let api = FakeCredentialSecurity()
        let debug = KeychainCredentialStore(namespace: "com.ximing.agenthub.dev", security: api)
        let release = KeychainCredentialStore(namespace: "com.ximing.agenthub", security: api)
        let key = try key()
        await debug.activateEpoch(1)
        let item = StoredCredential(token: "test-only")
        let saved = try await debug.save(item, for: key, epoch: 1, expectedVersion: .absent)
        XCTAssertEqual(saved, .applied)
        let value = try await debug.read(key)
        XCTAssertEqual(value, item)
        let isolated = try await release.read(key)
        XCTAssertNil(isolated)
        let attributes = try XCTUnwrap(api.lastAdd)
        XCTAssertEqual(attributes[kSecAttrService as String] as? String, "com.ximing.agenthub.dev.gui.pat.https://example.invalid/api")
        XCTAssertEqual(attributes[kSecAttrAccount as String] as? String, "account-a")
        XCTAssertNil(attributes[kSecAttrAccessGroup as String])
        XCTAssertEqual(attributes[kSecAttrSynchronizable as String] as? Bool, false)
        XCTAssertEqual(attributes[kSecUseDataProtectionKeychain as String] as? Bool, true)
        XCTAssertEqual(attributes[kSecAttrAccessible as String] as? String, kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
        XCTAssertFalse(api.wasMainThread)
        for other in [try self.key("https://example.invalid/other"), try self.key("https://example.invalid/api", "b")] {
            let read = try await debug.read(other)
            XCTAssertNil(read)
        }
    }

    func testSecurityConcurrentCompareMutateHasSingleWinnerAndLateDeleteCannotRemoveNewVersion() async throws {
        let api = FakeCredentialSecurity()
        let store = KeychainCredentialStore(namespace: "unit.random-not-system", security: api)
        let key = try key()
        await store.activateEpoch(1)
        async let a = store.save(StoredCredential(token: "a"), for: key, epoch: 1, expectedVersion: .absent)
        async let b = store.save(StoredCredential(token: "b"), for: key, epoch: 1, expectedVersion: .absent)
        let results = try await [a, b]
        XCTAssertEqual(results.filter { $0 == .applied }.count, 1)
        let oldRead = try await store.read(key)
        let old = try XCTUnwrap(oldRead)
        await store.activateEpoch(3)
        await store.activateEpoch(2)
        let new = StoredCredential(token: "new")
        let saved = try await store.save(new, for: key, epoch: 3, expectedVersion: .equals(old.credentialVersion))
        XCTAssertEqual(saved, .applied)
        let staleEpoch = try await store.remove(key, epoch: 2, expectedVersion: .equals(new.credentialVersion))
        XCTAssertEqual(staleEpoch, .superseded)
        let staleVersion = try await store.remove(key, epoch: 3, expectedVersion: .equals(old.credentialVersion))
        XCTAssertEqual(staleVersion, .superseded)
        let read = try await store.read(key)
        XCTAssertEqual(read, new)
        XCTAssertEqual(api.deleteCalls, 0)
        XCTAssertEqual(api.events, ["read", "add", "read", "read", "read", "update", "read", "read"])
    }

    func testSecurityLockedDeniedAndCorruptionAreDistinct() async throws {
        let api = FakeCredentialSecurity()
        let store = KeychainCredentialStore(namespace: "fake", security: api)
        let key = try key()
        for (status, expected) in [(errSecInteractionNotAllowed, CredentialStoreError.locked), (errSecAuthFailed, .denied)] {
            api.readStatus = status
            do { _ = try await store.read(key); XCTFail("expected failure") }
            catch { XCTAssertEqual(error as? CredentialStoreError, expected) }
        }
        api.readStatus = errSecSuccess
        do { _ = try await store.read(key); XCTFail("expected corrupt item") }
        catch { XCTAssertEqual(error as? CredentialStoreError, .corruptItem) }
        XCTAssertEqual(api.deleteCalls, 0)
    }

    func testSaveFailureRetainsPreviousItemAndUsesUpdateWithoutDelete() async throws {
        let api = FakeCredentialSecurity()
        let store = KeychainCredentialStore(namespace: "fake", security: api)
        let key = try key()
        let old = StoredCredential(token: "old")
        await store.activateEpoch(1)
        _ = try await store.save(old, for: key, epoch: 1, expectedVersion: .absent)
        api.updateStatus = errSecAuthFailed
        do {
            _ = try await store.save(StoredCredential(token: "new"), for: key, epoch: 1, expectedVersion: .equals(old.credentialVersion))
            XCTFail("expected denied")
        } catch { XCTAssertEqual(error as? CredentialStoreError, .denied) }
        let read = try await store.read(key)
        XCTAssertEqual(read, old)
        XCTAssertEqual(api.deleteCalls, 0)
    }
}

/// Entire fake database is local; no SystemKeychainItemAPI is invoked by tests.
private final class FakeCredentialSecurity: KeychainItemAPI, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    private var _lastAdd: [String: Any]?
    private var _events: [String] = []
    private var _wasMainThread = false
    private var _readStatus: OSStatus?
    private var _updateStatus = errSecSuccess
    var lastAdd: [String: Any]? { lock.withLock { _lastAdd } }
    var events: [String] { lock.withLock { _events } }
    var wasMainThread: Bool { lock.withLock { _wasMainThread } }
    var deleteCalls: Int { events.filter { $0 == "delete" }.count }
    var readStatus: OSStatus? { get { lock.withLock { _readStatus } } set { lock.withLock { _readStatus = newValue } } }
    var updateStatus: OSStatus { get { lock.withLock { _updateStatus } } set { lock.withLock { _updateStatus = newValue } } }
    private func id(_ query: [String: Any]) -> String { "\(query[kSecAttrService as String]!)|\(query[kSecAttrAccount as String]!)" }
    private func record(_ event: String) { _events.append(event); _wasMainThread = _wasMainThread || Thread.isMainThread }
    func copyMatching(_ query: [String: Any]) -> (OSStatus, Data?) {
        lock.withLock {
            record("read")
            if let _readStatus { return (_readStatus, nil) }
            return items[id(query)].map { (errSecSuccess, $0) } ?? (errSecItemNotFound, nil)
        }
    }
    func add(_ attributes: [String: Any]) -> OSStatus {
        lock.withLock {
            record("add"); _lastAdd = attributes
            guard items[id(attributes)] == nil else { return errSecDuplicateItem }
            items[id(attributes)] = attributes[kSecValueData as String] as? Data
            return errSecSuccess
        }
    }
    func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus {
        lock.withLock {
            record("update")
            guard _updateStatus == errSecSuccess else { return _updateStatus }
            items[id(query)] = attributes[kSecValueData as String] as? Data
            return errSecSuccess
        }
    }
    func delete(_ query: [String: Any]) -> OSStatus {
        lock.withLock { record("delete"); items[id(query)] = nil; return errSecSuccess }
    }
}
