import Darwin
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

    func testMissingDirectoryIsEmptyAndIsNotCreated() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = LocalCheckoutStore(directory: directory)
        XCTAssertEqual(try store.checkouts(), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testRememberCreatesPrivateFileAndTightensAWritableDirectory() throws {
        let (store, directory) = try makeStore()
        try store.remember(sample(path: "/tmp/checkout-a"))
        XCTAssertEqual(posixMode(directory) & 0o777, 0o700)
        let file = directory.appendingPathComponent("checkouts.json")
        XCTAssertEqual(posixMode(file) & 0o777, 0o600)
        XCTAssertEqual(fileKind(file), S_IFREG)
    }

    func testSymlinkIsLeftInPlaceAndIsNotFollowed() throws {
        let (store, directory) = try makeStore()
        let outside = directory.appendingPathComponent("outside.json")
        let original = Data("[]".utf8)
        try original.write(to: outside)
        let link = directory.appendingPathComponent("checkouts.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)

        XCTAssertThrowsError(try store.checkouts()) { error in
            XCTAssertEqual(error as? LocalCheckoutStore.StoreError, .unsafe)
        }
        XCTAssertThrowsError(try store.remember(sample(path: "/tmp/checkout-a"))) { error in
            XCTAssertEqual(error as? LocalCheckoutStore.StoreError, .unsafe)
        }
        XCTAssertEqual(fileKind(link), S_IFLNK)
        XCTAssertEqual(try Data(contentsOf: outside), original)
    }

    func testUnwritableDirectoryIsNotChmoddedBack() throws {
        let (store, directory) = try makeStore()
        let checkout = sample(path: "/tmp/checkout-a")
        try store.remember(checkout)
        let file = directory.appendingPathComponent("checkouts.json")
        let before = try Data(contentsOf: file)
        XCTAssertEqual(chmod(directory.path, 0o555), 0)
        defer { _ = chmod(directory.path, 0o700) }

        XCTAssertThrowsError(try store.remember(sample(path: "/tmp/checkout-b"))) { error in
            XCTAssertEqual(error as? LocalCheckoutStore.StoreError, .unreadable)
        }
        XCTAssertEqual(posixMode(directory) & 0o777, 0o555)
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertEqual(try store.checkout(projectID: "project-1"), checkout)
    }

    func testOversizedFileIsCorruptAndUnchanged() throws {
        let (store, directory) = try makeStore()
        let file = directory.appendingPathComponent("checkouts.json")
        let original = Data(repeating: 0x7B, count: 1_048_577)
        try original.write(to: file)
        XCTAssertThrowsError(try store.checkouts()) { error in
            XCTAssertEqual(error as? LocalCheckoutStore.StoreError, .corrupt)
        }
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    private func sample(path: String) -> LocalCheckout {
        LocalCheckout(deviceProjectID: "device-project-1", projectID: "project-1", localInstanceID: "instance-1", directoryPath: path)
    }

    private func posixMode(_ url: URL) -> mode_t {
        var info = stat()
        XCTAssertEqual(lstat(url.path, &info), 0)
        return mode_t(info.st_mode)
    }

    private func fileKind(_ url: URL) -> mode_t {
        posixMode(url) & S_IFMT
    }
}
