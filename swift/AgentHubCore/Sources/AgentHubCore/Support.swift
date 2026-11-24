import CryptoKit
import Darwin
import Foundation

public enum HubDigest {
    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Hashes from the current offset to EOF; the caller owns and closes the fd.
    /// Only for cancellable reads, never for a FileBackend transaction.
    /// The read seam permits deterministic EINTR/error tests without shared fds.
    static func sha256Hex(
        fd: Int32,
        readBytes: (Int32, UnsafeMutableRawPointer?, Int) -> Int = Darwin.read
    ) throws -> String {
        var digest = SHA256()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            try Task.checkCancellation()
            let count = buffer.withUnsafeMutableBytes { readBytes(fd, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                throw DeploymentPathError.io("read failed: \(String(cString: strerror(errno)))")
            }
            try Task.checkCancellation()
            if count == 0 { break }
            buffer.withUnsafeBytes {
                digest.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[..<count]))
            }
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

public enum ContentDigest {
    public static func bytes(_ data: Data) -> String {
        HubDigest.sha256Hex(data)
    }

    public static func text(_ value: String) -> String {
        HubDigest.sha256Hex(Data(value.utf8))
    }

    /// Canonical preset identity. This is not a hash of the whole config file.
    public static func preset(input: String, label: String) -> String {
        text("input=\(input)\nlabel=\(label)")
    }

    public static func tree(_ files: [String: Data]) -> String {
        var hashes: [String: String] = [:]
        for (path, data) in files {
            hashes[path] = bytes(data)
        }
        return treeHashes(hashes)
    }

    public static func treeHashes(_ files: [String: String]) -> String {
        let lines = files.keys.sorted().map { "\($0) \(files[$0] ?? "")" }
        return text(lines.joined(separator: "\n"))
    }
}

enum HubTime {
    static func date(_ raw: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: raw) {
            return date
        }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: raw)
    }
}

public enum DeploymentPathError: Error, Equatable, Sendable {
    case refusingRealHome
    case refusingRealAgentDirectory(String)
    case symlinkRoot(String)
    case io(String)
}

enum RealAgentGuard {
    static func check(_ url: URL) throws {
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().standardizedFileURL.path
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
        if resolved == home {
            throw DeploymentPathError.refusingRealHome
        }
        for name in [".claude", ".codex", ".grok", ".gemini", ".agents"] {
            let forbidden = home + "/" + name
            if resolved == forbidden || resolved.hasPrefix(forbidden + "/") {
                throw DeploymentPathError.refusingRealAgentDirectory(forbidden)
            }
        }
    }
}

func joinedURL(_ base: URL, _ relative: String) -> URL {
    var value = base
    for part in relative.split(separator: "/") where part != "." {
        value.appendPathComponent(String(part))
    }
    return value
}

func posixKind(_ mode: mode_t) -> String {
    switch mode & S_IFMT {
    case S_IFREG: return "file"
    case S_IFDIR: return "directory"
    case S_IFLNK: return "symlink"
    default: return "other"
    }
}

func permissionMode(_ mode: mode_t) -> String {
    String(format: "0%03o", mode & 0o777)
}

func lstatStamp(_ url: URL) throws -> stat {
    var info = stat()
    let rc = url.withUnsafeFileSystemRepresentation { pointer -> Int32 in
        guard let pointer else { return -1 }
        return Darwin.lstat(pointer, &info)
    }
    if rc != 0 {
        throw DeploymentPathError.io("lstat \(url.path): \(String(cString: strerror(errno)))")
    }
    return info
}

func readSymbolicLink(_ url: URL) throws -> String {
    let path = url.path
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    let count = buffer.withUnsafeMutableBufferPointer { raw -> Int in
        guard let base = raw.baseAddress else { return -1 }
        return readlink(path, base, raw.count - 1)
    }
    if count < 0 {
        throw DeploymentPathError.io("readlink \(path): \(String(cString: strerror(errno)))")
    }
    let bytes = buffer.prefix(count).map { UInt8(bitPattern: $0) }
    return String(decoding: bytes, as: UTF8.self)
}

func unsafeRelative(_ path: String) -> Bool {
    if path.isEmpty || path.contains("\0") || path.contains("\\") || path.hasPrefix("/") {
        return true
    }
    if path.hasPrefix("~/") || path == "~" {
        return true
    }
    return path.split(separator: "/", omittingEmptySubsequences: false).contains { $0 == ".." || $0.isEmpty }
}

enum AtomicStateFile {
    static func write(_ data: Data, to destination: URL, directory: URL) throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try setMode(directory, 0o700)
        let temporary = directory.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = temporary.withUnsafeFileSystemRepresentation { pointer -> Int32 in
            guard let pointer else { return -1 }
            return Darwin.open(pointer, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
        }
        if fd < 0 {
            throw DeploymentPathError.io("open temporary failed: \(String(cString: strerror(errno)))")
        }
        var openFD: Int32? = fd
        defer {
            if let openFD {
                _ = Darwin.close(openFD)
            }
            if FileManager.default.fileExists(atPath: temporary.path) {
                _ = Darwin.unlink(temporary.path)
            }
        }
        try writeAll(fd, data)
        if Darwin.fsync(fd) != 0 {
            throw DeploymentPathError.io("fsync failed: \(String(cString: strerror(errno)))")
        }
        if Darwin.close(fd) != 0 {
            openFD = nil
            throw DeploymentPathError.io("close failed: \(String(cString: strerror(errno)))")
        }
        openFD = nil
        if Darwin.rename(temporary.path, destination.path) != 0 {
            throw DeploymentPathError.io("rename failed: \(String(cString: strerror(errno)))")
        }
        try setMode(destination, 0o600)
    }

    static func read(_ url: URL) throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        } catch {
            let ns = error as NSError
            if ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoSuchFileError {
                return nil
            }
            if ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOENT) {
                return nil
            }
            throw DeploymentPathError.io(error.localizedDescription)
        }
    }

    private static func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let wrote = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                if wrote < 0 {
                    if errno == EINTR { continue }
                    throw DeploymentPathError.io("write failed: \(String(cString: strerror(errno)))")
                }
                offset += wrote
            }
        }
    }

    private static func setMode(_ url: URL, _ mode: mode_t) throws {
        if Darwin.chmod(url.path, mode) != 0 {
            throw DeploymentPathError.io("chmod failed: \(String(cString: strerror(errno)))")
        }
    }
}

@_silgen_name("flock")
private func agentHubFlock(_ fd: Int32, _ operation: Int32) -> Int32

public enum DeploymentLockError: Error, Equatable, Sendable {
    case busy
    case io(String)
}

/// Cross-process lock for GUI, CLI, and helper. A non-blocking second acquire fails.
public final class DeploymentLock: @unchecked Sendable {
    private var fd: Int32

    public static func acquire(directory: URL) throws -> DeploymentLock {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let url = directory.appendingPathComponent("deployment.lock")
        let fd = url.withUnsafeFileSystemRepresentation { pointer -> Int32 in
            guard let pointer else { return -1 }
            return Darwin.open(pointer, O_CREAT | O_RDWR | O_CLOEXEC, mode_t(0o600))
        }
        if fd < 0 {
            throw DeploymentLockError.io(String(cString: strerror(errno)))
        }
        if agentHubFlock(fd, LOCK_EX | LOCK_NB) != 0 {
            _ = Darwin.close(fd)
            throw DeploymentLockError.busy
        }
        return DeploymentLock(fd: fd)
    }

    private init(fd: Int32) {
        self.fd = fd
    }

    public func release() {
        if fd >= 0 {
            _ = agentHubFlock(fd, LOCK_UN)
            _ = Darwin.close(fd)
            fd = -1
        }
    }

    deinit {
        release()
    }
}
