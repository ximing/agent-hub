import Foundation
import XCTest
@testable import AgentHubCore

private final class InstallationIOGate: @unchecked Sendable {
    let entered = XCTestExpectation(description: "background installation IO entered")
    let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var first = true
    func blockFirstAccess() {
        let shouldBlock = lock.withLock { let value = first; first = false; return value }
        guard shouldBlock else { return }
        XCTAssertFalse(Thread.isMainThread)
        entered.fulfill()
        XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
    }
}

@MainActor
final class LocalInstallationRepositoryTests: XCTestCase {
    func testBlockedInstallationIOLeavesMainActorHeartbeatResponsive() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let gate = InstallationIOGate()
        let repository = LocalInstallationRepository(store: LocalInstallationStore(directory: directory), beforeAccess: { gate.blockFirstAccess() })
        let read = Task { try await repository.syncCursor(serviceURL: "https://test.invalid", accountID: "test") }
        await fulfillment(of: [gate.entered], timeout: 1)
        // This work runs on MainActor while the repository deliberately blocks on another executor.
        let heartbeat = expectation(description: "main actor heartbeat")
        let start = Date()
        Task { @MainActor in heartbeat.fulfill(); gate.release.signal() }
        await fulfillment(of: [heartbeat], timeout: 0.5)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)
        let value = try await read.value
        XCTAssertEqual(value, "0")
    }

    func testUnchangedCursorDoesNotRewriteFileAndKeepsDeviceIdentity() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = LocalInstallationRepository(store: LocalInstallationStore(directory: directory))
        try await repository.record(serviceURL: "https://test.invalid", accountID: "a", deviceID: "device-a")
        let changed = try await repository.setSyncCursorIfChanged("9", serviceURL: "https://test.invalid", accountID: "a")
        XCTAssertTrue(changed)
        let file = directory.appendingPathComponent("installations.json")
        let before = try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber
        let bytes = try Data(contentsOf: file)
        let unchanged = try await repository.setSyncCursorIfChanged("9", serviceURL: "https://test.invalid", accountID: "a")
        XCTAssertFalse(unchanged)
        XCTAssertEqual(before, try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber)
        XCTAssertEqual(bytes, try Data(contentsOf: file))
        let device = try await repository.deviceID(serviceURL: "https://test.invalid/", accountID: "a")
        XCTAssertEqual(device, "device-a")
    }

    func testConcurrentDeviceAndCursorWritesPreserveAllAccounts() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = LocalInstallationRepository(store: LocalInstallationStore(directory: directory))
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<20 {
                group.addTask { try await repository.record(serviceURL: "https://test.invalid", accountID: "account-\(index)", deviceID: "device-\(index)") }
                group.addTask { _ = try await repository.setSyncCursorIfChanged("\(index + 1)", serviceURL: "https://test.invalid", accountID: "account-\(index)") }
            }
            try await group.waitForAll()
        }
        for index in 0..<20 {
            let device = try await repository.deviceID(serviceURL: "https://test.invalid", accountID: "account-\(index)")
            let cursor = try await repository.syncCursor(serviceURL: "https://test.invalid", accountID: "account-\(index)")
            XCTAssertEqual(device, "device-\(index)"); XCTAssertEqual(cursor, "\(index + 1)")
        }
    }

    func testRevokedAccessCannotCommitQueuedCursorWrite() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let gate = InstallationIOGate()
        let repository = LocalInstallationRepository(store: LocalInstallationStore(directory: directory), beforeAccess: { gate.blockFirstAccess() })
        let read = Task { try await repository.syncCursor(serviceURL: "https://test.invalid", accountID: "a") }
        await fulfillment(of: [gate.entered], timeout: 1)
        let access = LocalInstallationAccess()
        let queued = Task { try await repository.setSyncCursorIfChanged("99", serviceURL: "https://test.invalid", accountID: "a", access: access) }
        access.invalidate(); gate.release.signal()
        _ = try await read.value
        do { _ = try await queued.value; XCTFail("revoked write must not run") } catch is CancellationError {}
        let cursor = try await repository.syncCursor(serviceURL: "https://test.invalid", accountID: "a")
        XCTAssertEqual(cursor, "0")
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("installation-repository-\(UUID().uuidString)", isDirectory: true)
    }
}
