import Darwin
import Foundation

public struct OwnershipBaseline: Codable, Equatable, Sendable {
    public var baselineId: String
    public var logicalRoot: String
    public var relativePath: String
    public var originallyPresent: Bool
    public var fileOriginallyPresent: Bool
    public var originalInputPresent: Bool
    public var originalLabelPresent: Bool
    public var originalInput: String?
    public var originalLabel: String?
    public var tableExisted: Bool
    public var originalFileSHA256: String?
    public var ownerIds: [String]
    public var digest: String
    public var createdAt: String

    public init(
        baselineId: String,
        logicalRoot: String,
        relativePath: String,
        originallyPresent: Bool,
        fileOriginallyPresent: Bool,
        originalInputPresent: Bool = false,
        originalLabelPresent: Bool = false,
        originalInput: String? = nil,
        originalLabel: String? = nil,
        tableExisted: Bool = false,
        originalFileSHA256: String? = nil,
        ownerIds: [String],
        digest: String,
        createdAt: String
    ) {
        self.baselineId = baselineId
        self.logicalRoot = logicalRoot
        self.relativePath = relativePath
        self.originallyPresent = originallyPresent
        self.fileOriginallyPresent = fileOriginallyPresent
        self.originalInputPresent = originalInputPresent
        self.originalLabelPresent = originalLabelPresent
        self.originalInput = originalInput
        self.originalLabel = originalLabel
        self.tableExisted = tableExisted
        self.originalFileSHA256 = originalFileSHA256
        self.ownerIds = ownerIds
        self.digest = digest
        self.createdAt = createdAt
    }
}

public struct TransactionPreimageRecord: Codable, Equatable, Sendable {
    public var preimageId: String
    public var attemptId: String
    public var logicalRoot: String
    public var relativePath: String
    public var phase: String
    public var digest: String
    public var capturedAt: String
    public var committed: Bool

    public init(
        preimageId: String,
        attemptId: String,
        logicalRoot: String,
        relativePath: String,
        phase: String,
        digest: String,
        capturedAt: String,
        committed: Bool
    ) {
        self.preimageId = preimageId
        self.attemptId = attemptId
        self.logicalRoot = logicalRoot
        self.relativePath = relativePath
        self.phase = phase
        self.digest = digest
        self.capturedAt = capturedAt
        self.committed = committed
    }
}

struct PendingManifestUpdate: Codable, Equatable {
    var fileBackendAttemptId: String
    var logicalRoot: String
    var relativePath: String
    var revisionId: String
    var contentDigest: String
    var generation: String
    var ownerIds: [String]
    var ownerGenerations: [String: String]
    var managementState: String
    var discoveryState: String
    var discoverySource: String?
    var runtimeState: String
    var unboundOwnerIds: [String]
}

enum BaselineLookup: Equatable {
    case none
    case one(OwnershipBaseline)
    case ambiguous
    case recoveryRequired(String)
}

struct OwnershipStore: Sendable {
    var directory: URL

    private var baselinesURL: URL { directory.appendingPathComponent("baselines.json") }
    private var preimagesURL: URL { directory.appendingPathComponent("preimages.json") }
    private var pendingURL: URL { directory.appendingPathComponent("pending-apply.json") }

    func baselines() throws -> (String?, [OwnershipBaseline]) {
        try load(baselinesURL)
    }

    func preimages() throws -> (String?, [TransactionPreimageRecord]) {
        try load(preimagesURL)
    }

    func lookup(logicalRoot: String, relativePath: String) throws -> BaselineLookup {
        let (problem, items) = try baselines()
        if let problem { return .recoveryRequired(problem) }
        let matches = items.filter { $0.logicalRoot == logicalRoot && $0.relativePath == relativePath }
        if matches.count > 1 { return .ambiguous }
        if let only = matches.first { return .one(only) }
        return .none
    }

    /// Inserts only when this path has no baseline. An existing record is returned unchanged.
    func insertBaseline(_ baseline: OwnershipBaseline) throws -> BaselineLookup {
        let (problem, items) = try baselines()
        if let problem { return .recoveryRequired(problem) }
        let matches = items.filter { $0.logicalRoot == baseline.logicalRoot && $0.relativePath == baseline.relativePath }
        if matches.count > 1 { return .ambiguous }
        if let existing = matches.first { return .one(existing) }
        try save(items + [baseline], to: baselinesURL)
        return .one(baseline)
    }

    func releaseBaseline(logicalRoot: String, relativePath: String) throws -> BaselineLookup {
        let (problem, items) = try baselines()
        if let problem { return .recoveryRequired(problem) }
        let matches = items.filter { $0.logicalRoot == logicalRoot && $0.relativePath == relativePath }
        if matches.count > 1 { return .ambiguous }
        guard matches.count == 1 else { return .none }
        let kept = items.filter { !($0.logicalRoot == logicalRoot && $0.relativePath == relativePath) }
        try save(kept, to: baselinesURL)
        return .one(matches[0])
    }

    func addPreimage(_ record: TransactionPreimageRecord) throws {
        let (problem, items) = try preimages()
        if problem != nil { return }
        try save(items + [record], to: preimagesURL)
    }

    func markPreimageCommitted(attemptId: String) throws {
        let (problem, items) = try preimages()
        if problem != nil { return }
        let updated = items.map { item -> TransactionPreimageRecord in
            guard item.attemptId == attemptId else { return item }
            var copy = item
            copy.committed = true
            copy.phase = "committed"
            return copy
        }
        try save(updated, to: preimagesURL)
    }

    /// Drops committed transaction preimages older than `ttl`. Baseline records are not in this file.
    func reapPreimages(ttl: TimeInterval, now: Date) throws -> [String] {
        let (problem, items) = try preimages()
        if problem != nil { return [] }
        var kept: [TransactionPreimageRecord] = []
        var removed: [String] = []
        for item in items {
            guard item.committed, let captured = HubTime.date(item.capturedAt) else {
                kept.append(item)
                continue
            }
            if now.timeIntervalSince(captured) >= ttl {
                removed.append(item.preimageId)
            } else {
                kept.append(item)
            }
        }
        try save(kept, to: preimagesURL)
        return removed
    }

    func pending() throws -> [PendingManifestUpdate] {
        let loaded: (String?, [PendingManifestUpdate]) = try load(pendingURL)
        if loaded.0 != nil { return [] }
        return loaded.1
    }

    func addPending(_ item: PendingManifestUpdate) throws {
        var items = try pending()
        items.removeAll { $0.fileBackendAttemptId == item.fileBackendAttemptId }
        items.append(item)
        try save(items, to: pendingURL)
    }

    func removePending(_ attemptId: String) throws {
        let items = try pending().filter { $0.fileBackendAttemptId != attemptId }
        try save(items, to: pendingURL)
    }

    func writeBaselineBlob(id: String, data: Data) throws {
        let folder = directory.appendingPathComponent("baseline-blobs", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = folder.appendingPathComponent(id)
        if FileManager.default.fileExists(atPath: url.path) {
            return
        }
        try AtomicStateFile.write(data, to: url, directory: folder)
    }

    func readBaselineBlob(id: String) throws -> Data? {
        try AtomicStateFile.read(directory.appendingPathComponent("baseline-blobs").appendingPathComponent(id))
    }

    func deleteBaselineBlob(id: String) {
        let url = directory.appendingPathComponent("baseline-blobs").appendingPathComponent(id)
        _ = Darwin.unlink(url.path)
    }

    private func load<T: Decodable>(_ url: URL) throws -> (String?, [T]) {
        guard let data = try AtomicStateFile.read(url) else { return (nil, []) }
        guard let decoded = try? JSONDecoder().decode([T].self, from: data) else {
            return ("corrupt \(url.lastPathComponent)", [])
        }
        return (nil, decoded)
    }

    private func save<T: Encodable>(_ value: [T], to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)
        try AtomicStateFile.write(data, to: url, directory: directory)
    }
}
