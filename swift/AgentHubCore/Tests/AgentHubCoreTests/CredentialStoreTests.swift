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
        XCTAssertNil(attributes[kSecAttrSynchronizable as String])
        XCTAssertEqual(attributes[kSecUseDataProtectionKeychain as String] as? Bool, false)
        XCTAssertNil(attributes[kSecAttrAccessible as String])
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
        for (status, expected) in [(errSecInteractionNotAllowed, CredentialFailureCategory.interactionNotAllowed), (errSecAuthFailed, .authenticationFailed), (errSecUserCanceled, .userCanceled), (errSecNotAvailable, .notAvailable), (errSecMissingEntitlement, .missingEntitlement)] {
            api.readStatus = status
            do { _ = try await store.read(key); XCTFail("expected failure") }
            catch {
                XCTAssertEqual(error as? CredentialStoreError, .system(CredentialFailureDetail(backend: .fileBased, operation: .read, category: expected, osStatus: status)))
            }
        }
        api.readStatus = errSecSuccess
        do { _ = try await store.read(key); XCTFail("expected corrupt item") }
        catch { XCTAssertEqual(error as? CredentialStoreError, .system(CredentialFailureDetail(backend: .fileBased, operation: .read, category: .corruptItem))) }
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
        } catch { XCTAssertEqual(error as? CredentialStoreError, .system(CredentialFailureDetail(backend: .fileBased, operation: .update, category: .authenticationFailed, osStatus: errSecAuthFailed))) }
        let read = try await store.read(key)
        XCTAssertEqual(read, old)
        XCTAssertEqual(api.deleteCalls, 0)
    }
    func testDuplicateIdentityDoesNotMutateAnyItem() async throws {
        let api = FakeCredentialSecurity()
        let store = KeychainCredentialStore(namespace: "fake", security: api)
        await store.activateEpoch(1)
        let key = try key()
        let item = StoredCredential(token: "test-only")
        _ = try await store.save(item, for: key, epoch: 1, expectedVersion: .absent)
        api.duplicateRows = true
        do {
            _ = try await store.remove(key, epoch: 1, expectedVersion: .equals(item.credentialVersion))
            XCTFail("ambiguous identity must stop")
        } catch {
            XCTAssertEqual(error as? CredentialStoreError, .system(CredentialFailureDetail(backend: .fileBased, operation: .read, category: .ambiguousIdentity)))
        }
        XCTAssertEqual(api.deleteCalls, 0)
    }

    func testDataProtectionBackendRemainsExplicitAndSeparate() async throws {
        let api = FakeCredentialSecurity()
        let store = KeychainCredentialStore(namespace: "fake", backend: .dataProtection, security: api)
        await store.activateEpoch(1)
        _ = try await store.save(StoredCredential(token: "test"), for: key(), epoch: 1, expectedVersion: .absent)
        let attrs = try XCTUnwrap(api.lastAdd)
        XCTAssertEqual(attrs[kSecUseDataProtectionKeychain as String] as? Bool, true)
        XCTAssertEqual(attrs[kSecAttrSynchronizable as String] as? Bool, false)
        XCTAssertEqual(attrs[kSecAttrAccessible as String] as? String, kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
    }

    /// Invoke write/read/delete in separate test processes with the same random namespace.
    func testRealKeychainAcrossProcesses() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let namespace = environment["AGENT_HUB_KEYCHAIN_SMOKE_NAMESPACE"],
              namespace.hasPrefix("com.ximing.agenthub.validation."),
              let phase = environment["AGENT_HUB_KEYCHAIN_SMOKE_PHASE"] else {
            throw XCTSkip("Dedicated cross-process Keychain validation requires an explicit random test namespace")
        }
        let key = try key("https://keychain-validation.invalid", "dedicated-cross-process")
        let store = KeychainCredentialStore(namespace: namespace, backend: .fileBased)
        await store.activateEpoch(1)
        switch phase {
        case "write":
            let item = StoredCredential(token: UUID().uuidString)
            let result = try await store.save(item, for: key, epoch: 1, expectedVersion: .absent)
            XCTAssertEqual(result, .applied)
        case "read":
            let item = try await store.read(key)
            XCTAssertNotNil(item)
        case "delete":
            let read = try await store.read(key)
            let item = try XCTUnwrap(read)
            let result = try await store.remove(key, epoch: 1, expectedVersion: .equals(item.credentialVersion))
            XCTAssertEqual(result, .applied)
        default: XCTFail("Unsupported dedicated validation phase")
        }
        print("REAL_KEYCHAIN separate-process " + phase + " passed; dedicated random identity only")
    }

    /// Opt-in, unique test identity only. Never enumerates or removes user credentials.
    func testRealKeychainDedicatedItem() async throws {
        guard ProcessInfo.processInfo.environment["AGENT_HUB_TEST_REAL_KEYCHAIN"] == "1" else {
            throw XCTSkip("Set AGENT_HUB_TEST_REAL_KEYCHAIN=1 for dedicated system Keychain verification")
        }
        let namespace = "com.ximing.agenthub.validation." + UUID().uuidString
        let key = try key("https://keychain-validation.invalid", UUID().uuidString)
        let store = KeychainCredentialStore(namespace: namespace, backend: .fileBased)
        await store.activateEpoch(1)
        let item = StoredCredential(token: UUID().uuidString)
        let saved = try await store.save(item, for: key, epoch: 1, expectedVersion: .absent)
        XCTAssertEqual(saved, .applied)
        let reopened = KeychainCredentialStore(namespace: namespace, backend: .fileBased)
        let restored = try await reopened.read(key)
        XCTAssertEqual(restored, item)
        let replacement = StoredCredential(token: UUID().uuidString)
        _ = try await store.save(replacement, for: key, epoch: 1, expectedVersion: .equals(item.credentialVersion))
        let updated = try await reopened.read(key)
        XCTAssertEqual(updated, replacement)
        _ = try await store.remove(key, epoch: 1, expectedVersion: .equals(replacement.credentialVersion))
        let removed = try await reopened.read(key)
        XCTAssertNil(removed)
        print("REAL_KEYCHAIN fileBased add/read/reopen/update/precise-delete passed; dedicated random identity only")
        let oldBackend = KeychainCredentialStore(namespace: namespace, backend: .dataProtection)
        do {
            await oldBackend.activateEpoch(1)
            let probe = StoredCredential(token: UUID().uuidString)
            let saved = try await oldBackend.save(probe, for: key, epoch: 1, expectedVersion: .absent)
            if saved == .applied {
                _ = try await oldBackend.remove(key, epoch: 1, expectedVersion: .equals(probe.credentialVersion))
            }
            print("REAL_KEYCHAIN dataProtection diagnostic probe: dedicated save/delete supported")
        } catch let CredentialStoreError.system(detail) {
            print("REAL_KEYCHAIN dataProtection diagnostic probe: " + detail.diagnosticText)
        }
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
    private func id(_ query: [String: Any]) -> String {
        if let reference = query[kSecValuePersistentRef as String] as? Data { return String(decoding: reference, as: UTF8.self) }
        return "\(query[kSecAttrService as String]!)|\(query[kSecAttrAccount as String]!)"
    }
    private func record(_ event: String) { _events.append(event); _wasMainThread = _wasMainThread || Thread.isMainThread }
    func lookup(_ query: [String: Any]) -> (OSStatus, [KeychainLookupItem]) {
        lock.withLock {
            record("read")
            if let _readStatus { return (_readStatus, []) }
            guard let data = items[id(query)] else { return (errSecItemNotFound, []) }
            let row = KeychainLookupItem(data: data, persistentReference: Data(id(query).utf8),
                service: query[kSecAttrService as String] as? String, account: query[kSecAttrAccount as String] as? String)
            return (errSecSuccess, duplicateRows ? [row, row] : [row])
        }
    }
    var duplicateRows = false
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
