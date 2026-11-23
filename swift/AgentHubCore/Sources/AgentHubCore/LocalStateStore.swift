import AgentHubContract
import Darwin
import Foundation

public enum LocalStateRecoveryReason: String, Equatable, Sendable {
    case missing
    case corrupt
}

public enum ManifestLoad: Equatable, Sendable {
    case ready(InstallManifest)
    /// Missing or damaged manifest. This is not an empty install list.
    case recoveryRequired(LocalStateRecoveryReason)
}

public enum JournalLoad: Equatable, Sendable {
    case ready(LocalJournal)
    case recoveryRequired(LocalStateRecoveryReason)
}

public enum LocalStateError: Error, Equatable, Sendable {
    case io(String)
    case invalidGeneration(String)
    case invalidSchemaVersion(Int)
}

public struct InstallRecord: Codable, Equatable, Sendable {
    public var logicalRoot: String
    public var relativePath: String
    public var revisionId: String
    public var contentDigest: String
    /// Decimal string. Not an integer, so values past 2^63-1 survive.
    public var generation: String
    public var ownerIds: [String]
    /// Owner id → decimal generation. Empty for records written before this field existed.
    public var ownerGenerations: [String: String]
    public var managementState: String
    public var discoveryState: String
    public var discoverySource: String?
    public var runtimeState: String
    public var unboundOwnerIds: [String]

    public init(
        logicalRoot: String,
        relativePath: String,
        revisionId: String,
        contentDigest: String,
        generation: String,
        ownerIds: [String],
        ownerGenerations: [String: String] = [:],
        managementState: String = "bound",
        discoveryState: String = "unknown",
        discoverySource: String? = nil,
        runtimeState: String = "notVerified",
        unboundOwnerIds: [String] = []
    ) {
        self.logicalRoot = logicalRoot
        self.relativePath = relativePath
        self.revisionId = revisionId
        self.contentDigest = contentDigest
        self.generation = generation
        self.ownerIds = ownerIds
        self.ownerGenerations = ownerGenerations
        self.managementState = managementState
        self.discoveryState = discoveryState
        self.discoverySource = discoverySource
        self.runtimeState = runtimeState
        self.unboundOwnerIds = unboundOwnerIds
    }
}

public struct InstallManifest: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var entries: [InstallRecord]

    public init(entries: [InstallRecord], schemaVersion: Int = InstallManifest.currentSchemaVersion) {
        self.schemaVersion = schemaVersion
        self.entries = entries
    }
}

public struct JournalRecord: Codable, Equatable, Sendable {
    public var id: String
    public var phase: String
    public var planId: String?
    public var generation: String?

    public init(id: String, phase: String, planId: String?, generation: String?) {
        self.id = id
        self.phase = phase
        self.planId = planId
        self.generation = generation
    }
}

public struct LocalJournal: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var records: [JournalRecord]

    public init(records: [JournalRecord], schemaVersion: Int = LocalJournal.currentSchemaVersion) {
        self.schemaVersion = schemaVersion
        self.records = records
    }
}

/// Install manifest and journal for one caller-supplied directory.
/// Records only: paths inside the JSON are not opened, and this type does not deploy agent files.
/// Serialization is in-process. Cross-process locking is not implemented here.
public actor LocalStateStore {
    public static let manifestFileName = "install-manifest.json"
    public static let journalFileName = "journal.json"

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public func readManifest() throws -> ManifestLoad {
        switch try load(InstallManifest.self, named: Self.manifestFileName, validate: validateManifest) {
        case .missing:
            return .recoveryRequired(.missing)
        case .corrupt:
            return .recoveryRequired(.corrupt)
        case let .value(manifest):
            return .ready(manifest)
        }
    }

    public func readJournal() throws -> JournalLoad {
        switch try load(LocalJournal.self, named: Self.journalFileName, validate: validateJournal) {
        case .missing:
            return .recoveryRequired(.missing)
        case .corrupt:
            return .recoveryRequired(.corrupt)
        case let .value(journal):
            return .ready(journal)
        }
    }

    public func writeManifest(_ manifest: InstallManifest) throws {
        try validateManifestForWrite(manifest)
        try atomicWrite(encode(manifest), named: Self.manifestFileName)
    }

    public func writeJournal(_ journal: LocalJournal) throws {
        try validateJournalForWrite(journal)
        try atomicWrite(encode(journal), named: Self.journalFileName)
    }

    private enum Loaded<T> {
        case missing
        case corrupt
        case value(T)
    }

    private func load<T: Decodable>(_ type: T.Type, named name: String, validate: (T) -> Bool) throws -> Loaded<T> {
        let url = directory.appendingPathComponent(name)
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .missing
        } catch {
            let ns = error as NSError
            if ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoSuchFileError {
                return .missing
            }
            if ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOENT) {
                return .missing
            }
            throw LocalStateError.io("read \(name) failed: \(error.localizedDescription)")
        }
        guard let decoded = try? JSONDecoder().decode(type, from: data), validate(decoded) else {
            return .corrupt
        }
        return .value(decoded)
    }

    private func atomicWrite(_ data: Data, named name: String) throws {
        try prepareDirectory()
        let destination = directory.appendingPathComponent(name)
        let temporary = directory.appendingPathComponent(".\(name).\(UUID().uuidString).tmp")
        let fd = temporary.withUnsafeFileSystemRepresentation { pointer -> Int32 in
            guard let pointer else { return -1 }
            return Darwin.open(pointer, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
        }
        if fd < 0 {
            throw LocalStateError.io("open temporary \(name) failed: \(errnoString())")
        }
        var openFD: Int32? = fd
        defer {
            if let openFD {
                _ = Darwin.close(openFD)
            }
            if FileManager.default.fileExists(atPath: temporary.path) {
                unlink(temporary)
            }
        }
        try writeAll(fd, data)
        if Darwin.fsync(fd) != 0 {
            throw LocalStateError.io("fsync \(name) failed: \(errnoString())")
        }
        if Darwin.close(fd) != 0 {
            openFD = nil
            throw LocalStateError.io("close \(name) failed: \(errnoString())")
        }
        openFD = nil
        if renameFile(temporary, destination) != 0 {
            throw LocalStateError.io("rename \(name) failed: \(errnoString())")
        }
        try setPOSIXMode(destination, 0o600)
        try fsyncDirectory()
    }

    private func prepareDirectory() throws {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory) {
            if !isDirectory.boolValue {
                throw LocalStateError.io("state path is not a directory")
            }
        } else {
            do {
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            } catch {
                throw LocalStateError.io("create state directory failed: \(error.localizedDescription)")
            }
        }
        try setPOSIXMode(directory, 0o700)
    }

    private func fsyncDirectory() throws {
        let fd = directory.withUnsafeFileSystemRepresentation { pointer -> Int32 in
            guard let pointer else { return -1 }
            return Darwin.open(pointer, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        }
        if fd < 0 {
            throw LocalStateError.io("open state directory failed: \(errnoString())")
        }
        defer { _ = Darwin.close(fd) }
        if Darwin.fsync(fd) != 0 {
            throw LocalStateError.io("fsync state directory failed: \(errnoString())")
        }
    }

    private func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do {
            return try encoder.encode(value)
        } catch {
            throw LocalStateError.io("encode failed: \(error.localizedDescription)")
        }
    }
}

private func validateManifest(_ manifest: InstallManifest) -> Bool {
    guard manifest.schemaVersion == InstallManifest.currentSchemaVersion else { return false }
    return manifest.entries.allSatisfy { entry in
        DecimalString.isValid(entry.generation) && entry.ownerGenerations.values.allSatisfy(DecimalString.isValid)
    }
}

private func validateJournal(_ journal: LocalJournal) -> Bool {
    guard journal.schemaVersion == LocalJournal.currentSchemaVersion else { return false }
    return journal.records.allSatisfy { record in
        guard let generation = record.generation else { return true }
        return DecimalString.isValid(generation)
    }
}

private func validateManifestForWrite(_ manifest: InstallManifest) throws {
    guard manifest.schemaVersion == InstallManifest.currentSchemaVersion else {
        throw LocalStateError.invalidSchemaVersion(manifest.schemaVersion)
    }
    for entry in manifest.entries {
        if !DecimalString.isValid(entry.generation) {
            throw LocalStateError.invalidGeneration(entry.generation)
        }
        for generation in entry.ownerGenerations.values where !DecimalString.isValid(generation) {
            throw LocalStateError.invalidGeneration(generation)
        }
    }
}

private func validateJournalForWrite(_ journal: LocalJournal) throws {
    guard journal.schemaVersion == LocalJournal.currentSchemaVersion else {
        throw LocalStateError.invalidSchemaVersion(journal.schemaVersion)
    }
    for record in journal.records {
        if let generation = record.generation, !DecimalString.isValid(generation) {
            throw LocalStateError.invalidGeneration(generation)
        }
    }
}

private func writeAll(_ fd: Int32, _ data: Data) throws {
    try data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var offset = 0
        while offset < raw.count {
            let wrote = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
            if wrote < 0 {
                if errno == EINTR { continue }
                throw LocalStateError.io("write failed: \(errnoString())")
            }
            if wrote == 0 {
                throw LocalStateError.io("short write")
            }
            offset += wrote
        }
    }
}

private func setPOSIXMode(_ url: URL, _ mode: mode_t) throws {
    let result = url.withUnsafeFileSystemRepresentation { pointer -> Int32 in
        guard let pointer else { return -1 }
        return Darwin.chmod(pointer, mode)
    }
    if result != 0 {
        throw LocalStateError.io("chmod failed: \(errnoString())")
    }
}

private func renameFile(_ source: URL, _ destination: URL) -> Int32 {
    source.withUnsafeFileSystemRepresentation { sourcePointer -> Int32 in
        guard let sourcePointer else { return -1 }
        return destination.withUnsafeFileSystemRepresentation { destinationPointer -> Int32 in
            guard let destinationPointer else { return -1 }
            return Darwin.rename(sourcePointer, destinationPointer)
        }
    }
}

private func unlink(_ url: URL) {
    _ = url.withUnsafeFileSystemRepresentation { pointer -> Int32 in
        guard let pointer else { return -1 }
        return Darwin.unlink(pointer)
    }
}

private func errnoString() -> String {
    String(cString: strerror(errno))
}
