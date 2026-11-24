import XCTest
@testable import AgentHubCore

final class LocalCheckoutStoreTests: XCTestCase {
    private func makeStore() throws -> (LocalCheckoutStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (LocalCheckoutStore(directory: directory), directory)
    }

    func testMissingFileIsEmptyAndRoundTripReplacesSameDeviceProject() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let missing = LocalCheckoutStore(directory: directory)
        XCTAssertEqual(try missing.checkouts(), [])
        XCTAssertNil(try missing.checkout(projectID: "project-1"))

        let (store, _) = try makeStore()
        let first = LocalCheckout(
            deviceProjectID: "device-project-1",
            projectID: "project-1",
            localInstanceID: "instance-1",
            directoryPath: "/tmp/checkout-a"
        )
        try store.remember(first)
        XCTAssertEqual(try store.checkout(projectID: "project-1"), first)

        let replaced = LocalCheckout(
            deviceProjectID: "device-project-1",
            projectID: "project-1",
            localInstanceID: "instance-1",
            directoryPath: "/tmp/checkout-b"
        )
        try store.remember(replaced)
        XCTAssertEqual(try store.checkouts(), [replaced])
        XCTAssertEqual(try store.checkout(projectID: "project-1")?.directoryPath, "/tmp/checkout-b")
    }

    func testCorruptJSONThrows() throws {
        let (store, directory) = try makeStore()
        try Data("{".utf8).write(to: directory.appendingPathComponent("checkouts.json"))
        XCTAssertThrowsError(try store.checkouts()) { error in
            XCTAssertEqual(error as? LocalCheckoutStore.StoreError, .corrupt)
        }
    }
}
