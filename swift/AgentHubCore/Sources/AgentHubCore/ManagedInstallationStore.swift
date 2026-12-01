import AgentHubContract
import Darwin
import FileBackend
import Foundation

public actor ManagedInstallationStore {
    public nonisolated let directory: URL
    public init(directory: URL) { self.directory = directory }
    public func records(identity: ManagedInstallationIdentity? = nil) throws -> [ManagedInstallationRecord] {
        let body = try ManagedRecordFiles(directory: directory).load()
        return body.records.filter { identity == nil || $0.identity == identity }
    }
    /// Reads the ledger under the installation lock. A missing file is an empty ledger.
    /// Corrupt JSON throws and must not be treated as an empty complete list.
    public func recordsForPrune() throws -> [ManagedInstallationRecord] {
        let files = ManagedRecordFiles(directory: directory)
        let lock = try files.lock()
        defer { lock.release() }
        return try files.load().records
    }
    public func setAutomaticUpdates(id: String, identity: ManagedInstallationIdentity, enabled: Bool) throws {
        let files = ManagedRecordFiles(directory: directory), lock = try files.lock()
        defer { lock.release() }
        var body = try files.load()
        guard let index = body.records.firstIndex(where: { $0.id == id && $0.identity == identity }) else { throw ManagedInstallationError.ownershipMismatch }
        let peers = body.records.filter { $0.id != id && $0.centralEntityKey != nil && $0.centralEntityKey == body.records[index].centralEntityKey }
        try retargetContentChannel(&body.records[index], peers: peers, enabled: enabled)
        try files.save(body)
    }
    /// Converts ledger-owned legacy directories into central entities. Does not scan the rest of the home directory.
    /// A missing ledger is left missing; refresh must not create state just to look.
    public func migrateOwnedEntries() throws {
        let ledger = directory.appendingPathComponent(ManagedRecordFiles.fileName)
        guard FileManager.default.fileExists(atPath: ledger.path) else { return }
        let files = ManagedRecordFiles(directory: directory), lock = try files.lock()
        defer { lock.release() }
        var body = try files.load()
        if try migrateLegacyInstallationRecords(&body, files: files) { try files.save(body) }
    }
    public func markReceiptDelivered(id: String, identity: ManagedInstallationIdentity, planID: String) throws {
        let files = ManagedRecordFiles(directory: directory), lock = try files.lock()
        defer { lock.release() }
        var body = try files.load()
        guard let index = body.records.firstIndex(where: { $0.id == id && $0.identity == identity && $0.planID == planID }) else { return }
        body.records[index].receiptPending = false
        try files.save(body)
    }
    /// Link a successfully synchronized metadata reference after local install.
    /// This changes no installed bytes and creates no Hub installation receipt.
    public func setExternalHubAssetID(id: String, identity: ManagedInstallationIdentity, hubAssetID: String?) throws {
        guard hubAssetID == nil || Id.isValid(hubAssetID!) else { throw ManagedInstallationError.invalidIdentity }
        let files = ManagedRecordFiles(directory: directory), lock = try files.lock(); defer { lock.release() }
        var body = try files.load()
        guard let index = body.records.firstIndex(where: { $0.id == id && $0.identity == identity }),
              case .externalPlugin(let plugin, let external, let name, _, let version, let digest) = body.records[index].origin else { throw ManagedInstallationError.ownershipMismatch }
        body.records[index].origin = .externalPlugin(pluginID: plugin, externalID: external, externalName: name,
            hubAssetID: hubAssetID, upstreamVersion: version, contentDigest: digest)
        try files.save(body)
    }
    public func hasPendingRecovery(identity: ManagedInstallationIdentity? = nil) throws -> Bool {
        let body = try ManagedRecordFiles(directory: directory).load()
        return body.pending.contains { $0.phase != "abandoned" && (identity == nil || $0.draft.identity == identity) }
            || (body.removals ?? []).contains { identity == nil || $0.record.identity == identity }
    }
}

struct ManagedRecordBody: Codable {
    var schemaVersion = 2
    var records: [ManagedInstallationRecord] = []
    var pending: [ManagedPendingInstallation] = []
    var removals: [ManagedPendingRemoval]? = nil
}

struct ManagedPendingRemoval: Codable {
    let record: ManagedInstallationRecord
    let capturedName: String
    /// Unlink the Agent entry only. The central directory is retired only when nothing else references it.
    var removesLink: Bool? = nil
}

struct ManagedPendingInstallation: Codable {
    var draft: ManagedInstallationRecord
    var initialStage: String?
    var stagedIdentity: FileIdentity?
    var backendAttemptID: String?
    var phase: String
    var manifestReferenceWasPresent: Bool? = nil
    /// Set when a legacy real directory must be moved aside before the entry becomes a symlink.
    var legacyCapturedName: String? = nil
}

struct ManagedRecordFiles {
    let directory: URL
    static let fileName = "managed-installations.json"
    func load() throws -> ManagedRecordBody {
        let root: ManagedDirectory
        do { root = try ManagedDirectory(url: directory, create: false) }
        catch ManagedInstallationError.missingTarget { return ManagedRecordBody() }
        guard let data = try root.read(Self.fileName, limit: 16_777_216) else { return ManagedRecordBody() }
        guard var body = try? JSONDecoder().decode(ManagedRecordBody.self, from: data), [1, 2, 3].contains(body.schemaVersion),
              Set(body.records.map(\.id)).count == body.records.count,
              Set(body.pending.filter { $0.phase != "abandoned" }.map { $0.draft.id }).count == body.pending.filter({ $0.phase != "abandoned" }).count else { throw ManagedInstallationError.corruptState }
        for record in body.records { try validateManagedRecord(record) }
        for pending in body.pending {
            try validateManagedRecord(pending.draft, pending: true)
            if let initial = pending.initialStage, !initial.hasPrefix(".agenthub-stage-") || initial.contains("/") { throw ManagedInstallationError.corruptState }
        }
        for removal in body.removals ?? [] {
            try validateManagedRecord(removal.record)
            guard removal.capturedName.hasPrefix(".agenthub-removed-"), !removal.capturedName.contains("/") else { throw ManagedInstallationError.corruptState }
        }
        for index in body.records.indices { body.records[index].persistedOrigin = body.records[index].origin }
        for index in body.pending.indices { body.pending[index].draft.persistedOrigin = body.pending[index].draft.origin }
        body.schemaVersion = 3
        return body
    }
    func save(_ body: ManagedRecordBody) throws {
        var body = body
        body.schemaVersion = 3
        for index in body.records.indices { body.records[index].persistedOrigin = body.records[index].origin }
        for index in body.pending.indices { body.pending[index].draft.persistedOrigin = body.pending[index].draft.origin }
        let root = try ManagedDirectory(url: directory, create: true)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try root.write(Self.fileName, data: encoder.encode(body))
    }
    func lock(blocking: Bool = false) throws -> ManagedFileLock {
        try ManagedFileLock(root: ManagedDirectory(url: directory, create: true), blocking: blocking)
    }
}

func validateManagedIdentity(_ identity: ManagedInstallationIdentity) throws {
    guard let url = URLComponents(string: identity.serviceURL), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
          url.host?.isEmpty == false, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
          Id.isValid(identity.accountID), Id.isValid(identity.deviceID) else { throw ManagedInstallationError.invalidIdentity }
}

func validateManagedRecord(_ record: ManagedInstallationRecord, pending: Bool = false) throws {
    try validateManagedIdentity(record.identity)
    let authorization = try record.authorization()
    let centralURL = record.centralEntityKey.map { centralSkillsRoot(record.homeDirectory).appendingPathComponent($0, isDirectory: true) }
    guard record.rootURL.path == authorization.rootURL.path, record.logicalRoot == authorization.logicalRoot,
          record.entityURL.path == authorization.rootURL.appendingPathComponent(record.slug).path,
          managedSlug(record.slug), !record.id.isEmpty, Id.isValid(record.assetID), Id.isValid(record.revisionID),
          Sha256Hex.isValid(record.outputDigest), !record.fileHashes.isEmpty,
          record.fileHashes.allSatisfy({ !unsafeRelative($0.key) && $0.key.split(separator: "/").allSatisfy { $0 != "." } && Sha256Hex.isValid($0.value) }),
          pending || (record.filesystemIdentity.kind == .directory && Set(record.fileIdentities.keys) == Set(record.fileHashes.keys)),
          record.centralEntityKey == nil || (centralSkillKeyIsValid(record.centralEntityKey!) && record.centralEntityURL?.path == managedCanonicalURL(centralURL!).path
            && (record.linkTarget == record.centralEntityURL?.path || (record.origin == .hubCheckout && record.linkTarget == record.checkoutAlias.path)) && CentralSkillChannel.parse(record.contentChannel) != nil
            && (pending || record.entryIdentity?.kind == .symlink)) else {
        throw ManagedInstallationError.corruptState
    }
    switch record.origin {
    case .hubCheckout:
        guard record.bindingID == nil, !record.receiptPending, record.planID.isEmpty, record.operationID.isEmpty,
              record.attemptID.isEmpty else { throw ManagedInstallationError.corruptState }
    case .hubRevision(let asset, let revision, let binding, let plan, let operation, let attempt, let owners, let group):
        guard asset == record.assetID, revision == record.revisionID, binding == record.bindingID, plan == record.planID,
              operation == record.operationID, attempt == record.attemptID, owners == record.ownerSetDigest, group == record.targetGroupID else { throw ManagedInstallationError.corruptState }
    case .externalPlugin(let plugin, let external, let name, let hub, _, let digest):
        guard PluginManifestValidator.validID(plugin), !external.isEmpty, !name.isEmpty, external.utf8.count <= 256,
              name.utf8.count <= 256, hub == nil || Id.isValid(hub!), Sha256Hex.isValid(digest), digest == record.outputDigest,
              !record.receiptPending else { throw ManagedInstallationError.corruptState }
    }
}

func managedSlug(_ slug: String) -> Bool {
    !slug.isEmpty && slug.utf8.count <= 100 && slug.first != "." && !slug.contains("/") && !slug.contains("\\")
        && slug.unicodeScalars.allSatisfy { (97...122).contains($0.value) || (48...57).contains($0.value) || $0 == "-" }
}

/// No-follow component walk. The authority is the typed local target; server paths
/// are never used here. Directory creation is limited to that selected component chain.
final class ManagedDirectory {
    let fd: Int32
    let url: URL
    let info: stat
    init(url: URL, create: Bool) throws {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.path.contains("\0") else { throw ManagedInstallationError.invalidAuthorization }
        self.url = managedCanonicalURL(url)
        var parent = Darwin.open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw ManagedInstallationError.io("open directory") }
        do {
            for part in self.url.pathComponents where part != "/" {
                guard part != ".", part != ".." else { throw ManagedInstallationError.invalidAuthorization }
                var stamp = stat()
                if fstatat(parent, part, &stamp, AT_SYMLINK_NOFOLLOW) != 0 {
                    guard errno == ENOENT else { throw ManagedInstallationError.io("inspect directory") }
                    guard create else { throw ManagedInstallationError.missingTarget }
                    guard mkdirat(parent, part, 0o700) == 0 || errno == EEXIST else { throw ManagedInstallationError.io("create directory") }
                    guard fstatat(parent, part, &stamp, AT_SYMLINK_NOFOLLOW) == 0 else { throw ManagedInstallationError.io("inspect created directory") }
                }
                guard posixKind(stamp.st_mode) == "directory" else { throw ManagedInstallationError.invalidAuthorization }
                let next = openat(parent, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard next >= 0 else { throw ManagedInstallationError.io("open selected directory") }
                var actual = stat()
                guard fstat(next, &actual) == 0, actual.st_dev == stamp.st_dev, actual.st_ino == stamp.st_ino else {
                    close(next); throw ManagedInstallationError.invalidAuthorization
                }
                close(parent); parent = next
            }
            var actual = stat()
            guard fstat(parent, &actual) == 0 else { throw ManagedInstallationError.io("inspect anchor") }
            fd = parent; info = actual
        } catch { close(parent); throw error }
    }
    deinit { close(fd) }
    func revalidate() throws {
        let current = try ManagedDirectory(url: url, create: false)
        guard current.info.st_dev == info.st_dev, current.info.st_ino == info.st_ino else { throw ManagedInstallationError.invalidAuthorization }
    }
    func read(_ name: String, limit: Int, allowHardlinks: Bool = false) throws -> Data? {
        guard !name.contains("/"), name != ".", name != ".." else { throw ManagedInstallationError.invalidAuthorization }
        try revalidate()
        let file = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if file < 0 { if errno == ENOENT { return nil }; throw ManagedInstallationError.io("read state") }
        defer { close(file) }
        var before = stat()
        guard fstat(file, &before) == 0, posixKind(before.st_mode) == "file", before.st_size <= limit,
              before.st_uid == geteuid(), before.st_mode & 0o022 == 0, (allowHardlinks || before.st_nlink == 1) else { throw ManagedInstallationError.corruptState }
        var result = Data(), bytes = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = bytes.withUnsafeMutableBytes { Darwin.read(file, $0.baseAddress, $0.count) }
            if count < 0 { if errno == EINTR { continue }; throw ManagedInstallationError.io("read state") }
            if count == 0 { break }
            guard result.count + count <= limit else { throw ManagedInstallationError.corruptState }
            result.append(bytes, count: count)
        }
        var after = stat()
        guard fstat(file, &after) == 0, after.st_size == before.st_size,
              after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec, after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec else {
            throw ManagedInstallationError.corruptState
        }
        return result
    }
    func write(_ name: String, data: Data) throws {
        guard !name.contains("/") else { throw ManagedInstallationError.invalidAuthorization }
        try revalidate()
        let temporary = ".managed-\(UUID().uuidString).tmp"
        let file = openat(fd, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw ManagedInstallationError.io("create state temporary") }
        defer { close(file); unlinkat(fd, temporary, 0) }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(file, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 { if errno == EINTR { continue }; throw ManagedInstallationError.io("write state") }
                guard count > 0 else { throw ManagedInstallationError.io("write state") }
                offset += count
            }
        }
        guard fsync(file) == 0 else { throw ManagedInstallationError.io("sync state") }
        try revalidate()
        guard renameat(fd, temporary, fd, name) == 0, fsync(fd) == 0 else { throw ManagedInstallationError.io("publish state") }
    }
}

final class ManagedFileLock {
    private var fd: Int32
    /// `blocking` waits for the installation ledger lock. Non-blocking callers still fail with `busy`.
    /// The central skill lock is a different file and is taken only after this one.
    init(root: ManagedDirectory, blocking: Bool = false) throws {
        fd = openat(root.fd, ".managed-installation.lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw ManagedInstallationError.io("open lock") }
        var stamp = stat()
        guard fstat(fd, &stamp) == 0, posixKind(stamp.st_mode) == "file", stamp.st_uid == geteuid(), stamp.st_nlink == 1 else {
            close(fd); fd = -1; throw ManagedInstallationError.invalidAuthorization
        }
        if blocking {
            while flock(fd, LOCK_EX) != 0 {
                if errno == EINTR { continue }
                close(fd); fd = -1
                throw ManagedInstallationError.io("lock installation")
            }
        } else {
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); fd = -1; throw ManagedInstallationError.busy }
        }
    }
    func release() { if fd >= 0 { _ = flock(fd, LOCK_UN); close(fd); fd = -1 } }
    deinit { release() }
}

func managedCanonicalURL(_ url: URL) -> URL {
    let path = url.standardizedFileURL.path
    for prefix in ["/var", "/tmp", "/etc"] where path == prefix || path.hasPrefix(prefix + "/") {
        if let pointer = realpath(prefix, nil) {
            let resolved = String(cString: pointer); free(pointer)
            if resolved == "/private" + prefix { return URL(fileURLWithPath: resolved + String(path.dropFirst(prefix.count))) }
        }
    }
    return URL(fileURLWithPath: path)
}
