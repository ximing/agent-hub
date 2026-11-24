import CryptoKit
import Darwin
import FileBackendC
import Foundation

enum CryptoSHA256 {
    static func hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Hashes from the current offset to EOF without closing or rewinding the fd.
    /// Deliberately ignores Task cancellation: commit/recover may already have
    /// preserved or published an inode and must return their journal outcome.
    /// The read seam permits deterministic EINTR/error tests without shared fds.
    static func hex(
        fd: Int32,
        readBytes: (Int32, UnsafeMutableRawPointer?, Int) -> Int = Syscall.readBytes
    ) throws -> String {
        var digest = SHA256()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { readBytes(fd, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                throw POSIX.io("read hash")
            }
            if count == 0 { break }
            buffer.withUnsafeBytes {
                digest.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[..<count]))
            }
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

enum Syscall {
    static func openPath(_ path: String, _ flags: Int32) -> Int32 {
        path.withCString { Darwin.open($0, flags) }
    }

    static func readBytes(_ fd: Int32, _ buffer: UnsafeMutableRawPointer?, _ count: Int) -> Int {
        Darwin.read(fd, buffer, count)
    }

    static func path(of fd: Int32) throws -> String {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let rc = buffer.withUnsafeMutableBufferPointer { ptr -> Int32 in
            filebackend_getpath(fd, ptr.baseAddress, ptr.count)
        }
        try POSIX.check(rc, "F_GETPATH")
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }
}

enum POSIX {
    static let dirOpenFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
    static let fileReadFlags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC
    static let createFlags = O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC

    static func currentFlags() -> RuntimeFlags {
        RuntimeFlags(
            oExcl: O_EXCL,
            oNofollow: O_NOFOLLOW,
            oDirectory: O_DIRECTORY,
            oCloexec: O_CLOEXEC,
            oCreat: O_CREAT,
            oNofollowAny: O_NOFOLLOW_ANY,
            fFullfsync: F_FULLFSYNC,
            fGetpath: F_GETPATH,
            renameExcl: UInt32(RENAME_EXCL),
            renameSwap: UInt32(RENAME_SWAP),
            renameNofollowAny: UInt32(RENAME_NOFOLLOW_ANY),
            atSymlinkNofollow: AT_SYMLINK_NOFOLLOW
        )
    }

    static func splitRelative(_ path: String) throws -> [String] {
        if path.isEmpty || path.hasPrefix("/") || path.contains("\0") {
            throw FileBackendError(code: .preconditionFailed, message: "relative path required")
        }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if parts.isEmpty || parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) {
            throw FileBackendError(code: .preconditionFailed, message: "refusing path \(path)")
        }
        return parts
    }

    static func io(_ operation: String, errnoValue: Int32 = errno) -> FileBackendError {
        let text = String(cString: strerror(errnoValue))
        return FileBackendError(code: .io, message: "\(operation): \(text)", errnoValue: errnoValue)
    }

    static func check(_ rc: Int32, _ operation: String) throws {
        if rc < 0 {
            throw io(operation)
        }
    }

    static func fullFsync(_ fd: Int32) throws {
        if fcntl(fd, F_FULLFSYNC) == -1 {
            if fsync(fd) != 0 {
                throw io("F_FULLFSYNC/fsync")
            }
        }
    }

    static func dupCloexec(_ fd: Int32) throws -> Int32 {
        let n = fcntl(fd, F_DUPFD_CLOEXEC, 0)
        try check(n, "F_DUPFD_CLOEXEC")
        return n
    }

    static func device(_ st: stat) -> UInt64 {
        UInt64(UInt32(bitPattern: st.st_dev))
    }

    static func inode(_ st: stat) -> UInt64 {
        UInt64(st.st_ino)
    }

    static func kind(_ mode: mode_t) -> ObjectKind {
        switch mode & S_IFMT {
        case S_IFREG: return .file
        case S_IFDIR: return .directory
        case S_IFLNK: return .symlink
        default: return .other
        }
    }

    static func cStringName(_ entry: UnsafeMutablePointer<dirent>) -> String {
        withUnsafePointer(to: entry.pointee.d_name) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) {
                String(cString: $0)
            }
        }
    }

    static func fstype(_ fs: statfs) -> String {
        withUnsafeBytes(of: fs.f_fstypename) { raw in
            let bytes = raw.bindMemory(to: CChar.self)
            guard let base = bytes.baseAddress else { return "" }
            return String(cString: base)
        }
    }

    static func fsid(_ fs: statfs) -> (Int32, Int32) {
        (fs.f_fsid.val.0, fs.f_fsid.val.1)
    }

    static func volumeCaps(canonicalPath: String) throws -> (swap: Bool, excl: Bool) {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.volattr = attrgroup_t(ATTR_VOL_CAPABILITIES)
        var buffer = CapsBuffer()
        let rc = canonicalPath.withCString { path in
            withUnsafeMutablePointer(to: &buffer) { ptr in
                getattrlist(path, &list, ptr, MemoryLayout<CapsBuffer>.size, 0)
            }
        }
        try check(rc, "getattrlist")
        let cap = buffer.caps.capabilities.1
        let valid = buffer.caps.valid.1
        let swapBit = UInt32(VOL_CAP_INT_RENAME_SWAP)
        let exclBit = UInt32(VOL_CAP_INT_RENAME_EXCL)
        return (swap: (cap & swapBit) != 0 && (valid & swapBit) != 0,
                excl: (cap & exclBit) != 0 && (valid & exclBit) != 0)
    }

    static func nowString() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: Date())
    }

    static func parseDate(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.date(from: value)
    }
}

private struct CapsBuffer {
    var length: UInt32 = 0
    var caps = vol_capabilities_attr_t()
}

final class OwnedFD {
    var fd: Int32
    init(_ fd: Int32) { self.fd = fd }
    deinit {
        if fd >= 0 {
            close(fd)
        }
    }
    func take() -> Int32 {
        let value = fd
        fd = -1
        return value
    }
}
