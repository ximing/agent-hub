import XCTest
@testable import AgentHubCore

final class LocalInstallationStoreTests: XCTestCase {
    private func makeStore() throws -> LocalInstallationStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return LocalInstallationStore(directory: directory)
    }

    func testRoundTripIsolatesAccountsAndNormalizesURL() throws {
        let store = try makeStore()
        XCTAssertNil(try store.deviceID(serviceURL: "http://127.0.0.1:3040", accountID: "a"))
        try store.record(serviceURL: "HTTP://127.0.0.1:3040/", accountID: "a", deviceID: "device-a")
        try store.record(serviceURL: "http://127.0.0.1:3040", accountID: "b", deviceID: "device-b")
        XCTAssertEqual(try store.deviceID(serviceURL: "http://127.0.0.1:3040", accountID: "a"), "device-a")
        XCTAssertEqual(try store.deviceID(serviceURL: "http://127.0.0.1:3040/", accountID: "b"), "device-b")
        try store.record(serviceURL: "http://127.0.0.1:3040", accountID: "a", deviceID: "device-a2")
        XCTAssertEqual(try store.deviceID(serviceURL: "http://127.0.0.1:3040", accountID: "a"), "device-a2")
        XCTAssertEqual(try store.syncCursor(serviceURL: "http://127.0.0.1:3040", accountID: "a"), "0")
        try store.setSyncCursor("12", serviceURL: "http://127.0.0.1:3040", accountID: "a")
        XCTAssertEqual(try store.syncCursor(serviceURL: "HTTP://127.0.0.1:3040/", accountID: "a"), "12")
        try store.forget(serviceURL: "http://127.0.0.1:3040", accountID: "a")
        XCTAssertNil(try store.deviceID(serviceURL: "http://127.0.0.1:3040", accountID: "a"))
    }

    func testMissingFileIsEmptyAndCorruptJSONThrows() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = LocalInstallationStore(directory: directory)
        XCTAssertNil(try store.deviceID(serviceURL: "http://127.0.0.1:3040", accountID: "a"))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: directory.appendingPathComponent("installations.json"))
        XCTAssertThrowsError(try store.deviceID(serviceURL: "http://127.0.0.1:3040", accountID: "a")) { error in
            XCTAssertEqual(error as? LocalInstallationStore.StoreError, .corrupt)
        }
    }
}
