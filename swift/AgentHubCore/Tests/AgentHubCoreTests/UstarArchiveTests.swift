import AgentHubCore
import XCTest

final class UstarArchiveTests: XCTestCase {
    func testSingleFileMatchesPosixUstarLayout() throws {
        let archive = try UstarArchive.encode(files: [
            UstarArchive.File(path: "notes/body.txt", bytes: Data("hello".utf8)),
        ])
        XCTAssertEqual(archive.count % 512, 0)
        XCTAssertGreaterThanOrEqual(archive.count, 512 * 4)
        let header = archive.prefix(512)
        XCTAssertEqual(String(data: header.prefix(14), encoding: .utf8), "notes/body.txt")
        XCTAssertEqual(header[header.index(header.startIndex, offsetBy: 156)], UInt8(ascii: "0"))
        let magic = header[header.index(header.startIndex, offsetBy: 257)..<header.index(header.startIndex, offsetBy: 262)]
        XCTAssertEqual(String(data: magic, encoding: .utf8), "ustar")
        XCTAssertEqual(String(data: archive.subdata(in: 148..<154), encoding: .ascii), "010566")
        XCTAssertEqual(archive[154], 0)
        XCTAssertEqual(archive[155], 0x20)
        XCTAssertEqual(String(data: archive.subdata(in: 512..<517), encoding: .utf8), "hello")
        XCTAssertEqual(archive.count, 2048)
        XCTAssertEqual(archive.suffix(1024), Data(count: 1024))
    }

    func testRejectsEmptyAndLongNames() {
        XCTAssertThrowsError(try UstarArchive.encode(files: []))
        let long = String(repeating: "a", count: 101)
        XCTAssertThrowsError(try UstarArchive.encode(files: [UstarArchive.File(path: long, bytes: Data([1]))]))
    }

    func testDefaultAndExplicitNonExecutableRetainGoldenArchiveBytes() throws {
        let legacy = UstarArchive.File(path: "notes/body.txt", bytes: Data("hello".utf8))
        XCTAssertFalse(legacy.executable)
        let archive = try UstarArchive.encode(files: [legacy])
        let explicit = try UstarArchive.encode(files: [.init(path: legacy.path, bytes: legacy.bytes, executable: false)])
        XCTAssertEqual(archive, explicit)
        // Independent Python tarfile.USTAR_FORMAT header + payload/padding + two
        // terminating blocks produces this frozen pre-change 2048-byte archive.
        XCTAssertEqual(HubDigest.sha256Hex(archive), "ea18502a0bc90dce20e707728e8582ecb06ac1718887b3a94b011ad2ca24b52a")
    }

    func testExecutableModeRecomputesValidChecksumWithoutChangingPayloadOrOtherMetadata() throws {
        let bytes = Data("#!/bin/sh\nprintf 'fixture only; never execute'\n".utf8)
        let ordinary = try UstarArchive.encode(files: [.init(path: "scripts/check.sh", bytes: bytes)])
        let executable = try UstarArchive.encode(files: [.init(path: "scripts/check.sh", bytes: bytes, executable: true)])
        XCTAssertEqual(octal(executable.subdata(in: 100..<108)), 0o755)
        XCTAssertEqual(octal(ordinary.subdata(in: 100..<108)), 0o644)
        let header = Array(executable.prefix(512))
        let independentChecksum = header.enumerated().reduce(0) { sum, item in
            sum + ((148..<156).contains(item.offset) ? 0x20 : Int(item.element))
        }
        XCTAssertEqual(octal(executable.subdata(in: 148..<156)), independentChecksum)
        XCTAssertNotEqual(ordinary.subdata(in: 148..<156), executable.subdata(in: 148..<156))
        XCTAssertEqual(executable.subdata(in: 512..<(512 + bytes.count)), bytes)
        let allowed = Set((100..<108).map { $0 } + (148..<156).map { $0 })
        for index in ordinary.indices where !allowed.contains(index) { XCTAssertEqual(ordinary[index], executable[index]) }
    }

    func testSourcePackagePreservesFrontmatterReferencesAndDeclaredScriptMode() throws {
        let metadata = Data("---\nname: source-skill\ndescription: 中文说明\ndisable-model-invocation: false\n---\nSource body stays unchanged.\n".utf8)
        let script = Data("#!/bin/sh\n# Source fixture, never executed.\n".utf8)
        let reference = Data("reference\r\nretained bytes\n".utf8)
        let files = [UstarArchive.File(path: "SKILL.md", bytes: metadata),
            .init(path: "scripts/check.sh", bytes: script, executable: true),
            .init(path: "references/note.txt", bytes: reference)]
        let archive = try UstarArchive.encode(files: files)
        var offset = 0
        for file in files {
            let header = archive.subdata(in: offset..<(offset + 512))
            let name = header.prefix(100).prefix { $0 != 0 }
            XCTAssertEqual(String(data: Data(name), encoding: .utf8), file.path)
            XCTAssertEqual(octal(header.subdata(in: 100..<108)), file.executable ? 0o755 : 0o644)
            let size = try XCTUnwrap(octal(header.subdata(in: 124..<136)))
            XCTAssertEqual(size, file.bytes.count)
            XCTAssertEqual(archive.subdata(in: (offset + 512)..<(offset + 512 + size)), file.bytes)
            offset += 512 + ((size + 511) / 512) * 512
        }
        XCTAssertEqual(archive.subdata(in: offset..<archive.count), Data(count: 1024))
        XCTAssertEqual(try UstarArchive.encode(files: files), archive)
    }

    private func octal(_ field: Data) -> Int? {
        let digits = field.prefix { $0 != 0 }.filter { $0 != 0x20 }
        return Int(String(decoding: digits, as: UTF8.self), radix: 8)
    }
}
