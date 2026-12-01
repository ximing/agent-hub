import Darwin
import Foundation

/// A checkout of a server project on this Mac. The directory stays local and is never uploaded.
public struct LocalCheckout: Codable, Equatable, Sendable {
    public var deviceProjectID: String
    public var projectID: String
    public var localInstanceID: String
    public var directoryPath: String

    public init(deviceProjectID: String, projectID: String, localInstanceID: String, directoryPath: String) {
        self.deviceProjectID = deviceProjectID
        self.projectID = projectID
        self.localInstanceID = localInstanceID
        self.directoryPath = directoryPath
    }
}

/// Remembers which folder on this Mac belongs to a server project. Paths are not sent to the server.
public struct LocalCheckoutStore: Sendable {
    public enum StoreError: Error, Equatable {
        case corrupt
        /// A symlink or non-regular file was left in place.
        case unsafe
        case unreadable
    }

    private struct FileBody: Codable {
        var checkouts: [LocalCheckout]
    }

    private let fileURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(directory: URL) {
        fileURL = directory.appendingPathComponent("checkouts.json", isDirectory: false)
    }

    public static func applicationSupport() -> LocalCheckoutStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return LocalCheckoutStore(directory: base.appendingPathComponent("AgentHub", isDirectory: true))
    }

    public func checkouts() throws -> [LocalCheckout] {
        try loadUnlocked().checkouts
    }

    /// The latest remembered folder for this project, if this Mac has one.
    public func checkout(projectID: String) throws -> LocalCheckout? {
        try loadUnlocked().checkouts.last { $0.projectID == projectID }
    }

    /// Replaces any record with the same deviceProjectID. The read and write share one file lock.
    public func remember(_ checkout: LocalCheckout) throws {
        guard !checkout.deviceProjectID.isEmpty, !checkout.projectID.isEmpty,
              !checkout.localInstanceID.isEmpty, !checkout.directoryPath.isEmpty
        else { throw StoreError.corrupt }
        let directory = fileURL.deletingLastPathComponent()
        try prepareDirectory(directory)
        let lock = try CheckoutFileLock.acquire(directory: directory)
        defer { lock.release() }
        var body = try loadUnlocked()
        body.checkouts.removeAll { $0.deviceProjectID == checkout.deviceProjectID }
        body.checkouts.append(checkout)
        try saveUnlocked(body)
    }

    private func loadUnlocked() throws -> FileBody {
        var info = stat()
        var listed: Int32 = -1
        var errorCode: Int32 = 0
        fileURL.path.withCString { pointer in
            listed = lstat(pointer, &info)
            errorCode = errno
        }
        if listed != 0 {
            if errorCode == ENOENT { return FileBody(checkouts: []) }
            throw StoreError.unreadable
        }
        let kind = mode_t(info.st_mode) & S_IFMT
        if kind == S_IFLNK || kind != S_IFREG { throw StoreError.unsafe }
        let opened = fileURL.path.withCString { Darwin.open($0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC) }
        if opened < 0 { throw errno == ELOOP ? StoreError.unsafe : StoreError.unreadable }
        defer { _ = Darwin.close(opened) }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(opened, raw.baseAddress, raw.count)
            }
            if count < 0 {
                if errno == EINTR { continue }
                throw StoreError.unreadable
            }
            if count == 0 { break }
            data.append(buffer, count: count)
            if data.count > 1_048_576 { throw StoreError.corrupt }
        }
        do {
            let body = try decoder.decode(FileBody.self, from: data)
            if body.checkouts.contains(where: {
                $0.deviceProjectID.isEmpty || $0.projectID.isEmpty || $0.localInstanceID.isEmpty || $0.directoryPath.isEmpty
            }) {
                throw StoreError.corrupt
            }
            return body
        } catch is StoreError {
            throw StoreError.corrupt
        } catch {
            throw StoreError.corrupt
        }
    }

    private func saveUnlocked(_ body: FileBody) throws {
        try rejectExistingSymlink(fileURL)
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(body)
        let directory = fileURL.deletingLastPathComponent()
        let temporary = directory.appendingPathComponent(".tmp-checkouts-\(UUID().uuidString)")
        let opened = temporary.path.withCString { Darwin.open($0, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600)) }
        if opened < 0 { throw StoreError.unreadable }
        var failed = false
        do {
            try writeAll(opened, data)
            if fsync(opened) != 0 { throw StoreError.unreadable }
            if Darwin.fchmod(opened, mode_t(0o600)) != 0 { throw StoreError.unreadable }
        } catch {
            failed = true
            _ = Darwin.close(opened)
            _ = unlink(temporary.path)
            throw error
        }
        if !failed { _ = Darwin.close(opened) }
        if Darwin.rename(temporary.path, fileURL.path) != 0 {
            _ = unlink(temporary.path)
            throw StoreError.unreadable
        }
        if Darwin.chmod(fileURL.path, mode_t(0o600)) != 0 { throw StoreError.unreadable }
    }

    /// Creates a private directory. An existing writable directory is tightened to 0700.
    /// A directory the process cannot write is left unchanged so the caller can report a local failure.
    private func prepareDirectory(_ directory: URL) throws {
        var info = stat()
        var listed: Int32 = -1
        var errorCode: Int32 = 0
        directory.path.withCString { pointer in
            listed = lstat(pointer, &info)
            errorCode = errno
        }
        if listed != 0 {
            if errorCode != ENOENT { throw StoreError.unreadable }
            try FileManager.default.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
            if Darwin.mkdir(directory.path, mode_t(0o700)) != 0 { throw StoreError.unreadable }
            if Darwin.chmod(directory.path, mode_t(0o700)) != 0 { throw StoreError.unreadable }
            return
        }
        let kind = mode_t(info.st_mode) & S_IFMT
        if kind == S_IFLNK || kind != S_IFDIR { throw StoreError.unsafe }
        let writable = directory.path.withCString { Darwin.access($0, W_OK) } == 0
        if !writable { return }
        if mode_t(info.st_mode) & mode_t(0o077) != 0 {
            if Darwin.chmod(directory.path, mode_t(0o700)) != 0 { throw StoreError.unreadable }
        }
    }

    private func rejectExistingSymlink(_ file: URL) throws {
        var info = stat()
        var listed: Int32 = -1
        file.path.withCString { listed = lstat($0, &info) }
        if listed != 0 { return }
        let kind = mode_t(info.st_mode) & S_IFMT
        if kind == S_IFLNK || kind != S_IFREG { throw StoreError.unsafe }
    }

    private func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let wrote = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                if wrote < 0 {
                    if errno == EINTR { continue }
                    throw StoreError.unreadable
                }
                offset += wrote
            }
        }
    }
}

/// Short lock around checkout read-modify-write. It is not the deployment lock.
private final class CheckoutFileLock {
    private var fd: Int32

    static func acquire(directory: URL) throws -> CheckoutFileLock {
        let url = directory.appendingPathComponent(".checkouts.lock")
        let fd = url.path.withCString { Darwin.open($0, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600)) }
        if fd < 0 { throw errno == ELOOP ? LocalCheckoutStore.StoreError.unsafe : LocalCheckoutStore.StoreError.unreadable }
        while flock(fd, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            _ = Darwin.close(fd)
            throw LocalCheckoutStore.StoreError.unreadable
        }
        if Darwin.fchmod(fd, mode_t(0o600)) != 0 {
            _ = flock(fd, LOCK_UN)
            _ = Darwin.close(fd)
            throw LocalCheckoutStore.StoreError.unreadable
        }
        return CheckoutFileLock(fd: fd)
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
