import AgentHubContract
import Darwin
import FileBackend
import Foundation

/// The production installer accepts only Downloader-verified content and typed
/// local target authority. Legacy fixture execution is deliberately not involved.
public actor ManagedAssetInstaller {
    public nonisolated let stateDirectory: URL
    private let now: @Sendable () -> Date
    private let hooks: ManagedInstallerHooks
    public init(stateDirectory: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.stateDirectory = stateDirectory; self.now = now; hooks = ManagedInstallerHooks()
    }
    init(stateDirectory: URL, now: @escaping @Sendable () -> Date = { Date() }, hooks: ManagedInstallerHooks) {
        self.stateDirectory = stateDirectory; self.now = now; self.hooks = hooks
    }

    public func preflight(authorization: ManagedInstallationAuthorization, slug: String,
                          identity: ManagedInstallationIdentity, existingInstallationID: String? = nil,
                          access: LocalInstallationAccess? = nil) throws -> ManagedInstallationPreflight {
        try checkAccess(access)
        try validateManagedIdentity(identity)
        guard managedSlug(slug) else { throw ManagedInstallationError.invalidSlug }
        let files = ManagedRecordFiles(directory: stateDirectory), lock = try files.lock()
        defer { lock.release() }
        try checkAccess(access)
        let anchor = try ManagedDirectory(url: authorization.rootURL, create: true)
        let backend = try AnchoredRoot.open(url: anchor.url)
        var body = try files.load()
        let recovered = try recoverMatching(identity: identity, authorization: authorization, slug: slug, body: &body, files: files, backend: backend, anchor: anchor, access: access)
        let existing = try ownedRecord(body: body, identity: identity, authorization: authorization, slug: slug, id: existingInstallationID ?? recovered?.id)
        let state: ExpectedExistingStateBody
        if let existing {
            let snapshot = try requireIntact(existing, anchor: anchor)
            state = ExpectedExistingStateBody(kind: "directory", digest: ContentDigest.treeHashes(snapshot.hashes),
                identity: NodeIdentityBody(device: String(snapshot.identity.device), inode: String(snapshot.identity.inode)),
                mode: String(format: "0%03o", snapshot.identity.mode & 0o777), linkTarget: nil)
        } else {
            guard !(try backend.exists(relativePath: slug)) else { throw ManagedInstallationError.unownedTarget }
            state = .absent()
        }
        _ = try prepareManifest(authorization, requireExisting: existing != nil)
        return ManagedInstallationPreflight(logicalRoot: authorization.logicalRoot, relativePath: slug,
            expectedState: state, rootIdentityDigest: rootDigest(backend), recoveredInstallationID: recovered?.id)
    }

    public func apply(_ request: ManagedInstallationRequest) throws -> ManagedInstallationRecord {
        try checkAccess(request.access)
        let selected = try validate(request)
        let files = ManagedRecordFiles(directory: stateDirectory), lock = try files.lock()
        defer { lock.release() }
        try checkAccess(request.access)
        let anchor = try ManagedDirectory(url: request.authorization.rootURL, create: false)
        let backend = try AnchoredRoot.open(url: anchor.url)
        guard rootDigest(backend) == request.plan.rootIdentityDigest.raw else { throw ManagedInstallationError.invalidAuthorization }
        var body = try files.load()
        if body.pending.contains(where: { $0.phase != "abandoned" && sameTarget($0.draft, request.authorization, request.slug) }) { throw ManagedInstallationError.recoveryRequired }
        let existing = try ownedRecord(body: body, identity: request.identity, authorization: request.authorization,
            slug: request.slug, id: request.existingInstallationID)
        let previous: ManagedTreeSnapshot?
        if let existing {
            guard existing.assetID == request.assetID else { throw ManagedInstallationError.ownershipMismatch }
            guard existing.automaticUpdates == request.automaticUpdates else { throw ManagedInstallationError.invalidPlan }
            previous = try requireIntact(existing, anchor: anchor)
            guard selected.operation.expectedExistingState.kind.raw == "directory",
                  selected.operation.expectedExistingState.digest?.raw == ContentDigest.treeHashes(previous!.hashes),
                  selected.operation.expectedExistingState.identity?.device.raw == String(previous!.identity.device),
                  selected.operation.expectedExistingState.identity?.inode.raw == String(previous!.identity.inode) else {
                throw ManagedInstallationError.modifiedTarget
            }
        } else {
            guard selected.operation.expectedExistingState.kind.raw == "absent", !(try backend.exists(relativePath: request.slug)) else {
                throw ManagedInstallationError.unownedTarget
            }
            previous = nil
        }
        // Validate and retain the exact user manifest preimage BEFORE installing bytes.
        let manifest = try prepareManifest(request.authorization, requireExisting: existing != nil)
        let installationID = existing?.id ?? UUID().uuidString
        let draft = makeRecord(request, id: installationID, hashes: selected.hashes, identity: backend.rootIdentity, identities: [:])
        var pending = ManagedPendingInstallation(draft: draft, initialStage: nil, stagedIdentity: nil,
            backendAttemptID: nil, phase: "prepared", manifestReferenceWasPresent: request.authorization.manifestURL != nil && manifest == nil)
        body.pending.append(pending); try files.save(body)
        try hooks.afterPrepared?()
        let pendingIndex = body.pending.count - 1
        do {
            if let previous {
                let attempt = try backend.stageDirectorySwitch(relativePath: request.slug, replacementFiles: selected.bytes,
                    expected: ExpectedDirectory(identity: previous.identity, files: previous.hashes))
                pending.backendAttemptID = attempt.id
                let journal = try backend.journal(of: attempt.id)
                if let device = journal.stagedDevice, let inode = journal.stagedInode {
                    var staged = previous.identity; staged.device = device; staged.inode = inode
                    pending.stagedIdentity = staged
                }
            } else {
                let stage = ".agenthub-stage-" + UUID().uuidString
                pending.initialStage = stage
                body.pending[pendingIndex] = pending; try files.save(body)
                for (path, bytes) in selected.bytes.sorted(by: { $0.key < $1.key }) {
                    try checkAccess(request.access)
                    _ = try backend.createFile(relativePath: stage + "/" + path, bytes: bytes)
                }
                let staged = try managedTree(anchor: anchor, relative: stage)
                guard staged.hashes == selected.hashes else { throw ManagedInstallationError.modifiedTarget }
                pending.stagedIdentity = staged.identity
            }
            pending.phase = "staged"; body.pending[pendingIndex] = pending; try files.save(body)
            try hooks.afterStaging?()
            try checkAccess(request.access)
            try anchor.revalidate()
            try hooks.beforeCommit?()
            try checkAccess(request.access)
            pending.phase = "commitAdmitted"; body.pending[pendingIndex] = pending; try files.save(body)
            try checkAccess(request.access)
            // From this point a captured-account commit may finish even after logout.
            if let attempt = pending.backendAttemptID {
                guard case .committed = try backend.commitDirectorySwitch(attempt) else { throw ManagedInstallationError.recoveryRequired }
            } else {
                try publishInitial(pending, anchor: anchor)
            }
            try hooks.afterCommit?()
            pending.phase = "filesCommitted"; body.pending[pendingIndex] = pending; try files.save(body)
            let installed = try managedTree(anchor: anchor, relative: request.slug)
            guard installed.hashes == selected.hashes, installed.identity.device == pending.stagedIdentity?.device,
                  installed.identity.inode == pending.stagedIdentity?.inode else { throw ManagedInstallationError.modifiedTarget }
            try commitManifest(manifest)
            try requireManifestReference(request.authorization)
            let complete = makeRecord(request, id: installationID, hashes: installed.hashes, identity: installed.identity, identities: installed.identities)
            body.records.removeAll { $0.id == installationID }; body.records.append(complete)
            body.pending.remove(at: pendingIndex); try files.save(body)
            return complete
        } catch {
            // No unlink/overwrite fallback. Staged bytes, native journal/preimage and
            // the pending ownership intent stay available for explicit recovery.
            if error is CancellationError {
                let notPublished: Bool
                if let attempt = pending.backendAttemptID {
                    let phase = try? backend.phase(of: attempt)
                    notPublished = phase == .prepared || phase == .staged
                } else { notPublished = (try? backend.exists(relativePath: request.slug)) == false }
                if notPublished { body.pending[pendingIndex].phase = "abandoned"; try? files.save(body) }
            }
            throw error
        }
    }

    public func status(record: ManagedInstallationRecord) -> ManagedInstallationStatus {
        do {
            try validateManagedRecord(record)
            let anchor = try ManagedDirectory(url: record.rootURL, create: false)
            _ = try requireIntact(record, anchor: anchor)
            return .intact
        } catch ManagedInstallationError.missingTarget { return .missing }
        catch ManagedInstallationError.modifiedTarget { return .modified }
        catch { return .unreadable }
    }

    public func recover(identity: ManagedInstallationIdentity, authorization: ManagedInstallationAuthorization,
                        access: LocalInstallationAccess? = nil) throws -> [ManagedInstallationRecord] {
        try checkAccess(access)
        try validateManagedIdentity(identity)
        let files = ManagedRecordFiles(directory: stateDirectory), lock = try files.lock()
        defer { lock.release() }
        try checkAccess(access)
        let anchor = try ManagedDirectory(url: authorization.rootURL, create: false)
        let backend = try AnchoredRoot.open(url: anchor.url)
        var body = try files.load()
        let slugs = body.pending.filter { $0.phase != "abandoned" && $0.draft.identity == identity && $0.draft.rootURL.path == authorization.rootURL.path }.map { $0.draft.slug }
        for slug in slugs { _ = try recoverMatching(identity: identity, authorization: authorization, slug: slug, body: &body, files: files, backend: backend, anchor: anchor, access: access) }
        return body.records.filter { $0.identity == identity && $0.rootURL.path == authorization.rootURL.path }
    }

    private func validate(_ request: ManagedInstallationRequest) throws -> (operation: PlanOperation, bytes: [String: Data], hashes: [String: String]) {
        try validateManagedIdentity(request.identity)
        guard managedSlug(request.slug) else { throw ManagedInstallationError.invalidSlug }
        guard Id.isValid(request.assetID), Id.isValid(request.revisionID),
              request.plan.deviceId.raw == request.identity.deviceID, request.plan.operations.count == 1,
              CompilerGate.allows(plan: request.plan),
              let operation = request.plan.operations.first,
              operation.kind.raw == "replaceManagedDirectory",
              operation.logicalPath.root.raw == request.authorization.logicalRoot,
              operation.logicalPath.relativePath == request.slug,
              request.payload.expectation == (try? FrozenArtifactExpectation(plan: request.plan, operationID: operation.id.raw)),
              request.payload.ticket.revisionId.raw == request.revisionID,
              request.plan.ownerSet.allSatisfy({ $0.resolvedRevisionId.raw == request.revisionID }) else { throw ManagedInstallationError.invalidPlan }
        guard now() < request.payload.expectation.planExpiry else { throw ManagedInstallationError.expiredPlan }
        guard case let .accepted(_, startBefore) = request.begin, now() < startBefore else { throw ManagedInstallationError.expiredPlan }
        guard case let .tree(entries) = request.payload.content else { throw ManagedInstallationError.unsupportedPayload }
        var bytes: [String: Data] = [:], hashes: [String: String] = [:]
        for entry in entries {
            guard !unsafeRelative(entry.relativePath), !entry.relativePath.split(separator: "/").contains("."),
                  !entry.relativePath.hasPrefix(".filebackend/"), entry.relativePath != ".filebackend" else { throw ManagedInstallationError.unsupportedPayload }
            bytes[entry.relativePath] = entry.bytes; hashes[entry.relativePath] = ContentDigest.bytes(entry.bytes)
        }
        guard let markdown = bytes["SKILL.md"], let text = String(data: markdown, encoding: .utf8), !bytes.isEmpty,
              SkillFrontmatterParser.parse(text).name == request.slug else { throw ManagedInstallationError.unsupportedPayload }
        return (operation, bytes, hashes)
    }

    private func ownedRecord(body: ManagedRecordBody, identity: ManagedInstallationIdentity,
                             authorization: ManagedInstallationAuthorization, slug: String, id: String?) throws -> ManagedInstallationRecord? {
        if let id {
            guard let record = body.records.first(where: { $0.id == id }), record.identity == identity,
                  sameTarget(record, authorization, slug), record.product == authorization.product else { throw ManagedInstallationError.ownershipMismatch }
            return record
        }
        // An existing shared target is never claimed because its name/hash matches.
        if body.records.contains(where: { sameTarget($0, authorization, slug) }) { throw ManagedInstallationError.unownedTarget }
        return nil
    }

    private func requireIntact(_ record: ManagedInstallationRecord, anchor: ManagedDirectory) throws -> ManagedTreeSnapshot {
        let authorization = try ManagedInstallationAuthorization(home: record.homeDirectory, product: record.product,
            projectDirectory: record.projectDirectory, configurationRoot: record.configurationRoot)
        try requireManifestReference(authorization)
        let current = try managedTree(anchor: anchor, relative: record.slug)
        guard current.identity == record.filesystemIdentity, current.hashes == record.fileHashes,
              current.identities == record.fileIdentities else { throw ManagedInstallationError.modifiedTarget }
        return current
    }

    @discardableResult private func recoverMatching(identity: ManagedInstallationIdentity, authorization: ManagedInstallationAuthorization,
                                 slug: String, body: inout ManagedRecordBody, files: ManagedRecordFiles,
                                 backend: AnchoredRoot, anchor: ManagedDirectory, access: LocalInstallationAccess? = nil) throws -> ManagedInstallationRecord? {
        guard let index = body.pending.firstIndex(where: { $0.phase != "abandoned" && sameTarget($0.draft, authorization, slug) }) else { return nil }
        var pending = body.pending[index]
        guard pending.draft.identity == identity, pending.draft.product == authorization.product else { throw ManagedInstallationError.ownershipMismatch }
        try checkAccess(access)
        guard pending.stagedIdentity != nil else {
            // This durable intent predates commit admission. Only close its intent;
            // orphan stage/native journals stay untouched as recovery evidence.
            body.pending[index].phase = "abandoned"; try files.save(body)
            return nil
        }
        if body.records.contains(where: { $0.id == pending.draft.id }) || pending.manifestReferenceWasPresent == true {
            try requireManifestReference(authorization)
        }
        try checkAccess(access)
        if let attempt = pending.backendAttemptID {
            let phase = try backend.phase(of: attempt)
            if phase == .prepared || phase == .staged || phase == .aborted {
                body.pending[index].phase = "abandoned"; try files.save(body); return nil
            }
            guard phase != .conflict else { throw ManagedInstallationError.modifiedTarget }
            if phase != .committed {
                guard pending.phase == "commitAdmitted" || pending.phase == "filesCommitted" else { throw ManagedInstallationError.recoveryRequired }
                guard case .committed = try backend.commitDirectorySwitch(attempt) else { throw ManagedInstallationError.recoveryRequired }
            }
        } else if !(try backend.exists(relativePath: slug)) {
            // No publication occurred. Starting it now would revive a canceled or
            // expired admission; retain staging and require a fresh install plan.
            body.pending[index].phase = "abandoned"; try files.save(body); return nil
        }
        let installed = try managedTree(anchor: anchor, relative: slug)
        guard installed.hashes == pending.draft.fileHashes, installed.identity.device == pending.stagedIdentity?.device,
              installed.identity.inode == pending.stagedIdentity?.inode else { throw ManagedInstallationError.modifiedTarget }
        try commitManifest(prepareManifest(authorization))
        try requireManifestReference(authorization)
        let old = pending.draft
        let complete = ManagedInstallationRecord(id: old.id, identity: old.identity, assetID: old.assetID, assetName: old.assetName,
            slug: old.slug, bindingID: old.bindingID, revisionID: old.revisionID, automaticUpdates: old.automaticUpdates,
            product: old.product, scope: old.scope, homeDirectory: old.homeDirectory, projectDirectory: old.projectDirectory,
            configurationRoot: old.configurationRoot, rootURL: old.rootURL, entityURL: old.entityURL, logicalRoot: old.logicalRoot,
            outputDigest: old.outputDigest, fileHashes: installed.hashes, filesystemIdentity: installed.identity,
            fileIdentities: installed.identities, updatedAt: now(), planID: old.planID, operationID: old.operationID,
            attemptID: old.attemptID, ownerSetDigest: old.ownerSetDigest, targetGroupID: old.targetGroupID, receiptPending: true)
        pending.phase = "complete"
        body.records.removeAll { $0.id == old.id }; body.records.append(complete)
        body.pending.remove(at: index); try files.save(body)
        return complete
    }

    private func publishInitial(_ pending: ManagedPendingInstallation, anchor: ManagedDirectory) throws {
        guard let stage = pending.initialStage, let identity = pending.stagedIdentity else { throw ManagedInstallationError.recoveryRequired }
        let staged = try managedTree(anchor: anchor, relative: stage)
        guard staged.identity.device == identity.device, staged.identity.inode == identity.inode,
              staged.hashes == pending.draft.fileHashes else { throw ManagedInstallationError.modifiedTarget }
        try anchor.revalidate()
        guard renameatx_np(anchor.fd, stage, anchor.fd, pending.draft.slug, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0 else {
            if errno == EEXIST { throw ManagedInstallationError.unownedTarget }
            throw ManagedInstallationError.io("publish skill directory")
        }
        guard fsync(anchor.fd) == 0 else { throw ManagedInstallationError.io("sync skill directory") }
    }

    private struct ManifestChange {
        let root: AnchoredRoot
        let bytes: Data
        let previous: Data?
        let identity: FileIdentity?
    }
    private func prepareManifest(_ authorization: ManagedInstallationAuthorization, requireExisting: Bool = false) throws -> ManifestChange? {
        guard let manifestURL = authorization.manifestURL else { return nil }
        if requireExisting { try requireManifestReference(authorization) }
        let anchor = try ManagedDirectory(url: manifestURL.deletingLastPathComponent(), create: false)
        let root = try AnchoredRoot.open(url: anchor.url)
        let exists = try root.exists(relativePath: "skills.json")
        let previous = exists ? try root.read(relativePath: "skills.json") : nil
        guard (previous?.count ?? 0) <= 1_048_576 else { throw ManagedInstallationError.unsupportedPayload }
        let bytes: Data
        do { bytes = try SkillsManifestEditor.adding(original: previous, packagePath: authorization.rootURL.path) }
        catch ManifestEditError.alreadyPresent { return nil }
        catch { throw ManagedInstallationError.modifiedTarget }
        return ManifestChange(root: root, bytes: bytes, previous: previous,
            identity: exists ? try root.fileIdentity(relativePath: "skills.json") : nil)
    }
    private func requireManifestReference(_ authorization: ManagedInstallationAuthorization) throws {
        guard let url = authorization.manifestURL else { return }
        let directory = try ManagedDirectory(url: url.deletingLastPathComponent(), create: false)
        guard let data = try directory.read(url.lastPathComponent, limit: 1_048_576, allowHardlinks: true) else { throw ManagedInstallationError.modifiedTarget }
        do { _ = try SkillsManifestEditor.adding(original: data, packagePath: authorization.rootURL.path) }
        catch ManifestEditError.alreadyPresent { return }
        catch { throw ManagedInstallationError.modifiedTarget }
        throw ManagedInstallationError.modifiedTarget
    }
    private func commitManifest(_ change: ManifestChange?) throws {
        guard let change else { return }
        if let previous = change.previous, let identity = change.identity {
            let attempt = try change.root.stageReplace(relativePath: "skills.json", newBytes: change.bytes,
                expected: ExpectedFile(sha256: ContentDigest.bytes(previous), identity: identity))
            guard case .committed = try change.root.commitReplace(attempt.id) else { throw ManagedInstallationError.recoveryRequired }
        } else { _ = try change.root.createFile(relativePath: "skills.json", bytes: change.bytes) }
    }

    private func makeRecord(_ request: ManagedInstallationRequest, id: String, hashes: [String: String],
                            identity: FileIdentity, identities: [String: FileIdentity]) -> ManagedInstallationRecord {
        let attempt: String
        if case let .accepted(id, _) = request.begin { attempt = id } else { attempt = "" }
        return ManagedInstallationRecord(id: id, identity: request.identity, assetID: request.assetID, assetName: request.assetName,
            slug: request.slug, bindingID: request.bindingID, revisionID: request.revisionID, automaticUpdates: request.automaticUpdates,
            product: request.authorization.product, scope: request.authorization.scope, homeDirectory: request.authorization.home,
            projectDirectory: request.authorization.projectDirectory, configurationRoot: request.authorization.configurationRoot,
            rootURL: request.authorization.rootURL, entityURL: request.authorization.rootURL.appendingPathComponent(request.slug),
            logicalRoot: request.authorization.logicalRoot, outputDigest: request.payload.expectation.outputDigest.raw,
            fileHashes: hashes, filesystemIdentity: identity, fileIdentities: identities, updatedAt: now(),
            planID: request.plan.id.raw, operationID: request.payload.expectation.operationID.raw, attemptID: attempt,
            ownerSetDigest: request.plan.ownerSetDigest.raw, targetGroupID: request.plan.targetGroupId, receiptPending: true)
    }
    private func rootDigest(_ backend: AnchoredRoot) -> String {
        ContentDigest.text("managed-root-v1\n\(backend.canonicalPath)\n\(backend.rootIdentity.device):\(backend.rootIdentity.inode)")
    }
    private func sameTarget(_ record: ManagedInstallationRecord, _ authorization: ManagedInstallationAuthorization, _ slug: String) -> Bool {
        record.rootURL.path == authorization.rootURL.path && record.slug == slug
    }
    private func checkAccess(_ access: LocalInstallationAccess?) throws {
        try Task.checkCancellation()
        if access?.isActive == false { throw CancellationError() }
    }
}

struct ManagedInstallerHooks: Sendable {
    var afterPrepared: (@Sendable () throws -> Void)? = nil
    var afterStaging: (@Sendable () throws -> Void)? = nil
    var beforeCommit: (@Sendable () throws -> Void)? = nil
    var afterCommit: (@Sendable () throws -> Void)? = nil
}

extension DeploymentCore {
    /// Production typed entry. A loose plan without verified bytes remains refused.
    public func apply(request: ManagedInstallationRequest) async throws -> ManagedInstallationRecord {
        try await ManagedAssetInstaller(stateDirectory: stateDirectory).apply(request)
    }
}

private struct ManagedTreeSnapshot {
    let identity: FileIdentity
    let hashes: [String: String]
    let identities: [String: FileIdentity]
}

/// Bounded, descriptor-relative observation. Empty/extra directories, symlinks,
/// devices and hardlink/identity changes cannot be silently lost by a whole-tree update.
private func managedTree(anchor: ManagedDirectory, relative: String) throws -> ManagedTreeSnapshot {
    guard !unsafeRelative(relative), !relative.contains("/") else { throw ManagedInstallationError.invalidAuthorization }
    try anchor.revalidate()
    let fd = openat(anchor.fd, relative, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else {
        if errno == ENOENT { throw ManagedInstallationError.missingTarget }
        if errno == ELOOP || errno == ENOTDIR { throw ManagedInstallationError.modifiedTarget }
        throw ManagedInstallationError.io("read installed directory")
    }
    defer { close(fd) }
    var root = stat(), volume = statfs()
    guard fstat(fd, &root) == 0, fstatfs(fd, &volume) == 0 else { throw ManagedInstallationError.io("inspect installed directory") }
    var hashes: [String: String] = [:], identities: [String: FileIdentity] = [:], directories = Set<String>()
    var nodes = 0, bytesRead = 0
    func identity(_ info: stat, kind: ObjectKind) -> FileIdentity {
        FileIdentity(device: UInt64(UInt32(bitPattern: info.st_dev)), inode: UInt64(info.st_ino),
            fsidA: volume.f_fsid.val.0, fsidB: volume.f_fsid.val.1, mode: UInt32(info.st_mode), linkCount: Int(info.st_nlink), kind: kind)
    }
    func walk(_ parent: Int32, prefix: String, depth: Int) throws {
        try Task.checkCancellation()
        guard depth < 20 else { throw ManagedInstallationError.modifiedTarget }
        let copy = dup(parent)
        guard copy >= 0, let dir = fdopendir(copy) else { if copy >= 0 { close(copy) }; throw ManagedInstallationError.io("list installed directory") }
        defer { closedir(dir) }
        rewinddir(dir)
        while let entry = readdir(dir) {
            try Task.checkCancellation()
            let name = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            nodes += 1
            guard nodes <= 1_000 else { throw ManagedInstallationError.modifiedTarget }
            let path = prefix.isEmpty ? name : prefix + "/" + name
            var before = stat()
            guard fstatat(parent, name, &before, AT_SYMLINK_NOFOLLOW) == 0 else { throw ManagedInstallationError.modifiedTarget }
            let kind = posixKind(before.st_mode)
            guard kind == "file" || kind == "directory" else { throw ManagedInstallationError.modifiedTarget }
            let file = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | (kind == "directory" ? O_DIRECTORY : 0))
            guard file >= 0 else { throw ManagedInstallationError.io("open installed file") }
            defer { close(file) }
            var opened = stat()
            guard fstat(file, &opened) == 0, opened.st_dev == before.st_dev, opened.st_ino == before.st_ino else { throw ManagedInstallationError.modifiedTarget }
            if kind == "directory" { directories.insert(path); try walk(file, prefix: path, depth: depth + 1); continue }
            guard hashes.count < 200, opened.st_size <= 1_048_576 else { throw ManagedInstallationError.modifiedTarget }
            var bytes = Data(), buffer = [UInt8](repeating: 0, count: 16_384)
            while true {
                try Task.checkCancellation()
                let count = buffer.withUnsafeMutableBytes { Darwin.read(file, $0.baseAddress, $0.count) }
                if count < 0 { if errno == EINTR { continue }; throw ManagedInstallationError.io("read installed file") }
                if count == 0 { break }
                bytesRead += count
                guard bytes.count + count <= 1_048_576, bytesRead <= 8_388_608 else { throw ManagedInstallationError.modifiedTarget }
                bytes.append(buffer, count: count)
            }
            var after = stat()
            guard fstat(file, &after) == 0, after.st_size == before.st_size,
                  after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec, after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec else {
                throw ManagedInstallationError.modifiedTarget
            }
            hashes[path] = ContentDigest.bytes(bytes); identities[path] = identity(opened, kind: .file)
        }
    }
    try walk(fd, prefix: "", depth: 0)
    var expectedDirectories = Set<String>()
    for path in hashes.keys {
        let pieces = path.split(separator: "/")
        for length in 1..<pieces.count { expectedDirectories.insert(pieces.prefix(length).joined(separator: "/")) }
    }
    guard directories == expectedDirectories else { throw ManagedInstallationError.modifiedTarget }
    var after = stat(), live = stat()
    guard fstat(fd, &after) == 0, fstatat(anchor.fd, relative, &live, AT_SYMLINK_NOFOLLOW) == 0,
          live.st_dev == root.st_dev, live.st_ino == root.st_ino,
          root.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec, root.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec else {
        throw ManagedInstallationError.modifiedTarget
    }
    return ManagedTreeSnapshot(identity: identity(root, kind: .directory), hashes: hashes, identities: identities)
}
