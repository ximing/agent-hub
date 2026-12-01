import Darwin
import Foundation

public struct ActivityReport: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var mode: String
    public var rounds: Int
    public var cancelled: Bool
    public var stopReason: String?
    public var daemonInstalled: Bool
    public var readsOtherProcessMemory: Bool
    public var items: [SyncLaneItem]
    public var itemsTruncated: Bool
    public var completed: Int
    public var skipped: Int
    public var failed: Int
    public var pending: Int
    public var wrote: Int
    public var exitCode: Int32
    public var succeeded: Bool
    public var blockingErrorCode: String?
    public var blockingMessage: String?

    public init(schemaVersion: Int = 1, mode: String, rounds: Int, cancelled: Bool, stopReason: String?, items: [SyncLaneItem],
                itemsTruncated: Bool = false, completed: Int = 0, skipped: Int = 0, failed: Int = 0, pending: Int = 0, wrote: Int = 0,
                exitCode: Int32 = 0, succeeded: Bool = false, blockingErrorCode: String? = nil, blockingMessage: String? = nil) {
        self.schemaVersion = schemaVersion
        self.mode = mode
        self.rounds = rounds
        self.cancelled = cancelled
        self.stopReason = stopReason
        self.daemonInstalled = false
        self.readsOtherProcessMemory = false
        self.items = items
        self.itemsTruncated = itemsTruncated
        self.completed = completed
        self.skipped = skipped
        self.failed = failed
        self.pending = pending
        self.wrote = wrote
        self.exitCode = exitCode
        self.succeeded = succeeded
        self.blockingErrorCode = blockingErrorCode
        self.blockingMessage = blockingMessage
    }

    public init(schedule report: SyncScheduleReport) {
        self.init(mode: report.mode, rounds: report.rounds, cancelled: report.cancelled, stopReason: report.stopReason,
                  items: report.items, itemsTruncated: report.itemsTruncated, completed: report.completed, skipped: report.skipped,
                  failed: report.failed, pending: report.pending, wrote: report.wrote, exitCode: report.exitCode, succeeded: report.succeeded,
                  blockingErrorCode: report.blockingErrorCode, blockingMessage: report.blockingMessage)
    }
}

public enum ActivityReportError: Error, Equatable, Sendable {
    case exists
    case unsafeLocation
    case unreadable
    case corrupt
    case unknownSchema
}

/// Explicit sync report. This is not another process's memory and not a server job list.
public enum ActivityReportStore {
    public static let maxBytes = 1_048_576
    fileprivate static let lockName = ".activity-report.lock"

    public static func write(_ report: ActivityReport, to file: URL, overwrite: Bool) throws {
        var stored = report
        stored.schemaVersion = 1
        stored.daemonInstalled = false
        stored.readsOtherProcessMemory = false
        stored.items = report.items.map { item in
            var copy = item
            copy.message = SyncText.redact(item.message)
            return copy
        }
        stored.stopReason = report.stopReason.map(SyncText.redact)
        stored.blockingMessage = report.blockingMessage.map(SyncText.redact)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(stored)
        if data.count > maxBytes { throw ActivityReportError.corrupt }
        try writeAtomically(data, to: file, overwrite: overwrite)
    }

    public static func read(_ file: URL) throws -> ActivityReport {
        let data = try readRegular(file)
        let decoded: ActivityReport
        do {
            decoded = try JSONDecoder().decode(ActivityReport.self, from: data)
        } catch {
            throw ActivityReportError.corrupt
        }
        guard decoded.schemaVersion == 1 else { throw ActivityReportError.unknownSchema }
        var report = decoded
        report.daemonInstalled = false
        report.readsOtherProcessMemory = false
        report.items = decoded.items.map { item in
            var copy = item
            copy.message = SyncText.redact(item.message)
            return copy
        }
        report.stopReason = decoded.stopReason.map(SyncText.redact)
        report.blockingMessage = decoded.blockingMessage.map(SyncText.redact)
        return report
    }

    private static func writeAtomically(_ data: Data, to file: URL, overwrite: Bool) throws {
        let parent = file.deletingLastPathComponent()
        try prepareParent(parent)
        let existing = try fileKind(file)
        switch existing {
        case .missing:
            break
        case .symlink, .other:
            throw ActivityReportError.unsafeLocation
        case .regular:
            if !overwrite { throw ActivityReportError.exists }
        }
        let lock = try ActivityReportLock.acquire(parent)
        defer { lock.release() }
        let confirmed = try fileKind(file)
        switch confirmed {
        case .missing:
            break
        case .symlink, .other:
            throw ActivityReportError.unsafeLocation
        case .regular:
            if !overwrite { throw ActivityReportError.exists }
        }
        let temporary = parent.appendingPathComponent(".tmp-\(UUID().uuidString)")
        let opened = openNoFollow(temporary, flags: O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, mode: mode_t(StatePaths.fileMode))
        if opened < 0 { throw ActivityReportError.unreadable }
        var failed = false
        do {
            try writeAll(opened, data)
            if fsync(opened) != 0 { throw ActivityReportError.unreadable }
            if Darwin.fchmod(opened, mode_t(StatePaths.fileMode)) != 0 { throw ActivityReportError.unreadable }
        } catch {
            failed = true
            _ = close(opened)
            _ = unlink(temporary.path)
            throw error
        }
        if !failed { _ = close(opened) }
        if case .symlink = try fileKind(file) {
            _ = unlink(temporary.path)
            throw ActivityReportError.unsafeLocation
        }
        if Darwin.rename(temporary.path, file.path) != 0 {
            _ = unlink(temporary.path)
            throw ActivityReportError.unreadable
        }
        if Darwin.chmod(file.path, mode_t(StatePaths.fileMode)) != 0 {
            throw ActivityReportError.unreadable
        }
    }

    private static func readRegular(_ file: URL) throws -> Data {
        switch try fileKind(file) {
        case .missing, .other:
            throw ActivityReportError.unreadable
        case .symlink:
            throw ActivityReportError.unsafeLocation
        case .regular(let mode, let size):
            if mode & 0o077 != 0 { throw ActivityReportError.unsafeLocation }
            if size < 0 || size > maxBytes { throw ActivityReportError.corrupt }
            let opened = openNoFollow(file, flags: O_RDONLY | O_CLOEXEC)
            if opened < 0 { throw errno == ELOOP ? ActivityReportError.unsafeLocation : ActivityReportError.unreadable }
            defer { _ = close(opened) }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = buffer.withUnsafeMutableBytes { raw in
                    Darwin.read(opened, raw.baseAddress, raw.count)
                }
                if count < 0 {
                    if errno == EINTR { continue }
                    throw ActivityReportError.unreadable
                }
                if count == 0 { break }
                data.append(buffer, count: count)
                if data.count > maxBytes { throw ActivityReportError.corrupt }
            }
            return data
        }
    }

    private enum Kind {
        case missing
        case symlink
        case other
        case regular(mode: mode_t, size: off_t)
    }

    private static func fileKind(_ file: URL) throws -> Kind {
        var info = stat()
        var listed: Int32 = -1
        var errorCode: Int32 = 0
        file.path.withCString { pointer in
            listed = lstat(pointer, &info)
            errorCode = errno
        }
        if listed != 0 {
            if errorCode == ENOENT { return .missing }
            throw ActivityReportError.unreadable
        }
        let kind = mode_t(info.st_mode) & S_IFMT
        if kind == S_IFLNK { return .symlink }
        if kind != S_IFREG { return .other }
        return .regular(mode: mode_t(info.st_mode), size: info.st_size)
    }

    private static func prepareParent(_ directory: URL) throws {
        var info = stat()
        var listed: Int32 = -1
        var errorCode: Int32 = 0
        directory.path.withCString { pointer in
            listed = lstat(pointer, &info)
            errorCode = errno
        }
        if listed == 0 {
            let kind = mode_t(info.st_mode) & S_IFMT
            if kind == S_IFLNK || kind != S_IFDIR { throw ActivityReportError.unsafeLocation }
            return
        }
        if errorCode != ENOENT { throw ActivityReportError.unreadable }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw ActivityReportError.unreadable
        }
        if Darwin.chmod(directory.path, mode_t(StatePaths.directoryMode)) != 0 {
            throw ActivityReportError.unreadable
        }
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
                    throw ActivityReportError.unreadable
                }
                offset += wrote
            }
        }
    }
}

private final class ActivityReportLock {
    private var fd: Int32

    static func acquire(_ directory: URL) throws -> ActivityReportLock {
        let url = directory.appendingPathComponent(ActivityReportStore.lockName)
        let fd = url.path.withCString { pointer in
            Darwin.open(pointer, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, mode_t(StatePaths.fileMode))
        }
        if fd < 0 { throw errno == ELOOP ? ActivityReportError.unsafeLocation : ActivityReportError.unreadable }
        while flock(fd, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            _ = Darwin.close(fd)
            throw ActivityReportError.unreadable
        }
        return ActivityReportLock(fd: fd)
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
