@testable import FileBackend
import Darwin
import Foundation
import XCTest

@MainActor
final class IncrementalHashTests: XCTestCase {
    func testHashVectorsAndChunkBoundaries() throws {
        let fixture = try BackendHashFixture()
        for size in [0, 3, 65_536, 3 * 65_536, 65_536 + 37, 8 * 1024 * 1024 + 17] {
            let bytes = backendHashBytes(size)
            try bytes.write(to: fixture.file)
            try withBackendHashFD(fixture.file) { fd in
                XCTAssertEqual(try CryptoSHA256.hex(fd: fd), FileDigest.sha256(bytes), "size=\(size)")
            }
        }
        try Data("abc".utf8).write(to: fixture.file)
        try withBackendHashFD(fixture.file) { fd in
            XCTAssertEqual(try CryptoSHA256.hex(fd: fd), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        }
        try Data().write(to: fixture.file)
        try withBackendHashFD(fixture.file) { fd in
            XCTAssertEqual(try CryptoSHA256.hex(fd: fd), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        }
    }

    func testHashConsumesCurrentOffsetAndLeavesDescriptorOpenAtEOF() throws {
        let fixture = try BackendHashFixture()
        let bytes = backendHashBytes(2 * 65_536 + 13)
        try bytes.write(to: fixture.file)
        try withBackendHashFD(fixture.file) { fd in
            XCTAssertEqual(lseek(fd, 19, SEEK_SET), 19)
            XCTAssertEqual(try CryptoSHA256.hex(fd: fd), FileDigest.sha256(Data(bytes.dropFirst(19))))
            XCTAssertEqual(lseek(fd, 0, SEEK_CUR), off_t(bytes.count))
            XCTAssertNotEqual(fcntl(fd, F_GETFD), -1)
            XCTAssertEqual(try CryptoSHA256.hex(fd: fd), FileDigest.sha256(Data()))
        }
    }

    func testHashRetriesEINTRAndHandlesShortReads() throws {
        let fixture = try BackendHashFixture()
        let bytes = Data("short reads and interrupted reads".utf8)
        try bytes.write(to: fixture.file)
        try withBackendHashFD(fixture.file) { fd in
            var calls = 0
            let digest = try CryptoSHA256.hex(fd: fd) { fd, buffer, count in
                calls += 1
                XCTAssertEqual(count, 65_536)
                if calls == 1 || calls == 3 {
                    errno = EINTR
                    return -1
                }
                return Darwin.read(fd, buffer, min(count, 7))
            }
            XCTAssertEqual(digest, FileDigest.sha256(bytes))
            XCTAssertGreaterThan(calls, 3)
        }
    }

    func testReadErrorsThrowWithoutReturningPartialDigestOrClosingFD() throws {
        let fixture = try BackendHashFixture()
        try backendHashBytes(2 * 65_536).write(to: fixture.file)
        try withBackendHashFD(fixture.file, flags: O_WRONLY) { fd in
            XCTAssertThrowsError(try CryptoSHA256.hex(fd: fd)) { error in
                XCTAssertEqual((error as? FileBackendError)?.code, .io)
                XCTAssertEqual((error as? FileBackendError)?.errnoValue, EBADF)
            }
            XCTAssertNotEqual(fcntl(fd, F_GETFD), -1)
        }
        try withBackendHashFD(fixture.file) { fd in
            var calls = 0
            XCTAssertThrowsError(try CryptoSHA256.hex(fd: fd) { fd, buffer, count in
                calls += 1
                if calls == 2 {
                    errno = EIO
                    return -1
                }
                return Darwin.read(fd, buffer, count)
            }) { error in
                XCTAssertEqual((error as? FileBackendError)?.code, .io)
                XCTAssertEqual((error as? FileBackendError)?.errnoValue, EIO)
            }
            XCTAssertEqual(calls, 2)
            XCTAssertEqual(lseek(fd, 0, SEEK_CUR), 65_536)
            XCTAssertNotEqual(fcntl(fd, F_GETFD), -1)
        }
    }

    func testHashContinuesWhenTaskIsCancelledBetweenChunks() async throws {
        let fixture = try BackendHashFixture()
        let bytes = backendHashBytes(3 * 65_536 + 13)
        try bytes.write(to: fixture.file)
        let url = fixture.file
        let evidence = try await Task.detached {
            try withBackendHashFD(url) { fd in
                var calls = 0
                let digest = try CryptoSHA256.hex(fd: fd) { fd, buffer, count in
                    calls += 1
                    let read = Darwin.read(fd, buffer, count)
                    withUnsafeCurrentTask { $0?.cancel() }
                    return read
                }
                return (digest, calls, lseek(fd, 0, SEEK_CUR), fcntl(fd, F_GETFD), Task.isCancelled)
            }
        }.value
        XCTAssertEqual(evidence.0, FileDigest.sha256(bytes))
        XCTAssertEqual(evidence.1, 5)
        XCTAssertEqual(evidence.2, off_t(bytes.count))
        XCTAssertNotEqual(evidence.3, -1)
        XCTAssertTrue(evidence.4)
    }

    func testCancelledTaskCommitsFromStagedPreservedAndReplaced() async throws {
        for phase in [JournalPhase.staged, .preserved, .replaced] {
            let fixture = try BackendHashFixture()
            let url = fixture.base
            try await Task.detached {
                let root = try AnchoredRoot.open(url: url)
                let (attempt, original, product) = try stageHashReplace(root)
                if phase != .staged {
                    _ = try root.commitReplace(attempt.id, stopAfter: phase)
                }
                withUnsafeCurrentTask { $0?.cancel() }
                let result = try root.commitReplace(attempt.id)
                guard case .committed(let hash, let preserved) = result else {
                    return XCTFail("expected commit from \(phase), got \(result)")
                }
                XCTAssertTrue(Task.isCancelled)
                XCTAssertEqual(hash, FileDigest.sha256(product))
                XCTAssertEqual(try root.phase(of: attempt.id), .committed)
                XCTAssertEqual(try root.read(relativePath: "live"), product)
                XCTAssertEqual(try root.read(relativePath: XCTUnwrap(preserved).relativePath), original)
                let record = try root.journal(of: attempt.id)
                XCTAssertEqual(try root.read(relativePath: XCTUnwrap(record.stagedRelativePath)), product)
            }.value
        }
    }

    func testCancelledTaskRecoversFromPreservedAndReplaced() async throws {
        for phase in [JournalPhase.preserved, .replaced] {
            let fixture = try BackendHashFixture()
            let url = fixture.base
            try await Task.detached {
                let root = try AnchoredRoot.open(url: url)
                let (attempt, original, product) = try stageHashReplace(root)
                _ = try root.commitReplace(attempt.id, stopAfter: phase)
                let restarted = try AnchoredRoot.open(url: url)
                withUnsafeCurrentTask { $0?.cancel() }
                _ = try restarted.recover()
                XCTAssertTrue(Task.isCancelled)
                XCTAssertEqual(try restarted.phase(of: attempt.id), .committed)
                XCTAssertEqual(try restarted.read(relativePath: "live"), product)
                let record = try restarted.journal(of: attempt.id)
                XCTAssertEqual(try restarted.read(relativePath: XCTUnwrap(record.preservedRelativePath)), original)
                XCTAssertEqual(try restarted.read(relativePath: XCTUnwrap(record.stagedRelativePath)), product)
            }.value
        }
    }

    func testCancelledCommitConflictKeepsCapturedAndStagedBytes() async throws {
        let fixture = try BackendHashFixture()
        let url = fixture.base
        try await Task.detached {
            let root = try AnchoredRoot.open(url: url)
            let (attempt, _, product) = try stageHashReplace(root)
            let third = Data(repeating: 0x43, count: 2 * 65_536 + 7)
            try third.write(to: url.appendingPathComponent("live"))
            withUnsafeCurrentTask { $0?.cancel() }
            let result = try root.commitReplace(attempt.id)
            guard case .conflict(let code, let preserved, let staged, _) = result else {
                return XCTFail("expected conflict, got \(result)")
            }
            XCTAssertEqual(code, .externalWriteConflict)
            XCTAssertEqual(try root.phase(of: attempt.id), .conflict)
            XCTAssertEqual(try root.read(relativePath: XCTUnwrap(preserved).relativePath), third)
            XCTAssertEqual(try root.read(relativePath: XCTUnwrap(staged).relativePath), product)
            XCTAssertFalse(try root.exists(relativePath: "live"))
        }.value
    }

    func testCancelledRecoveryKeepsThirdWriteAndBothRecoveryMaterials() async throws {
        for phase in [JournalPhase.preserved, .replaced] {
            let fixture = try BackendHashFixture()
            let url = fixture.base
            try await Task.detached {
                let root = try AnchoredRoot.open(url: url)
                let (attempt, original, product) = try stageHashReplace(root)
                _ = try root.commitReplace(attempt.id, stopAfter: phase)
                let third = Data(repeating: 0x43, count: 2 * 65_536 + 7)
                try third.write(to: url.appendingPathComponent("live"))
                let restarted = try AnchoredRoot.open(url: url)
                withUnsafeCurrentTask { $0?.cancel() }
                _ = try restarted.recover()
                XCTAssertEqual(try restarted.phase(of: attempt.id), .conflict)
                XCTAssertEqual(try restarted.read(relativePath: "live"), third)
                let record = try restarted.journal(of: attempt.id)
                XCTAssertEqual(try restarted.read(relativePath: XCTUnwrap(record.preservedRelativePath)), original)
                XCTAssertEqual(try restarted.read(relativePath: XCTUnwrap(record.stagedRelativePath)), product)
                XCTAssertNotEqual(
                    try restarted.fileIdentity(relativePath: XCTUnwrap(record.stagedRelativePath)).inode,
                    try restarted.fileIdentity(relativePath: "live").inode
                )
            }.value
        }
    }
}

private final class BackendHashFixture {
    let base: URL
    var file: URL { base.appendingPathComponent("bytes") }

    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("rr06-backend-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: base) }
}

private func withBackendHashFD<T>(
    _ url: URL,
    flags: Int32 = O_RDONLY,
    _ body: (Int32) throws -> T
) throws -> T {
    let fd = Darwin.open(url.path, flags | O_CLOEXEC)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    defer { close(fd) }
    return try body(fd)
}

private func backendHashBytes(_ size: Int) -> Data {
    var bytes = Data(repeating: 0xa7, count: size)
    if size > 65_536 {
        bytes[65_536] = 0x31
        bytes[size - 1] = 0x7f
    }
    return bytes
}

private func stageHashReplace(_ root: AnchoredRoot) throws -> (Attempt, Data, Data) {
    let original = backendHashBytes(3 * 65_536 + 13)
    let product = Data(repeating: 0x4e, count: 2 * 65_536 + 29)
    let identity = try root.createFile(relativePath: "live", bytes: original)
    let attempt = try root.stageReplace(
        relativePath: "live", newBytes: product,
        expected: ExpectedFile(sha256: FileDigest.sha256(original), identity: identity)
    )
    return (attempt, original, product)
}
