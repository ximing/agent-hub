@testable import AgentHubCore
import Darwin
import Foundation
import XCTest

@MainActor
final class DiscoveryHashTests: XCTestCase {
    func testHashVectorsAndChunkBoundaries() throws {
        let fixture = try DiscoveryHashFixture()
        for size in [0, 3, 65_536, 3 * 65_536, 65_536 + 37, 8 * 1024 * 1024 + 17] {
            let bytes = hashTestBytes(size)
            try bytes.write(to: fixture.file)
            try withDiscoveryHashFD(fixture.file) { fd in
                XCTAssertEqual(try HubDigest.sha256Hex(fd: fd), ContentDigest.bytes(bytes), "size=\(size)")
            }
        }
        try Data("abc".utf8).write(to: fixture.file)
        try withDiscoveryHashFD(fixture.file) { fd in
            XCTAssertEqual(try HubDigest.sha256Hex(fd: fd), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        }
        try Data().write(to: fixture.file)
        try withDiscoveryHashFD(fixture.file) { fd in
            XCTAssertEqual(try HubDigest.sha256Hex(fd: fd), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        }
    }

    func testHashConsumesCurrentOffsetAndLeavesDescriptorOpenAtEOF() throws {
        let fixture = try DiscoveryHashFixture()
        let bytes = hashTestBytes(2 * 65_536 + 13)
        try bytes.write(to: fixture.file)
        try withDiscoveryHashFD(fixture.file) { fd in
            XCTAssertEqual(lseek(fd, 19, SEEK_SET), 19)
            XCTAssertEqual(try HubDigest.sha256Hex(fd: fd), ContentDigest.bytes(Data(bytes.dropFirst(19))))
            XCTAssertEqual(lseek(fd, 0, SEEK_CUR), off_t(bytes.count))
            XCTAssertNotEqual(fcntl(fd, F_GETFD), -1)
            XCTAssertEqual(try HubDigest.sha256Hex(fd: fd), ContentDigest.bytes(Data()))
        }
    }

    func testHashRetriesEINTRAndHandlesShortReads() throws {
        let fixture = try DiscoveryHashFixture()
        let bytes = Data("short reads and interrupted reads".utf8)
        try bytes.write(to: fixture.file)
        try withDiscoveryHashFD(fixture.file) { fd in
            var calls = 0
            let digest = try HubDigest.sha256Hex(fd: fd) { fd, buffer, count in
                calls += 1
                XCTAssertEqual(count, 65_536)
                if calls == 1 || calls == 3 {
                    errno = EINTR
                    return -1
                }
                return Darwin.read(fd, buffer, min(count, 7))
            }
            XCTAssertEqual(digest, ContentDigest.bytes(bytes))
            XCTAssertGreaterThan(calls, 3)
        }
    }

    func testReadErrorsThrowWithoutReturningPartialDigestOrClosingFD() throws {
        let fixture = try DiscoveryHashFixture()
        try hashTestBytes(2 * 65_536).write(to: fixture.file)
        try withDiscoveryHashFD(fixture.file, flags: O_WRONLY) { fd in
            XCTAssertThrowsError(try HubDigest.sha256Hex(fd: fd)) { error in
                guard case .io = error as? DeploymentPathError else {
                    return XCTFail("unexpected error: \(error)")
                }
            }
            XCTAssertNotEqual(fcntl(fd, F_GETFD), -1)
        }
        try withDiscoveryHashFD(fixture.file) { fd in
            var calls = 0
            XCTAssertThrowsError(try HubDigest.sha256Hex(fd: fd) { fd, buffer, count in
                calls += 1
                if calls == 2 {
                    errno = EIO
                    return -1
                }
                return Darwin.read(fd, buffer, count)
            })
            XCTAssertEqual(calls, 2)
            XCTAssertEqual(lseek(fd, 0, SEEK_CUR), 65_536)
            XCTAssertNotEqual(fcntl(fd, F_GETFD), -1)
        }
    }

    func testHashObservesCancellationBetweenChunksAndKeepsFDOwnership() async throws {
        let fixture = try DiscoveryHashFixture()
        try hashTestBytes(3 * 65_536).write(to: fixture.file)
        let url = fixture.file
        let evidence = try await Task.detached {
            try withDiscoveryHashFD(url) { fd in
                var calls = 0
                do {
                    _ = try HubDigest.sha256Hex(fd: fd) { fd, buffer, count in
                        calls += 1
                        let read = Darwin.read(fd, buffer, count)
                        withUnsafeCurrentTask { $0?.cancel() }
                        return read
                    }
                    XCTFail("expected cancellation")
                } catch is CancellationError {
                    // The consumed chunk stays consumed; only the caller closes fd.
                }
                return (calls, lseek(fd, 0, SEEK_CUR), fcntl(fd, F_GETFD))
            }
        }.value
        XCTAssertEqual(evidence.0, 1)
        XCTAssertEqual(evidence.1, 65_536)
        XCTAssertNotEqual(evidence.2, -1)
    }

    func testDiscoveryHashesEmptyMultiblockAndLargeFiles() throws {
        let fixture = try DiscoveryHashFixture()
        let layout = try fixture.layout()
        let commands = layout.anchorDirectory(for: .claudeProjectCommands)
        try FileManager.default.createDirectory(at: commands, withIntermediateDirectories: true)
        let sizes = [0, 3 * 65_536, 65_536 + 37, 8 * 1024 * 1024 + 17]
        var expected: [String: String] = [:]
        for size in sizes {
            let name = "size-\(size).md"
            let bytes = hashTestBytes(size)
            try bytes.write(to: commands.appendingPathComponent(name))
            expected[name] = ContentDigest.bytes(bytes)
        }
        let nodes = try AgentDiscovery(layout: layout).discover().nodes
            .filter { $0.logicalRoot == "claudeProjectCommands" && $0.kind == "file" }
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: nodes.map { ($0.relativePath, $0.sha256) }), expected.mapValues(Optional.some))
    }

    func testDiscoveryObservesCancelledTaskEvenForEmptyTree() async throws {
        let fixture = try DiscoveryHashFixture()
        let layout = try fixture.layout()
        let cancelled = try await Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try AgentDiscovery(layout: layout).discover()
                return false
            } catch is CancellationError {
                return true
            }
        }.value
        XCTAssertTrue(cancelled)
    }
}

private final class DiscoveryHashFixture {
    let base: URL
    var file: URL { base.appendingPathComponent("bytes") }

    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("rr06-discovery-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    func layout() throws -> DiscoveryLayout {
        let project = base.appendingPathComponent("project")
        let home = base.appendingPathComponent("home")
        for url in [project, home] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        return DiscoveryLayout(projectRoot: project, homeRoot: home)
    }

    deinit { try? FileManager.default.removeItem(at: base) }
}

private func withDiscoveryHashFD<T>(
    _ url: URL,
    flags: Int32 = O_RDONLY,
    _ body: (Int32) throws -> T
) throws -> T {
    let fd = Darwin.open(url.path, flags | O_CLOEXEC)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    defer { close(fd) }
    return try body(fd)
}

private func hashTestBytes(_ size: Int) -> Data {
    var bytes = Data(repeating: 0xa7, count: size)
    if size > 65_536 {
        bytes[65_536] = 0x31
        bytes[size - 1] = 0x7f
    }
    return bytes
}
