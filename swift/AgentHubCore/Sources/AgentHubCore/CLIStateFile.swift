import Darwin
import Foundation

/// Shared read/write rules for CLI config and account selection. Missing files stay missing.
enum CLIStateFile {
    static let maxBytes = 65_536
    static let lockName = ".cli-state.lock"

    static func read(_ file: URL) throws -> Data? {
        var info = stat()
        var listed: Int32 = -1
        var errorCode: Int32 = 0
        file.path.withCString { pointer in
            listed = lstat(pointer, &info)
            errorCode = errno
        }
        if listed != 0 {
            if errorCode == ENOENT { return nil }
            throw CLIConfigurationError.unreadable
        }
        let kind = mode_t(info.st_mode) & S_IFMT
        if kind == S_IFLNK || kind != S_IFREG { throw CLIConfigurationError.unsafeLocation }
        if mode_t(info.st_mode) & mode_t(0o077) != 0 { throw CLIConfigurationError.unsafePermissions }
        if info.st_size < 0 || info.st_size > maxBytes { throw CLIConfigurationError.corrupt }
        let opened = openNoFollow(file, flags: O_RDONLY | O_CLOEXEC)
        if opened < 0 {
            throw errno == ELOOP ? CLIConfigurationError.unsafeLocation : CLIConfigurationError.unreadable
        }
        defer { _ = close(opened) }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(opened, raw.baseAddress, raw.count)
            }
            if count < 0 {
                if errno == EINTR { continue }
                throw CLIConfigurationError.unreadable
            }
            if count == 0 { break }
            data.append(buffer, count: count)
            if data.count > maxBytes { throw CLIConfigurationError.corrupt }
        }
        return data
    }

    /// `missing` does not create the directory. `ready` is a private directory the caller may lock.
    enum DirectoryState {
        case missing
        case ready
    }

    static func directoryState(_ directory: URL) throws -> DirectoryState {
        var info = stat()
        var listed: Int32 = -1
        var errorCode: Int32 = 0
        directory.path.withCString { pointer in
            listed = lstat(pointer, &info)
            errorCode = errno
        }
        if listed != 0 {
            if errorCode == ENOENT { return .missing }
            throw CLIConfigurationError.unreadable
        }
        let kind = mode_t(info.st_mode) & S_IFMT
        if kind == S_IFLNK || kind != S_IFDIR { throw CLIConfigurationError.unsafeLocation }
        if mode_t(info.st_mode) & mode_t(0o077) != 0 { throw CLIConfigurationError.unsafePermissions }
        return .ready
    }

    static func writeAtomically(_ data: Data, to file: URL) throws {
        if data.count > maxBytes { throw CLIConfigurationError.corrupt }
        let directory = file.deletingLastPathComponent()
        try ensurePrivateDirectory(directory)
        let lock = try CLIStateLock.acquire(directory: directory)
        defer { lock.release() }
        try writeUnlocked(data, to: file)
    }

    /// Caller holds `CLIStateLock` for the parent directory.
    static func writeUnlocked(_ data: Data, to file: URL) throws {
        if data.count > maxBytes { throw CLIConfigurationError.corrupt }
        let directory = file.deletingLastPathComponent()
        try rejectExistingSymlink(file)
        let temporary = directory.appendingPathComponent(".tmp-\(UUID().uuidString)")
        let opened = openNoFollow(temporary, flags: O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, mode: mode_t(StatePaths.fileMode))
        if opened < 0 {
            throw CLIConfigurationError.unreadable
        }
        var writeFailed = false
        do {
            try writeAll(opened, data)
            if fsync(opened) != 0 { throw CLIConfigurationError.unreadable }
            if Darwin.fchmod(opened, mode_t(StatePaths.fileMode)) != 0 { throw CLIConfigurationError.unreadable }
        } catch {
            writeFailed = true
            _ = close(opened)
            _ = unlink(temporary.path)
            throw error
        }
        if !writeFailed { _ = close(opened) }
        if Darwin.rename(temporary.path, file.path) != 0 {
            _ = unlink(temporary.path)
            throw CLIConfigurationError.unreadable
        }
        if Darwin.chmod(file.path, mode_t(StatePaths.fileMode)) != 0 {
            throw CLIConfigurationError.unsafePermissions
        }
    }

    /// Missing is success. A symlink is refused and left in place.
    static func removeRegularFile(_ file: URL) throws {
        var info = stat()
        var listed: Int32 = -1
        var errorCode: Int32 = 0
        file.path.withCString { pointer in
            listed = lstat(pointer, &info)
            errorCode = errno
        }
        if listed != 0 {
            if errorCode == ENOENT { return }
            throw CLIConfigurationError.unreadable
        }
        let kind = mode_t(info.st_mode) & S_IFMT
        if kind == S_IFLNK || kind != S_IFREG { throw CLIConfigurationError.unsafeLocation }
        let directory = file.deletingLastPathComponent()
        let lock = try CLIStateLock.acquire(directory: directory)
        defer { lock.release() }
        if Darwin.unlink(file.path) != 0, errno != ENOENT {
            throw CLIConfigurationError.unreadable
        }
    }

    static func ensurePrivateDirectory(_ directory: URL) throws {
        var info = stat()
        var listed: Int32 = -1
        var errorCode: Int32 = 0
        directory.path.withCString { pointer in
            listed = lstat(pointer, &info)
            errorCode = errno
        }
        if listed != 0 {
            if errorCode != ENOENT { throw CLIConfigurationError.unreadable }
            let parent = directory.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            if Darwin.mkdir(directory.path, mode_t(StatePaths.directoryMode)) != 0 {
                throw CLIConfigurationError.unreadable
            }
            if Darwin.chmod(directory.path, mode_t(StatePaths.directoryMode)) != 0 {
                throw CLIConfigurationError.unsafePermissions
            }
            return
        }
        let kind = mode_t(info.st_mode) & S_IFMT
        if kind == S_IFLNK || kind != S_IFDIR { throw CLIConfigurationError.unsafeLocation }
        if mode_t(info.st_mode) & mode_t(0o077) != 0 { throw CLIConfigurationError.unsafePermissions }
    }

    private static func rejectExistingSymlink(_ file: URL) throws {
        var info = stat()
        var listed: Int32 = -1
        file.path.withCString { pointer in
            listed = lstat(pointer, &info)
        }
        if listed != 0 { return }
        let kind = mode_t(info.st_mode) & S_IFMT
        if kind == S_IFLNK || kind != S_IFREG { throw CLIConfigurationError.unsafeLocation }
    }

    private static func openNoFollow(_ file: URL, flags: Int32, mode: mode_t = 0) -> Int32 {
        file.path.withCString { pointer in
            Darwin.open(pointer, flags | O_NOFOLLOW, mode)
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
                    throw CLIConfigurationError.unreadable
                }
                offset += wrote
            }
        }
    }
}

/// Blocking lock for short CLI preference updates. This is not `deployment.lock`.
final class CLIStateLock {
    private var fd: Int32

    static func acquire(directory: URL) throws -> CLIStateLock {
        let directoryFD = try openPrivateDirectory(directory)
        defer { _ = Darwin.close(directoryFD) }
        let fd = try openLockFile(directoryFD)
        // Identity is the fd, not the path. A FIFO, symlink, or extra hard link is rejected
        // before flock and before fchmod, so this lock cannot change another inode's mode.
        do {
            try requireExclusiveRegularFile(fd)
        } catch {
            _ = Darwin.close(fd)
            throw error
        }
        while flock(fd, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            _ = Darwin.close(fd)
            throw CLIConfigurationError.unreadable
        }
        do {
            try requireExclusiveRegularFile(fd)
        } catch {
            _ = flock(fd, LOCK_UN)
            _ = Darwin.close(fd)
            throw error
        }
        if Darwin.fchmod(fd, mode_t(StatePaths.fileMode)) != 0 {
            _ = flock(fd, LOCK_UN)
            _ = Darwin.close(fd)
            throw CLIConfigurationError.unsafePermissions
        }
        return CLIStateLock(fd: fd)
    }

    /// Opens the directory the caller already checked. The fd's device and inode must match that lstat.
    /// A directory's link count is not 1, so this check does not require `nlink == 1`.
    private static func openPrivateDirectory(_ directory: URL) throws -> Int32 {
        var listed = stat()
        let listedResult = directory.path.withCString { pointer in lstat(pointer, &listed) }
        if listedResult != 0 { throw CLIConfigurationError.unreadable }
        if posixKind(listed.st_mode) != "directory" { throw CLIConfigurationError.unsafeLocation }
        if mode_t(listed.st_mode) & mode_t(0o077) != 0 { throw CLIConfigurationError.unsafePermissions }
        let fd = directory.path.withCString { pointer in
            Darwin.open(pointer, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        if fd < 0 {
            throw errno == ELOOP || errno == ENOTDIR ? CLIConfigurationError.unsafeLocation : CLIConfigurationError.unreadable
        }
        var opened = stat()
        guard Darwin.fstat(fd, &opened) == 0 else {
            _ = Darwin.close(fd)
            throw CLIConfigurationError.unreadable
        }
        if opened.st_dev != listed.st_dev || opened.st_ino != listed.st_ino || posixKind(opened.st_mode) != "directory" || opened.st_uid != geteuid() {
            _ = Darwin.close(fd)
            throw CLIConfigurationError.unsafeLocation
        }
        if mode_t(opened.st_mode) & mode_t(0o077) != 0 {
            _ = Darwin.close(fd)
            throw CLIConfigurationError.unsafePermissions
        }
        return fd
    }

    /// Darwin returns `ENOENT` from `openat(O_CREAT|O_NOFOLLOW)` when another process creates this name in the same window.
    private static func openLockFile(_ directoryFD: Int32) throws -> Int32 {
        let createFlags = O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        let existingFlags = O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        var last = errno
        for _ in 0..<8 {
            let opened = CLIStateFile.lockName.withCString { name in
                openat(directoryFD, name, createFlags, mode_t(StatePaths.fileMode))
            }
            if opened >= 0 { return opened }
            let error = errno
            last = error
            if error == EINTR || error == ENOENT { continue }
            if error == ELOOP || error == EISDIR || error == ENXIO { throw CLIConfigurationError.unsafeLocation }
            if error == EEXIST {
                let existing = CLIStateFile.lockName.withCString { name in
                    openat(directoryFD, name, existingFlags)
                }
                if existing >= 0 { return existing }
                let again = errno
                last = again
                if again == ENOENT || again == EINTR { continue }
                if again == ELOOP || again == EISDIR || again == ENXIO { throw CLIConfigurationError.unsafeLocation }
            }
            break
        }
        if last == ELOOP || last == EISDIR || last == ENXIO { throw CLIConfigurationError.unsafeLocation }
        throw CLIConfigurationError.unreadable
    }

    private static func requireExclusiveRegularFile(_ fd: Int32) throws {
        var stamp = stat()
        guard Darwin.fstat(fd, &stamp) == 0 else { throw CLIConfigurationError.unreadable }
        guard posixKind(stamp.st_mode) == "file", stamp.st_uid == geteuid(), stamp.st_nlink == 1 else {
            throw CLIConfigurationError.unsafeLocation
        }
    }

    private init(fd: Int32) { self.fd = fd }

    func release() {
        if fd >= 0 {
            _ = flock(fd, LOCK_UN)
            _ = Darwin.close(fd)
            fd = -1
        }
    }
}
