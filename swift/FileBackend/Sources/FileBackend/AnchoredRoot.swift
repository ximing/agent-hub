import Darwin
import Foundation

/// Directory anchor. Mutations go through this dirfd via openat/renameat/linkat.
/// The component chain is the path recorded at open, not a later F_GETPATH.
/// F_GETPATH follows a renamed parent and would hide a symlink swap.
public final class AnchoredRoot: @unchecked Sendable {
    public let canonicalPath: String
    public let rootIdentity: FileIdentity
    public let volume: VolumeIdentity
    public private(set) var capabilities: FileBackendCapabilities

    let rootFD: Int32
    let slashIdentity: ComponentIdentity
    let components: [ComponentIdentity]

    init(
        rootFD: Int32,
        canonicalPath: String,
        rootIdentity: FileIdentity,
        volume: VolumeIdentity,
        slashIdentity: ComponentIdentity,
        components: [ComponentIdentity],
        capabilities: FileBackendCapabilities
    ) {
        self.rootFD = rootFD
        self.canonicalPath = canonicalPath
        self.rootIdentity = rootIdentity
        self.volume = volume
        self.slashIdentity = slashIdentity
        self.components = components
        self.capabilities = capabilities
    }

    deinit {
        if rootFD >= 0 {
            close(rootFD)
        }
    }

    public static func open(url: URL, forceDisableAutomaticReplace: Bool = false) throws -> AnchoredRoot {
        let requested = url.path
        let fd = Syscall.openPath(requested, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        if fd < 0 {
            throw POSIX.io("open anchor")
        }
        do {
            var listed = stat()
            if lstat(requested, &listed) != 0 {
                throw POSIX.io("lstat anchor")
            }
            if POSIX.kind(listed.st_mode) == .symlink {
                throw FileBackendError(
                    code: .rootIdentityChanged,
                    message: "refusing to anchor a symlink"
                )
            }
            let live = try Self.fstatIdentity(fd)
            if live.device != POSIX.device(listed) || live.inode != POSIX.inode(listed) {
                throw FileBackendError(
                    code: .rootIdentityChanged,
                    message: "anchor path does not match the opened directory"
                )
            }
            let canonical = try Self.pathOfFD(fd)
            let walked = try Self.recordChain(canonicalPath: canonical, expecting: live)
            var fs = statfs()
            try POSIX.check(fstatfs(fd, &fs), "fstatfs")
            let (fsA, fsB) = POSIX.fsid(fs)
            let volume = VolumeIdentity(fsidA: fsA, fsidB: fsB, fstype: POSIX.fstype(fs))
            let identity = FileIdentity(
                device: live.device,
                inode: live.inode,
                fsidA: fsA,
                fsidB: fsB,
                mode: live.mode,
                linkCount: live.linkCount,
                kind: .directory
            )
            let placeholder = Self.disabledCapabilities(volume: volume, notes: ["probe pending"])
            let root = AnchoredRoot(
                rootFD: fd,
                canonicalPath: canonical,
                rootIdentity: identity,
                volume: volume,
                slashIdentity: walked.slash,
                components: walked.components,
                capabilities: placeholder
            )
            try root.ensureStateDirs()
            let probed = try root.runProbes()
            var finalCaps = probed
            finalCaps.enableAutomaticReplace = probed.probeWouldEnableAutomaticReplace && !forceDisableAutomaticReplace
            if forceDisableAutomaticReplace {
                finalCaps.probeNotes.append("forceDisableAutomaticReplace=true")
            }
            root.capabilities = finalCaps
            return root
        } catch {
            close(fd)
            throw error
        }
    }

    public func createFile(relativePath: String, bytes: Data) throws -> FileIdentity {
        guard capabilities.enableExclusiveCreate else {
            throw FileBackendError(
                code: .automaticReplaceDisabled,
                message: "exclusive create is disabled"
            )
        }
        try rejectManaged(relativePath)
        try revalidate()
        return try writeExclusive(relativePath: relativePath, bytes: bytes, mode: 0o600)
    }

    public func read(relativePath: String) throws -> Data {
        try revalidate()
        let fd = try openFile(relativePath)
        defer { close(fd) }
        return try readAll(fd)
    }

    public func fileIdentity(relativePath: String) throws -> FileIdentity {
        try revalidate()
        return try identityOf(relativePath)
    }

    public func exists(relativePath: String) throws -> Bool {
        try revalidate()
        do {
            _ = try identityOf(relativePath)
            return true
        } catch let error as FileBackendError where error.code == .notFound {
            return false
        }
    }

    /// The symlink inode and its stored text. Does not open or stat the target.
    public func symlinkNode(relativePath: String) throws -> (identity: FileIdentity, target: String) {
        try revalidate()
        let identity = try identityOf(relativePath)
        guard identity.kind == .symlink else {
            throw FileBackendError(code: .preconditionFailed, message: "not a symlink: \(relativePath)")
        }
        let (dir, name) = try openParent(relativePath)
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let count = buffer.withUnsafeMutableBufferPointer { pointer -> Int in
            name.withCString { namePointer in
                readlinkat(dir.fd, namePointer, pointer.baseAddress, pointer.count - 1)
            }
        }
        if count < 0 {
            throw POSIX.io("readlinkat \(relativePath)")
        }
        let bytes = buffer.prefix(count).map { UInt8(bitPattern: $0) }
        let target = String(decoding: bytes, as: UTF8.self)
        return (identity, target)
    }

    /// Creates a symlink directory entry. The target string is stored, not followed or created.
    public func createSymlink(relativePath: String, target: String) throws -> FileIdentity {
        guard capabilities.enableExclusiveCreate else {
            throw FileBackendError(code: .automaticReplaceDisabled, message: "exclusive create is disabled")
        }
        try validateSymlinkTarget(target)
        try rejectManaged(relativePath)
        try revalidate()
        let (dir, name) = try openParent(relativePath)
        let rc = target.withCString { targetPointer in
            name.withCString { namePointer in
                symlinkat(targetPointer, dir.fd, namePointer)
            }
        }
        if rc != 0 {
            if errno == EEXIST {
                throw FileBackendError(code: .alreadyExists, message: "\(relativePath) exists", errnoValue: errno)
            }
            throw POSIX.io("symlinkat \(relativePath)")
        }
        try POSIX.fullFsync(dir.fd)
        return try identityOf(relativePath)
    }

    /// Unlinks one symlink inode after its device and inode match `expected`. The target is not opened or removed.
    public func unlinkSymlink(relativePath: String, expected: FileIdentity) throws {
        guard expected.kind == .symlink else {
            throw FileBackendError(code: .preconditionFailed, message: "expected a symlink identity")
        }
        try revalidate()
        let live = try identityOf(relativePath)
        guard live.kind == .symlink, live.device == expected.device, live.inode == expected.inode else {
            throw FileBackendError(
                code: .externalWriteConflict,
                message: "symlink identity changed; left in place",
                liveRelativePath: relativePath
            )
        }
        let (dir, name) = try openParent(relativePath)
        let rc = name.withCString { unlinkat(dir.fd, $0, 0) }
        try POSIX.check(rc, "unlinkat symlink \(relativePath)")
        try POSIX.fullFsync(dir.fd)
    }

    /// Replaces the symlink inode only. A crash after the unlink leaves the name absent for recovery.
    public func replaceSymlink(relativePath: String, expected: FileIdentity, target: String) throws -> FileIdentity {
        try validateSymlinkTarget(target)
        try unlinkSymlink(relativePath: relativePath, expected: expected)
        do {
            return try createSymlink(relativePath: relativePath, target: target)
        } catch {
            throw FileBackendError(
                code: .recoveryRequired,
                message: "removed owned symlink \(relativePath) but did not create the replacement"
            )
        }
    }

    private func validateSymlinkTarget(_ target: String) throws {
        guard !target.isEmpty, target.utf8.count < Int(PATH_MAX),
              !target.contains("\0"), !target.contains("\n"), !target.contains("\r") else {
            throw FileBackendError(code: .preconditionFailed, message: "symlink target is empty or unsafe")
        }
    }

    public func snapshotDirectory(relativePath: String) throws -> ExpectedDirectory {
        try revalidate()
        let identity = try identityOf(relativePath)
        guard identity.kind == .directory else {
            throw FileBackendError(code: .preconditionFailed, message: "not a directory: \(relativePath)")
        }
        let files = try hashTree(relativePath)
        return ExpectedDirectory(identity: identity, files: files)
    }

    public func stageReplace(
        relativePath: String,
        newBytes: Data,
        expected: ExpectedFile
    ) throws -> Attempt {
        try requireReplace()
        try rejectManaged(relativePath)
        return try stageReplaceInternal(relativePath: relativePath, newBytes: newBytes, expected: expected, probe: false)
    }

    public func commitReplace(_ attemptID: String, stopAfter: JournalPhase = .committed) throws -> MutationResult {
        try requireReplace()
        return try advance(attemptID: attemptID, stopAfter: stopAfter, honorDisable: true)
    }

    public func stageDelete(relativePath: String, expected: ExpectedFile) throws -> Attempt {
        try requireReplace()
        try rejectManaged(relativePath)
        try revalidate()
        let live = try requireFile(relativePath)
        let hash = try hashFile(relativePath)
        let id = UUID().uuidString
        let paths = attemptPaths(id: id, operation: .deleteFile)
        try mkdirManaged(paths.recoveryDir)
        var record = baseRecord(
            id: id,
            operation: .deleteFile,
            phase: .staged,
            relativePath: relativePath,
            probe: false
        )
        record.expectedSHA256 = expected.sha256
        record.expectedDevice = expected.identity.device
        record.expectedInode = expected.identity.inode
        record.expectedMode = expected.identity.mode
        record.preservedRelativePath = paths.preserved
        if hash != expected.sha256
            || live.inode != expected.identity.inode
            || live.device != expected.identity.device
        {
            record.phase = .conflict
            try saveJournal(record)
            throw FileBackendError(
                code: .externalWriteConflict,
                message: "delete target already differs from expected state; left in place",
                liveRelativePath: relativePath
            )
        }
        try saveJournal(record)
        return Attempt(id: record.attemptID, operation: .deleteFile, relativePath: relativePath, phase: .staged)
    }

    public func commitDelete(_ attemptID: String, stopAfter: JournalPhase = .committed) throws -> MutationResult {
        try requireReplace()
        return try advance(attemptID: attemptID, stopAfter: stopAfter, honorDisable: true)
    }

    public func stageDirectorySwitch(
        relativePath: String,
        replacementFiles: [String: Data],
        expected: ExpectedDirectory,
        stopAfterFilesWritten: Int? = nil
    ) throws -> Attempt {
        try requireReplace()
        try rejectManaged(relativePath)
        try revalidate()
        guard expected.identity.kind == .directory else {
            throw FileBackendError(code: .preconditionFailed, message: "expected directory identity")
        }
        for key in replacementFiles.keys {
            _ = try POSIX.splitRelative(key)
        }
        let live = try identityOf(relativePath)
        let liveFiles = try hashTree(relativePath)
        let id = UUID().uuidString
        let paths = attemptPaths(id: id, operation: .switchDirectory)
        try mkdirManaged(paths.stagingDir)
        try mkdirManaged(paths.recoveryDir)
        try mkdirManaged(paths.stagingTree)
        var manifest: [String: String] = [:]
        for (name, bytes) in replacementFiles {
            manifest[name] = FileDigest.sha256(bytes)
        }
        var record = baseRecord(
            id: id,
            operation: .switchDirectory,
            phase: .prepared,
            relativePath: relativePath,
            probe: false
        )
        record.expectedDevice = expected.identity.device
        record.expectedInode = expected.identity.inode
        record.expectedFiles = expected.files
        record.replacementFiles = manifest
        record.stagedRelativePath = paths.stagingTree
        record.preservedRelativePath = paths.preserved
        record.newSHA256 = manifestDigest(manifest)
        try saveJournal(record)

        if live.inode != expected.identity.inode
            || live.device != expected.identity.device
            || liveFiles != expected.files
        {
            record.phase = .conflict
            try saveJournal(record)
            throw FileBackendError(
                code: .externalWriteConflict,
                message: "directory already differs from expected state; left in place",
                stagedRelativePath: paths.stagingTree,
                liveRelativePath: relativePath
            )
        }

        let ordered = replacementFiles.keys.sorted()
        let limit = stopAfterFilesWritten ?? ordered.count
        var written = 0
        for name in ordered {
            if written >= limit {
                break
            }
            let destination = paths.stagingTree + "/" + name
            _ = try writeExclusive(relativePath: destination, bytes: replacementFiles[name] ?? Data(), mode: 0o600)
            written += 1
        }
        if written != ordered.count {
            return Attempt(id: id, operation: .switchDirectory, relativePath: relativePath, phase: .prepared)
        }
        let stagedHashes = try hashTree(paths.stagingTree)
        guard stagedHashes == manifest else {
            throw FileBackendError(
                code: .recoveryRequired,
                message: "staged directory does not match its manifest"
            )
        }
        let stagedIdentity = try identityOf(paths.stagingTree)
        record.phase = .staged
        record.stagedDevice = stagedIdentity.device
        record.stagedInode = stagedIdentity.inode
        try saveJournal(record)
        return Attempt(id: id, operation: .switchDirectory, relativePath: relativePath, phase: .staged)
    }

    public func commitDirectorySwitch(
        _ attemptID: String,
        stopAfter: JournalPhase = .committed
    ) throws -> MutationResult {
        try requireReplace()
        return try advance(attemptID: attemptID, stopAfter: stopAfter, honorDisable: true)
    }

    public func phase(of attemptID: String) throws -> JournalPhase {
        try revalidate()
        return try loadJournal(attemptID).phase
    }

    public func journal(of attemptID: String) throws -> JournalRecord {
        try revalidate()
        return try loadJournal(attemptID)
    }

    public func recover() throws -> [RecoveryAction] {
        try revalidate()
        var actions: [RecoveryAction] = []
        for id in try listJournalIDs() {
            let record = try loadJournal(id)
            if record.probe {
                continue
            }
            switch record.phase {
            case .committed, .aborted:
                continue
            case .conflict:
                actions.append(RecoveryAction(attemptID: id, result: try resultForTerminal(record)))
            default:
                let result = try advance(attemptID: id, stopAfter: .committed, honorDisable: true)
                actions.append(RecoveryAction(attemptID: id, result: result))
            }
        }
        return actions
    }

    /// Drops managed preimages only for committed attempts older than `ttl`.
    /// Conflict and in-progress material is retained.
    public func reap(ttl: TimeInterval, now: Date = Date()) throws -> ReapReport {
        try revalidate()
        var removed: [String] = []
        var retained: [String] = []
        for id in try listJournalIDs() {
            var record = try loadJournal(id)
            let label = record.preservedRelativePath ?? record.attemptID
            guard record.phase == .committed, record.probe == false, record.preimageReaped == false else {
                retained.append(label)
                continue
            }
            guard let updated = POSIX.parseDate(record.updatedAt) else {
                retained.append(label)
                continue
            }
            if now.timeIntervalSince(updated) < ttl {
                retained.append(label)
                continue
            }
            for path in [record.preservedRelativePath, record.stagedRelativePath, record.publishRelativePath]
                .compactMap({ $0 })
            {
                if try existsNoValidate(path) {
                    try removeManaged(path)
                    removed.append(path)
                }
            }
            let paths = attemptPaths(id: id, operation: record.operation)
            if try existsNoValidate(paths.stagingDir) {
                try removeManaged(paths.stagingDir)
                removed.append(paths.stagingDir)
            }
            if try existsNoValidate(paths.recoveryDir) {
                try removeManaged(paths.recoveryDir)
                removed.append(paths.recoveryDir)
            }
            record.preimageReaped = true
            record.preservedRelativePath = nil
            record.stagedRelativePath = nil
            record.publishRelativePath = nil
            try saveJournal(record)
        }
        return ReapReport(removed: removed, retained: retained)
    }

    func requireReplace() throws {
        guard capabilities.enableAutomaticReplace else {
            throw FileBackendError(
                code: .automaticReplaceDisabled,
                message: "automatic replace is disabled"
            )
        }
    }

    func stageReplaceInternal(
        relativePath: String,
        newBytes: Data,
        expected: ExpectedFile,
        probe: Bool
    ) throws -> Attempt {
        try revalidate()
        let live = try requireFile(relativePath)
        let hash = try hashFile(relativePath)
        let id = UUID().uuidString
        let paths = attemptPaths(id: id, operation: .replaceFile)
        try mkdirManaged(paths.stagingDir)
        try mkdirManaged(paths.recoveryDir)
        var record = baseRecord(
            id: id,
            operation: .replaceFile,
            phase: .prepared,
            relativePath: relativePath,
            probe: probe
        )
        record.expectedSHA256 = expected.sha256
        record.expectedDevice = expected.identity.device
        record.expectedInode = expected.identity.inode
        record.expectedMode = expected.identity.mode & 0o777
        record.newSHA256 = FileDigest.sha256(newBytes)
        record.stagedRelativePath = paths.newBytes
        record.publishRelativePath = paths.publishFile
        record.preservedRelativePath = paths.preserved
        try saveJournal(record)
        let mode = mode_t(expected.identity.mode & 0o777)
        _ = try writeExclusive(relativePath: paths.newBytes, bytes: newBytes, mode: 0o600)
        // Separate inode from the retained copy so a later in-place write of the
        // published file cannot destroy the new bytes.
        _ = try writeExclusive(relativePath: paths.publishFile, bytes: newBytes, mode: mode == 0 ? 0o600 : mode)
        let publishIdentity = try identityOf(paths.publishFile)
        record.stagedDevice = publishIdentity.device
        record.stagedInode = publishIdentity.inode
        if hash != expected.sha256
            || live.inode != expected.identity.inode
            || live.device != expected.identity.device
        {
            record.phase = .conflict
            try saveJournal(record)
            throw FileBackendError(
                code: .externalWriteConflict,
                message: "target already differs from expected state; left in place",
                stagedRelativePath: paths.newBytes,
                liveRelativePath: relativePath
            )
        }
        record.phase = .staged
        try saveJournal(record)
        return Attempt(id: id, operation: .replaceFile, relativePath: relativePath, phase: .staged)
    }

    func revalidate() throws {
        let slashFD = Syscall.openPath("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if slashFD < 0 {
            throw POSIX.io("open /")
        }
        defer { close(slashFD) }
        let slash = try Self.fstatIdentity(slashFD)
        if slash.device != slashIdentity.device || slash.inode != slashIdentity.inode {
            throw FileBackendError(code: .rootIdentityChanged, message: "filesystem root identity changed")
        }
        var fd = slashFD
        var closeWalk = false
        defer {
            if closeWalk && fd >= 0 {
                close(fd)
            }
        }
        for component in components {
            var listed = stat()
            let listedRC = component.name.withCString { name in
                fstatat(fd, name, &listed, AT_SYMLINK_NOFOLLOW)
            }
            if listedRC != 0 {
                throw FileBackendError(
                    code: .rootIdentityChanged,
                    message: "anchor component \(component.name) is gone",
                    errnoValue: errno
                )
            }
            if POSIX.kind(listed.st_mode) == .symlink
                || POSIX.device(listed) != component.device
                || POSIX.inode(listed) != component.inode
            {
                throw FileBackendError(
                    code: .rootIdentityChanged,
                    message: "anchor component \(component.name) is no longer the authorized directory"
                )
            }
            let next = component.name.withCString { name in
                openat(fd, name, POSIX.dirOpenFlags)
            }
            if next < 0 {
                throw FileBackendError(
                    code: .rootIdentityChanged,
                    message: "anchor component \(component.name) cannot be opened without following links",
                    errnoValue: errno
                )
            }
            if closeWalk {
                close(fd)
            }
            fd = next
            closeWalk = true
        }
        let walked = try Self.fstatIdentity(fd)
        let held = try Self.fstatIdentity(rootFD)
        if walked.device != rootIdentity.device || walked.inode != rootIdentity.inode
            || held.device != rootIdentity.device || held.inode != rootIdentity.inode
        {
            throw FileBackendError(code: .rootIdentityChanged, message: "authorized root inode changed")
        }
        var fs = statfs()
        try POSIX.check(fstatfs(rootFD, &fs), "fstatfs revalidate")
        let (fsA, fsB) = POSIX.fsid(fs)
        if fsA != volume.fsidA || fsB != volume.fsidB || POSIX.fstype(fs) != volume.fstype {
            throw FileBackendError(code: .rootIdentityChanged, message: "volume identity changed")
        }
    }

    func ensureStateDirs() throws {
        try mkdirManaged(".filebackend")
        try mkdirManaged(".filebackend/journal")
        try mkdirManaged(".filebackend/staging")
        try mkdirManaged(".filebackend/recovery")
        try chmodManaged(".filebackend", mode: 0o700)
    }

    func rejectManaged(_ relativePath: String) throws {
        let parts = try POSIX.splitRelative(relativePath)
        if parts.first == ".filebackend" {
            throw FileBackendError(code: .preconditionFailed, message: "managed area is not a user target")
        }
    }

    func writeExclusive(relativePath: String, bytes: Data, mode: mode_t) throws -> FileIdentity {
        let parts = try POSIX.splitRelative(relativePath)
        if parts.count > 1 {
            try mkdirParents(ofFile: relativePath)
        }
        let (dir, name) = try openParent(relativePath)
        let fd = name.withCString { openat(dir.fd, $0, POSIX.createFlags, mode) }
        if fd < 0 {
            if errno == EEXIST {
                throw FileBackendError(code: .alreadyExists, message: "\(relativePath) exists", errnoValue: errno)
            }
            throw POSIX.io("openat O_EXCL \(relativePath)")
        }
        defer { close(fd) }
        try writeAll(fd, bytes)
        try POSIX.fullFsync(fd)
        try POSIX.fullFsync(dir.fd)
        return try Self.identity(fd: fd, volume: volume)
    }

    func identityOf(_ relativePath: String) throws -> FileIdentity {
        let (dir, name) = try openParent(relativePath)
        var st = stat()
        let rc = name.withCString { fstatat(dir.fd, $0, &st, AT_SYMLINK_NOFOLLOW) }
        if rc != 0 {
            if errno == ENOENT {
                throw FileBackendError(code: .notFound, message: relativePath, errnoValue: errno)
            }
            throw POSIX.io("fstatat \(relativePath)")
        }
        return try Self.identity(stat: st, volume: volume)
    }

    func requireFile(_ relativePath: String) throws -> FileIdentity {
        let identity = try identityOf(relativePath)
        if identity.kind == .symlink {
            throw FileBackendError(code: .preconditionFailed, message: "refusing to follow symlink \(relativePath)")
        }
        guard identity.kind == .file else {
            throw FileBackendError(code: .preconditionFailed, message: "not a regular file: \(relativePath)")
        }
        return identity
    }

    func hashFile(_ relativePath: String) throws -> String {
        // openFile returns a fresh fd at offset 0; hashing never reopens by path.
        let fd = try openFile(relativePath)
        defer { close(fd) }
        return try CryptoSHA256.hex(fd: fd)
    }

    func hashTree(_ relativePath: String) throws -> [String: String] {
        var output: [String: String] = [:]
        try collectTree(relativePath, prefix: "", into: &output)
        return output
    }

    func openFile(_ relativePath: String) throws -> Int32 {
        let identity = try identityOf(relativePath)
        if identity.kind == .symlink {
            throw FileBackendError(code: .preconditionFailed, message: "refusing to follow symlink \(relativePath)")
        }
        guard identity.kind == .file else {
            throw FileBackendError(code: .preconditionFailed, message: "not a file: \(relativePath)")
        }
        let (dir, name) = try openParent(relativePath)
        let fd = name.withCString { openat(dir.fd, $0, POSIX.fileReadFlags) }
        try POSIX.check(fd, "openat read \(relativePath)")
        return fd
    }

    func openParent(_ relativePath: String) throws -> (dir: OwnedFD, name: String) {
        let parts = try POSIX.splitRelative(relativePath)
        guard let name = parts.last else {
            throw FileBackendError(code: .preconditionFailed, message: "empty path")
        }
        var fd = try POSIX.dupCloexec(rootFD)
        for component in parts.dropLast() {
            var listed = stat()
            let listedRC = component.withCString { fstatat(fd, $0, &listed, AT_SYMLINK_NOFOLLOW) }
            if listedRC != 0 {
                close(fd)
                if errno == ENOENT {
                    throw FileBackendError(code: .notFound, message: component, errnoValue: errno)
                }
                throw POSIX.io("fstatat \(component)")
            }
            if POSIX.kind(listed.st_mode) == .symlink {
                close(fd)
                throw FileBackendError(
                    code: .preconditionFailed,
                    message: "refusing to follow symlink component \(component)"
                )
            }
            let next = component.withCString { openat(fd, $0, POSIX.dirOpenFlags) }
            if next < 0 {
                let err = errno
                close(fd)
                throw FileBackendError(
                    code: .preconditionFailed,
                    message: "cannot open directory component \(component)",
                    errnoValue: err
                )
            }
            close(fd)
            fd = next
        }
        return (OwnedFD(fd), name)
    }

    func mkdirManaged(_ relativePath: String) throws {
        try mkdirAt(relativePath, mode: 0o700)
    }

    func mkdirParents(ofFile relativePath: String) throws {
        let parts = try POSIX.splitRelative(relativePath)
        guard parts.count > 1 else { return }
        var prefix: [String] = []
        for component in parts.dropLast() {
            prefix.append(component)
            try mkdirAt(prefix.joined(separator: "/"), mode: 0o700)
        }
    }

    func mkdirAt(_ relativePath: String, mode: mode_t) throws {
        if try existsNoValidate(relativePath) {
            let identity = try identityOf(relativePath)
            if identity.kind == .symlink {
                throw FileBackendError(
                    code: .rootIdentityChanged,
                    message: "refusing to use symlink directory \(relativePath)"
                )
            }
            guard identity.kind == .directory else {
                throw FileBackendError(code: .preconditionFailed, message: "\(relativePath) is not a directory")
            }
            return
        }
        let (dir, name) = try openParent(relativePath)
        let rc = name.withCString { mkdirat(dir.fd, $0, mode) }
        if rc != 0 && errno != EEXIST {
            throw POSIX.io("mkdirat \(relativePath)")
        }
        let identity = try identityOf(relativePath)
        if identity.kind != .directory {
            throw FileBackendError(
                code: .rootIdentityChanged,
                message: "directory \(relativePath) is not a real directory"
            )
        }
        try POSIX.fullFsync(dir.fd)
    }

    func chmodManaged(_ relativePath: String, mode: mode_t) throws {
        let (dir, name) = try openParent(relativePath)
        let rc = name.withCString { fchmodat(dir.fd, $0, mode, AT_SYMLINK_NOFOLLOW) }
        try POSIX.check(rc, "fchmodat \(relativePath)")
    }

    func existsNoValidate(_ relativePath: String) throws -> Bool {
        do {
            _ = try identityOf(relativePath)
            return true
        } catch let error as FileBackendError where error.code == .notFound {
            return false
        }
    }

    func moveReplacingNothing(from source: String, to destination: String) throws {
        if try existsNoValidate(destination) {
            throw FileBackendError(
                code: .recoveryRequired,
                message: "recovery slot already exists: \(destination)"
            )
        }
        let (srcDir, srcName) = try openParent(source)
        let (dstDir, dstName) = try openParent(destination)
        let rc = srcName.withCString { src in
            dstName.withCString { dst in
                renameat(srcDir.fd, src, dstDir.fd, dst)
            }
        }
        if rc != 0 {
            throw POSIX.io("renameat \(source) -> \(destination)")
        }
        try POSIX.fullFsync(srcDir.fd)
        try POSIX.fullFsync(dstDir.fd)
    }

    func linkExclusive(from source: String, to destination: String) throws {
        let (srcDir, srcName) = try openParent(source)
        let (dstDir, dstName) = try openParent(destination)
        let rc = srcName.withCString { src in
            dstName.withCString { dst in
                linkat(srcDir.fd, src, dstDir.fd, dst, 0)
            }
        }
        if rc != 0 {
            if errno == EEXIST {
                throw FileBackendError(
                    code: .externalWriteConflict,
                    message: "publish target exists",
                    liveRelativePath: destination,
                    errnoValue: errno
                )
            }
            throw POSIX.io("linkat \(source) -> \(destination)")
        }
        try POSIX.fullFsync(dstDir.fd)
    }

    func renameExclusive(from source: String, to destination: String) throws {
        let (srcDir, srcName) = try openParent(source)
        let (dstDir, dstName) = try openParent(destination)
        let flags = UInt32(RENAME_EXCL)
        let rc = srcName.withCString { src in
            dstName.withCString { dst in
                renameatx_np(srcDir.fd, src, dstDir.fd, dst, flags)
            }
        }
        if rc != 0 {
            if errno == EEXIST || errno == ENOTEMPTY {
                throw FileBackendError(
                    code: .externalWriteConflict,
                    message: "exclusive directory publish refused an existing target",
                    liveRelativePath: destination,
                    errnoValue: errno
                )
            }
            throw POSIX.io("renameatx_np RENAME_EXCL \(source) -> \(destination)")
        }
        try POSIX.fullFsync(srcDir.fd)
        try POSIX.fullFsync(dstDir.fd)
    }

    func removeManaged(_ relativePath: String) throws {
        let parts = try POSIX.splitRelative(relativePath)
        guard parts.first == ".filebackend" else {
            throw FileBackendError(code: .preconditionFailed, message: "refusing to delete outside managed area")
        }
        try unlinkTree(relativePath)
    }

    func saveJournal(_ record: JournalRecord) throws {
        var record = record
        record.updatedAt = POSIX.nowString()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(record)
        let dir = try openManagedDir(".filebackend/journal")
        defer { close(dir) }
        let tmp = record.attemptID + ".json.tmp"
        _ = tmp.withCString { unlinkat(dir, $0, 0) }
        let fd = tmp.withCString { openat(dir, $0, POSIX.createFlags, mode_t(0o600)) }
        if fd < 0 {
            throw POSIX.io("open journal tmp")
        }
        do {
            try writeAll(fd, data)
            try POSIX.fullFsync(fd)
        } catch {
            close(fd)
            throw error
        }
        close(fd)
        let finalName = record.attemptID + ".json"
        let rc = tmp.withCString { src in
            finalName.withCString { dst in
                renameat(dir, src, dir, dst)
            }
        }
        try POSIX.check(rc, "rename journal")
        try POSIX.fullFsync(dir)
    }

    func loadJournal(_ id: String) throws -> JournalRecord {
        let relative = ".filebackend/journal/\(id).json"
        let data = try readNoValidate(relative)
        do {
            return try JSONDecoder().decode(JournalRecord.self, from: data)
        } catch {
            throw FileBackendError(code: .recoveryRequired, message: "unreadable journal \(id)")
        }
    }

    func listJournalIDs() throws -> [String] {
        let fd = try openManagedDir(".filebackend/journal")
        defer { close(fd) }
        let dup = try POSIX.dupCloexec(fd)
        guard let dir = fdopendir(dup) else {
            close(dup)
            throw POSIX.io("fdopendir journal")
        }
        defer { closedir(dir) }
        var ids: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(dir) else {
                if errno != 0 {
                    throw POSIX.io("readdir journal")
                }
                break
            }
            let name = POSIX.cStringName(entry)
            guard name.hasSuffix(".json"), !name.hasSuffix(".json.tmp") else { continue }
            ids.append(String(name.dropLast(5)))
        }
        return ids.sorted()
    }

    func resultForTerminal(_ record: JournalRecord) throws -> MutationResult {
        switch record.phase {
        case .committed:
            let hash = try liveHashIfFile(record.relativePath) ?? record.newSHA256 ?? ""
            let preserved = try captureIfPresent(record.preservedRelativePath)
            return .committed(targetSHA256: hash, preserved: preserved)
        case .conflict:
            return .conflict(
                code: .externalWriteConflict,
                preserved: try captureIfPresent(record.preservedRelativePath),
                staged: try captureIfPresent(record.stagedRelativePath),
                liveSHA256: try liveHashIfFile(record.relativePath)
            )
        case .aborted:
            return .stopped(
                phase: .aborted,
                preserved: try captureIfPresent(record.preservedRelativePath),
                staged: try captureIfPresent(record.stagedRelativePath)
            )
        default:
            return .stopped(phase: record.phase, preserved: nil, staged: nil)
        }
    }

    func captureIfPresent(_ relativePath: String?) throws -> CapturedObject? {
        guard let relativePath, try existsNoValidate(relativePath) else { return nil }
        let identity = try identityOf(relativePath)
        let digest: String
        if identity.kind == .file {
            digest = try hashFile(relativePath)
        } else if identity.kind == .directory {
            digest = manifestDigest(try hashTree(relativePath))
        } else {
            digest = ""
        }
        return CapturedObject(relativePath: relativePath, sha256: digest, identity: identity)
    }

    func liveHashIfFile(_ relativePath: String) throws -> String? {
        guard try existsNoValidate(relativePath) else { return nil }
        let identity = try identityOf(relativePath)
        if identity.kind == .file {
            return try hashFile(relativePath)
        }
        if identity.kind == .directory {
            return manifestDigest(try hashTree(relativePath))
        }
        return nil
    }

    private func readNoValidate(_ relativePath: String) throws -> Data {
        let fd = try openFile(relativePath)
        defer { close(fd) }
        return try readAll(fd)
    }

    private func openManagedDir(_ relativePath: String) throws -> Int32 {
        let identity = try identityOf(relativePath)
        guard identity.kind == .directory else {
            throw FileBackendError(code: .preconditionFailed, message: "\(relativePath) is not a directory")
        }
        let (dir, name) = try openParent(relativePath)
        let fd = name.withCString { openat(dir.fd, $0, POSIX.dirOpenFlags) }
        try POSIX.check(fd, "open managed dir \(relativePath)")
        return fd
    }

    private func collectTree(_ relativePath: String, prefix: String, into output: inout [String: String]) throws {
        let fd = try openDirectoryFD(relativePath)
        defer { close(fd) }
        let dup = try POSIX.dupCloexec(fd)
        guard let dir = fdopendir(dup) else {
            close(dup)
            throw POSIX.io("fdopendir \(relativePath)")
        }
        defer { closedir(dir) }
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(dir) else {
                if errno != 0 { throw POSIX.io("readdir \(relativePath)") }
                break
            }
            let name = POSIX.cStringName(entry)
            if name == "." || name == ".." { continue }
            names.append(name)
        }
        for name in names.sorted() {
            let child = prefix.isEmpty ? name : prefix + "/" + name
            let full = relativePath + "/" + name
            let identity = try identityOf(full)
            switch identity.kind {
            case .symlink:
                throw FileBackendError(code: .preconditionFailed, message: "symlink in tree: \(full)")
            case .directory:
                try collectTree(full, prefix: child, into: &output)
            case .file:
                output[child] = try hashFile(full)
            case .other:
                throw FileBackendError(code: .preconditionFailed, message: "unsupported node \(full)")
            }
        }
    }

    private func openDirectoryFD(_ relativePath: String) throws -> Int32 {
        let (dir, name) = try openParent(relativePath)
        let fd = name.withCString { openat(dir.fd, $0, POSIX.dirOpenFlags) }
        try POSIX.check(fd, "openat dir \(relativePath)")
        return fd
    }

    func unlinkTree(_ relativePath: String) throws {
        let identity = try identityOf(relativePath)
        switch identity.kind {
        case .symlink, .file, .other:
            let (dir, name) = try openParent(relativePath)
            let rc = name.withCString { unlinkat(dir.fd, $0, 0) }
            try POSIX.check(rc, "unlinkat \(relativePath)")
            try POSIX.fullFsync(dir.fd)
        case .directory:
            let children = try listNames(relativePath)
            for child in children {
                try unlinkTree(relativePath + "/" + child)
            }
            let (dir, name) = try openParent(relativePath)
            let rc = name.withCString { unlinkat(dir.fd, $0, AT_REMOVEDIR) }
            try POSIX.check(rc, "unlinkat dir \(relativePath)")
            try POSIX.fullFsync(dir.fd)
        }
    }

    private func listNames(_ relativePath: String) throws -> [String] {
        let fd = try openDirectoryFD(relativePath)
        defer { close(fd) }
        let dup = try POSIX.dupCloexec(fd)
        guard let dir = fdopendir(dup) else {
            close(dup)
            throw POSIX.io("fdopendir \(relativePath)")
        }
        defer { closedir(dir) }
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(dir) else {
                if errno != 0 { throw POSIX.io("readdir \(relativePath)") }
                break
            }
            let name = POSIX.cStringName(entry)
            if name != "." && name != ".." {
                names.append(name)
            }
        }
        return names
    }

    func manifestDigest(_ files: [String: String]) -> String {
        let body = files.keys.sorted().map { key in
            "\(key)\n\(files[key] ?? "")\n"
        }.joined()
        return FileDigest.sha256(Data(body.utf8))
    }

    private func baseRecord(
        id: String,
        operation: FileOperation,
        phase: JournalPhase,
        relativePath: String,
        probe: Bool
    ) -> JournalRecord {
        JournalRecord(
            schemaVersion: 1,
            attemptID: id,
            operation: operation,
            phase: phase,
            relativePath: relativePath,
            expectedSHA256: nil,
            expectedDevice: nil,
            expectedInode: nil,
            expectedMode: nil,
            expectedFiles: nil,
            newSHA256: nil,
            replacementFiles: nil,
            stagedRelativePath: nil,
            publishRelativePath: nil,
            preservedRelativePath: nil,
            stagedDevice: nil,
            stagedInode: nil,
            publishedDevice: nil,
            publishedInode: nil,
            probe: probe,
            preimageReaped: false,
            updatedAt: POSIX.nowString()
        )
    }

    private static func disabledCapabilities(volume: VolumeIdentity, notes: [String]) -> FileBackendCapabilities {
        FileBackendCapabilities(
            filesystemType: volume.fstype,
            volumeSupportsRenameExcl: false,
            volumeSupportsRenameSwap: false,
            exclusiveCreateVerified: false,
            captureRenameVerified: false,
            exclusivePublishVerified: false,
            directoryExclusiveRenameVerified: false,
            nofollowVerified: false,
            journalVerified: false,
            conflictSelfTestVerified: false,
            probeWouldEnableAutomaticReplace: false,
            enableAutomaticReplace: false,
            enableExclusiveCreate: false,
            runtimeFlags: POSIX.currentFlags(),
            probeNotes: notes,
            filePublishPrimitive: "",
            directoryPublishPrimitive: "",
            capturePrimitive: ""
        )
    }

    private static func pathOfFD(_ fd: Int32) throws -> String {
        try Syscall.path(of: fd)
    }

    private static func recordChain(
        canonicalPath: String,
        expecting: (device: UInt64, inode: UInt64, mode: UInt32, linkCount: Int)
    ) throws -> (slash: ComponentIdentity, components: [ComponentIdentity]) {
        let names = canonicalPath.split(separator: "/").map(String.init)
        let slashFD = Syscall.openPath("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if slashFD < 0 {
            throw POSIX.io("open / for anchor walk")
        }
        var fd = slashFD
        let slashStat = try fstatIdentity(fd)
        var chain: [ComponentIdentity] = []
        for name in names {
            var listed = stat()
            let listedRC = name.withCString { fstatat(fd, $0, &listed, AT_SYMLINK_NOFOLLOW) }
            if listedRC != 0 || POSIX.kind(listed.st_mode) == .symlink {
                close(fd)
                throw FileBackendError(
                    code: .rootIdentityChanged,
                    message: "canonical component \(name) is not a real directory"
                )
            }
            let next = name.withCString { openat(fd, $0, POSIX.dirOpenFlags) }
            if next < 0 {
                let err = errno
                close(fd)
                throw FileBackendError(
                    code: .rootIdentityChanged,
                    message: "cannot walk canonical component \(name)",
                    errnoValue: err
                )
            }
            close(fd)
            fd = next
            let st = try fstatIdentity(fd)
            chain.append(ComponentIdentity(name: name, device: st.device, inode: st.inode))
        }
        close(fd)
        guard let last = chain.last,
              last.device == expecting.device,
              last.inode == expecting.inode
        else {
            throw FileBackendError(code: .rootIdentityChanged, message: "walked root does not match anchor fd")
        }
        return (
            slash: ComponentIdentity(name: "/", device: slashStat.device, inode: slashStat.inode),
            components: chain
        )
    }

    private static func fstatIdentity(_ fd: Int32) throws -> (device: UInt64, inode: UInt64, mode: UInt32, linkCount: Int) {
        var st = stat()
        try POSIX.check(fstat(fd, &st), "fstat")
        return (POSIX.device(st), POSIX.inode(st), UInt32(st.st_mode), Int(st.st_nlink))
    }

    private static func identity(fd: Int32, volume: VolumeIdentity) throws -> FileIdentity {
        var st = stat()
        try POSIX.check(fstat(fd, &st), "fstat")
        return try identity(stat: st, volume: volume)
    }

    private static func identity(stat st: stat, volume: VolumeIdentity) throws -> FileIdentity {
        FileIdentity(
            device: POSIX.device(st),
            inode: POSIX.inode(st),
            fsidA: volume.fsidA,
            fsidB: volume.fsidB,
            mode: UInt32(st.st_mode),
            linkCount: Int(st.st_nlink),
            kind: POSIX.kind(st.st_mode)
        )
    }

    private func readAll(_ fd: Int32) throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { Syscall.readBytes(fd, $0.baseAddress, $0.count) }
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                throw POSIX.io("read")
            }
            data.append(buffer, count: count)
        }
        return data
    }

    private func writeAll(_ fd: Int32, _ data: Data) throws {
        var offset = 0
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            while offset < data.count {
                let n = write(fd, base.advanced(by: offset), data.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw POSIX.io("write")
                }
                if n == 0 {
                    throw FileBackendError(code: .io, message: "short write")
                }
                offset += n
            }
        }
    }
}
