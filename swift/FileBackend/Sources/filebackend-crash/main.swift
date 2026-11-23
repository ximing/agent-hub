import Darwin
import FileBackend
import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first else {
    FileHandle.standardError.write(Data("usage: filebackend-crash <hold-preserved|create> --key=value\n".utf8))
    exit(2)
}

let options = parseOptions(Array(arguments.dropFirst()))

do {
    switch command {
    case "hold-preserved":
        try holdPreserved(options)
    case "create":
        try createRace(options)
    default:
        throw NSError(domain: "filebackend-crash", code: 2, userInfo: [
            NSLocalizedDescriptionKey: "unknown command \(command)",
        ])
    }
} catch {
    let message = "FAIL \(error)\n"
    if let ready = options["ready"] {
        try? message.write(toFile: ready, atomically: true, encoding: .utf8)
    }
    if let result = options["result"] {
        try? message.write(toFile: result, atomically: true, encoding: .utf8)
    }
    FileHandle.standardError.write(Data(message.utf8))
    exit(1)
}

func holdPreserved(_ options: [String: String]) throws {
    let root = try AnchoredRoot.open(url: URL(fileURLWithPath: try required(options, "root")))
    let relative = try required(options, "relative")
    let expectedSHA = try required(options, "expected-sha")
    let expectedDevice = UInt64(try required(options, "expected-device"))
    let expectedInode = UInt64(try required(options, "expected-inode"))
    let newText = try required(options, "new-text")
    let identity = try root.fileIdentity(relativePath: relative)
    let actual = FileDigest.sha256(try root.read(relativePath: relative))
    guard actual == expectedSHA, identity.device == expectedDevice, identity.inode == expectedInode else {
        throw NSError(domain: "filebackend-crash", code: 3, userInfo: [
            NSLocalizedDescriptionKey: "target identity changed before hold sha=\(actual) ino=\(identity.inode)",
        ])
    }
    let attempt = try root.stageReplace(
        relativePath: relative,
        newBytes: Data(newText.utf8),
        expected: ExpectedFile(sha256: expectedSHA, identity: identity)
    )
    let result = try root.commitReplace(attempt.id, stopAfter: .preserved)
    guard case .stopped(let phase, _, _) = result, phase == .preserved else {
        throw NSError(domain: "filebackend-crash", code: 4, userInfo: [
            NSLocalizedDescriptionKey: "expected to park at preserved, got \(result)",
        ])
    }
    try writeReady(try required(options, "ready"), "READY \(attempt.id)\n")
    while true {
        sleep(60)
    }
}

func createRace(_ options: [String: String]) throws {
    let root = try AnchoredRoot.open(url: URL(fileURLWithPath: try required(options, "root")))
    let relative = try required(options, "relative")
    let text = try required(options, "text")
    try writeReady(try required(options, "arrived"), "ARRIVED\n")
    let go = try required(options, "go")
    let deadline = Date().addingTimeInterval(30)
    while !FileManager.default.fileExists(atPath: go) {
        if Date() > deadline {
            throw NSError(domain: "filebackend-crash", code: 5, userInfo: [
                NSLocalizedDescriptionKey: "timed out waiting for go",
            ])
        }
        usleep(20_000)
    }
    do {
        _ = try root.createFile(relativePath: relative, bytes: Data(text.utf8))
        try writeReady(try required(options, "result"), "OK\n")
    } catch let error as FileBackendError {
        try writeReady(try required(options, "result"), "ERR \(error.code.rawValue)\n")
    }
}

func writeReady(_ path: String, _ text: String) throws {
    let temporary = path + ".tmp"
    let fd = temporary.withCString { open($0, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, mode_t(0o644)) }
    if fd < 0 {
        throw POSIXError(.EIO)
    }
    let bytes = Array(text.utf8)
    let count = bytes.withUnsafeBytes { write(fd, $0.baseAddress, bytes.count) }
    if count != bytes.count {
        close(fd)
        throw POSIXError(.EIO)
    }
    if fcntl(fd, F_FULLFSYNC) == -1 && fsync(fd) != 0 {
        close(fd)
        throw POSIXError(.EIO)
    }
    close(fd)
    if rename(temporary, path) != 0 {
        throw POSIXError(.EIO)
    }
}

func required(_ options: [String: String], _ key: String) throws -> String {
    guard let value = options[key] else {
        throw NSError(domain: "filebackend-crash", code: 6, userInfo: [
            NSLocalizedDescriptionKey: "missing --\(key)",
        ])
    }
    return value
}

func parseOptions(_ arguments: [String]) -> [String: String] {
    var options: [String: String] = [:]
    for argument in arguments {
        guard argument.hasPrefix("--") else { continue }
        let body = argument.dropFirst(2)
        guard let split = body.firstIndex(of: "=") else { continue }
        options[String(body[..<split])] = String(body[body.index(after: split)...])
    }
    return options
}
