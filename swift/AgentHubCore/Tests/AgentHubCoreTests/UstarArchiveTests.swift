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
}
