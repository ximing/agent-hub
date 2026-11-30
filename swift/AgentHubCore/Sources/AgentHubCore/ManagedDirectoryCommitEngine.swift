import AgentHubContract
import Darwin
import FileBackend
import Foundation

/// The production installer accepts only Downloader-verified content and typed
/// local target authority. Legacy fixture execution is deliberately not involved.
actor ManagedDirectoryCommitEngine {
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
                          access: LocalInstallationAccess? = nil,
                          replacePolicy: ManagedSkillReplacePolicy = .preserveUnmanaged) throws -> ManagedInstallationPreflight {
        try checkAccess(access)
        try validateManagedIdentity(identity)
        guard managedSlug(slug) else { throw ManagedInstallationError.invalidSlug }
        let files = ManagedRecordFiles(directory: stateDirectory), lock = try files.lock()
        defer { lock.release() }
        try checkAccess(access)
        let anchor = try ManagedDirectory(url: authorization.rootURL, create: true)
        let backend = try AnchoredRoot.open(url: anchor.url)
        var body = try files.load()
        try recoverRemovals(identity: identity, authorization: authorization, body: &body, files: files, anchor: anchor)
        if try migrateLegacyInstallations(&body, files: files) { try files.save(body) }
        let recovered = try recoverMatching(identity: identity, authorization: authorization, slug: slug, body: &body, files: files, backend: backend, anchor: anchor, access: access)
        let existing = try ownedRecord(body: body, identity: identity, authorization: authorization, slug: slug, id: existingInstallationID ?? recovered?.id)
        let state: ExpectedExistingStateBody
        if let existing {
            let selectedIsReal = existing.centralEntityKey == nil ? try selectedRealSkillDirectory(backend, slug) : false
            let replacingLegacy = replacePolicy == .replaceSelectedDirectory && selectedIsReal
            if replacingLegacy {
                state = .absent()
            } else {
                let snapshot = try requireIntact(existing, anchor: anchor)
                state = ExpectedExistingStateBody(kind: "directory", digest: ContentDigest.treeHashes(snapshot.hashes),
                    identity: NodeIdentityBody(device: String(snapshot.identity.device), inode: String(snapshot.identity.inode)),
                    mode: String(format: "0%03o", snapshot.identity.mode & 0o777), linkTarget: nil)
            }
        } else if try backend.exists(relativePath: slug) {
            guard replacePolicy == .replaceSelectedDirectory, try selectedRealSkillDirectory(backend, slug) else {
                throw ManagedInstallationError.unownedTarget
            }
            state = .absent()
        } else {
            state = .absent()
        }
        _ = try prepareManifest(authorization, requireExisting: existing != nil)
        return ManagedInstallationPreflight(logicalRoot: authorization.logicalRoot, relativePath: slug,
            expectedState: state, rootIdentityDigest: rootDigest(backend), recoveredInstallationID: recovered?.id)
    }

    public func apply(_ request: ManagedInstallationRequest) throws -> ManagedInstallationRecord {
        try checkAccess(request.access)
        let selected = try validate(request)
        return try commit(ManagedDirectoryRequest(request), bytes: selected.bytes, hashes: selected.hashes,
                          expectedOperation: selected.operation, expectedRootDigest: request.plan.rootIdentityDigest.raw)
    }

    func commit(_ request: ManagedDirectoryRequest, bytes: [String: Data], hashes: [String: String],
                expectedOperation: PlanOperation? = nil, expectedRootDigest: String? = nil) throws -> ManagedInstallationRecord {
        let files = ManagedRecordFiles(directory: stateDirectory), lock = try files.lock()
        defer { lock.release() }
        try checkAccess(request.access)
        let anchor = try ManagedDirectory(url: request.authorization.rootURL, create: expectedRootDigest == nil)
        let backend = try AnchoredRoot.open(url: anchor.url)
        guard expectedRootDigest == nil || rootDigest(backend) == expectedRootDigest else { throw ManagedInstallationError.invalidAuthorization }
        var body = try files.load()
        if try migrateLegacyInstallations(&body, files: files) { try files.save(body) }
        if (body.removals ?? []).contains(where: { sameTarget($0.record, request.authorization, request.slug) }) { throw ManagedInstallationError.recoveryRequired }
        if body.pending.contains(where: { $0.phase != "abandoned" && sameTarget($0.draft, request.authorization, request.slug) }) { throw ManagedInstallationError.recoveryRequired }
        let existing = try ownedRecord(body: body, identity: request.identity, authorization: request.authorization,
            slug: request.slug, id: request.existingInstallationID)
        let (address, origin) = centralInstallAddress(request)
        var replacingSelected = false
        if let existing {
            guard existing.assetID == request.assetID else { throw ManagedInstallationError.ownershipMismatch }
            guard expectedOperation == nil || existing.automaticUpdates == request.automaticUpdates else { throw ManagedInstallationError.invalidPlan }
            if let key = existing.centralEntityKey, key != address.key { throw ManagedInstallationError.versionConflict }
            let selectedIsReal = existing.centralEntityKey == nil ? try selectedRealSkillDirectory(backend, request.slug) : false
            let replacingLegacy = request.replacePolicy == .replaceSelectedDirectory && selectedIsReal
            if replacingLegacy {
                replacingSelected = true
            } else {
                let previous = try requireIntact(existing, anchor: anchor)
                if let operation = expectedOperation {
                    guard operation.expectedExistingState.kind.raw == "directory",
                          operation.expectedExistingState.digest?.raw == ContentDigest.treeHashes(previous.hashes),
                          operation.expectedExistingState.identity?.device.raw == String(previous.identity.device),
                          operation.expectedExistingState.identity?.inode.raw == String(previous.identity.inode) else {
                        throw ManagedInstallationError.modifiedTarget
                    }
                }
            }
            if case .externalPlugin(let plugin, let external, _, _, _, _) = request.origin {
                guard case .externalPlugin(let oldPlugin, let oldExternal, _, _, _, _) = existing.origin,
                      plugin == oldPlugin, external == oldExternal else { throw ManagedInstallationError.ownershipMismatch }
            }
        } else {
            guard expectedOperation == nil || expectedOperation?.expectedExistingState.kind.raw == "absent" else { throw ManagedInstallationError.unownedTarget }
            if try backend.exists(relativePath: request.slug) {
                guard request.replacePolicy == .replaceSelectedDirectory, try selectedRealSkillDirectory(backend, request.slug) else {
                    throw ManagedInstallationError.unownedTarget
                }
                replacingSelected = true
            }
        }
        let manifest = try prepareManifest(request.authorization, requireExisting: existing != nil)
        let skills = try CentralSkillRoot(home: request.authorization.home)
        defer { skills.release() }
        let installationID = existing?.id ?? UUID().uuidString
        var draft = makeRecord(request, id: installationID, hashes: hashes, identity: skills.backend.rootIdentity, identities: [:],
            address: address, entryIdentity: nil, migrationSourceID: existing?.migrationSourceID)
        draft.manifestReferenceOwned = existing?.manifestReferenceOwned ?? (manifest != nil)
        var pending = ManagedPendingInstallation(draft: draft, initialStage: nil, stagedIdentity: nil,
            backendAttemptID: nil, phase: "prepared", manifestReferenceWasPresent: request.authorization.manifestURL != nil && manifest == nil,
            legacyCapturedName: replacingSelected || (existing?.centralEntityKey == nil && existing != nil) ? ".agenthub-removed-" + UUID().uuidString : nil)
        body.pending.append(pending); try files.save(body)
        try hooks.afterPrepared?()
        let pendingIndex = body.pending.count - 1
        do {
            let catalog = try skills.catalog()
            if let entry = catalog.entities[address.key], entry.channel != address.channel.recordValue {
                throw ManagedInstallationError.versionConflict
            }
            let entityExists = try skills.backend.exists(relativePath: address.key)
            if entityExists {
                let owners = body.records.filter { $0.centralEntityKey == address.key }
                if owners.isEmpty, catalog.entities[address.key] == nil { throw ManagedInstallationError.unownedTarget }
                let live = try managedTree(anchor: skills.directory, relative: address.key)
                if let entry = catalog.entities[address.key], ContentDigest.treeHashes(live.hashes) != entry.digest {
                    throw ManagedInstallationError.modifiedTarget
                }
                if live.hashes != hashes {
                    let attempt = try runBackend {
                        try skills.backend.stageDirectorySwitch(relativePath: address.key, replacementFiles: bytes,
                            expected: ExpectedDirectory(identity: live.identity, files: live.hashes))
                    }
                    pending.backendAttemptID = attempt.id
                    let journal = try skills.backend.journal(of: attempt.id)
                    if let device = journal.stagedDevice, let inode = journal.stagedInode {
                        var staged = live.identity; staged.device = device; staged.inode = inode
                        pending.stagedIdentity = staged
                    }
                } else {
                    pending.stagedIdentity = live.identity
                }
            } else {
                let stage = ".agenthub-stage-" + UUID().uuidString
                pending.initialStage = stage
                body.pending[pendingIndex] = pending; try files.save(body)
                for (path, fileBytes) in bytes.sorted(by: { $0.key < $1.key }) {
                    try checkAccess(request.access)
                    _ = try runBackend { try skills.backend.createFile(relativePath: stage + "/" + path, bytes: fileBytes) }
                }
                let staged = try managedTree(anchor: skills.directory, relative: stage)
                guard staged.hashes == hashes else { throw ManagedInstallationError.modifiedTarget }
                pending.stagedIdentity = staged.identity
            }
            if !request.executablePaths.isEmpty {
                let stage: String
                if let attempt = pending.backendAttemptID, let path = try skills.backend.journal(of: attempt).stagedRelativePath { stage = path }
                else if let path = pending.initialStage { stage = path }
                else { stage = "" }
                if !stage.isEmpty {
                    for path in request.executablePaths {
                        let url = skills.directory.url.appendingPathComponent(stage).appendingPathComponent(path)
                        let parent = try ManagedDirectory(url: url.deletingLastPathComponent(), create: false)
                        let fd = openat(parent.fd, url.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                        guard fd >= 0 else { throw ManagedInstallationError.io("open staged executable") }
                        defer { close(fd) }
                        guard fchmod(fd, 0o700) == 0, fsync(fd) == 0 else { throw ManagedInstallationError.io("preserve executable mode") }
                    }
                }
            }
            pending.phase = "staged"; body.pending[pendingIndex] = pending; try files.save(body)
            try hooks.afterStaging?()
            try checkAccess(request.access)
            try anchor.revalidate(); try skills.directory.revalidate()
            try hooks.beforeCommit?()
            try checkAccess(request.access)
            pending.phase = "commitAdmitted"; body.pending[pendingIndex] = pending; try files.save(body)
            try checkAccess(request.access)
            if let attempt = pending.backendAttemptID {
                guard case .committed = try runBackend({ try skills.backend.commitDirectorySwitch(attempt) }) else { throw ManagedInstallationError.recoveryRequired }
            } else if pending.initialStage != nil {
                try publishInitial(pending, anchor: skills.directory, name: address.key)
            }
            if let captured = pending.legacyCapturedName {
                try parkLegacyDirectory(slug: request.slug, captured: captured, expected: replacingSelected ? nil : existing?.filesystemIdentity, agent: anchor)
            }
            let linkTarget = address.directory(home: request.authorization.home).path
            let entryIdentity = try ensureEntrySymlink(backend: backend, slug: request.slug, target: linkTarget, owned: existing?.entryIdentity)
            try hooks.afterCommit?()
            pending.phase = "filesCommitted"; body.pending[pendingIndex] = pending; try files.save(body)
            let installed = try managedTree(anchor: skills.directory, relative: address.key)
            guard installed.hashes == hashes, installed.identity.device == pending.stagedIdentity?.device,
                  installed.identity.inode == pending.stagedIdentity?.inode else { throw ManagedInstallationError.modifiedTarget }
            try commitManifest(manifest)
            try requireManifestReference(request.authorization)
            var complete = makeRecord(request, id: installationID, hashes: installed.hashes, identity: installed.identity,
                identities: installed.identities, address: address, entryIdentity: entryIdentity, migrationSourceID: draft.migrationSourceID)
            complete.manifestReferenceOwned = draft.manifestReferenceOwned
            if pending.legacyCapturedName != nil { complete.migrationSourceID = installationID }
            refreshSharers(&body, key: address.key, except: installationID, request: request, installed: installed, updatedAt: now())
            body.records.removeAll { $0.id == installationID }; body.records.append(complete)
            try noteInstalled(skills: skills, address: address, origin: origin, slug: request.slug,
                digest: ContentDigest.treeHashes(installed.hashes), installationID: installationID, migrationSourceID: complete.migrationSourceID)
            body.pending.remove(at: pendingIndex); try files.save(body)
            return complete
        } catch {
            if error is CancellationError {
                let notPublished: Bool
                if let attempt = pending.backendAttemptID {
                    let phase = try? skills.backend.phase(of: attempt)
                    notPublished = phase == .prepared || phase == .staged || phase == nil
                } else {
                    let identity = try? skills.backend.fileIdentity(relativePath: address.key)
                    let published = identity?.kind == .directory && identity?.device == pending.stagedIdentity?.device
                        && identity?.inode == pending.stagedIdentity?.inode
                    notPublished = !published
                }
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
        try recoverRemovals(identity: identity, authorization: authorization, body: &body, files: files, anchor: anchor)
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
        let authorization = try record.authorization()
        try requireManifestReference(authorization)
        if let key = record.centralEntityKey {
            let backend = try AnchoredRoot.open(url: anchor.url)
            guard try backend.exists(relativePath: record.slug) else { throw ManagedInstallationError.missingTarget }
            let node: (identity: FileIdentity, target: String)
            do { node = try backend.symlinkNode(relativePath: record.slug) }
            catch { throw ManagedInstallationError.modifiedTarget }
            guard node.identity == record.entryIdentity, node.target == record.linkTarget else { throw ManagedInstallationError.modifiedTarget }
            guard managedCanonicalURL(record.entityURL.resolvingSymlinksInPath()).path == record.centralEntityURL?.path else { throw ManagedInstallationError.modifiedTarget }
            let skills = try ManagedDirectory(url: centralSkillsRoot(record.homeDirectory), create: false)
            let current = try managedTree(anchor: skills, relative: key)
            guard current.identity == record.filesystemIdentity, current.hashes == record.fileHashes,
                  current.identities == record.fileIdentities else { throw ManagedInstallationError.modifiedTarget }
            return current
        }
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
        if pending.draft.centralEntityKey != nil {
            return try recoverCentral(pending: &pending, index: index, identity: identity, authorization: authorization,
                body: &body, files: files, agent: anchor, access: access)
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
            attemptID: old.attemptID, ownerSetDigest: old.ownerSetDigest, targetGroupID: old.targetGroupID,
            receiptPending: old.receiptPending, persistedOrigin: old.persistedOrigin, manifestReferenceOwned: old.manifestReferenceOwned)
        pending.phase = "complete"
        body.records.removeAll { $0.id == old.id }; body.records.append(complete)
        body.pending.remove(at: index); try files.save(body)
        return complete
    }

    private func publishInitial(_ pending: ManagedPendingInstallation, anchor: ManagedDirectory, name: String) throws {
        guard let stage = pending.initialStage, let identity = pending.stagedIdentity else { throw ManagedInstallationError.recoveryRequired }
        let staged = try managedTree(anchor: anchor, relative: stage)
        guard staged.identity.device == identity.device, staged.identity.inode == identity.inode,
              staged.hashes == pending.draft.fileHashes else { throw ManagedInstallationError.modifiedTarget }
        try anchor.revalidate()
        guard renameatx_np(anchor.fd, stage, anchor.fd, name, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0 else {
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

    private func makeRecord(_ request: ManagedDirectoryRequest, id: String, hashes: [String: String],
                            identity: FileIdentity, identities: [String: FileIdentity], address: CentralSkillAddress,
                            entryIdentity: FileIdentity?, migrationSourceID: String?) -> ManagedInstallationRecord {
        let entity = address.directory(home: request.authorization.home)
        var record = ManagedInstallationRecord(id: id, identity: request.identity, assetID: request.assetID, assetName: request.assetName,
            slug: request.slug, bindingID: request.bindingID, revisionID: request.revisionID, automaticUpdates: request.automaticUpdates,
            product: request.authorization.product, scope: request.authorization.scope, homeDirectory: request.authorization.home,
            projectDirectory: request.authorization.projectDirectory, configurationRoot: request.authorization.configurationRoot,
            rootURL: request.authorization.rootURL, entityURL: request.authorization.rootURL.appendingPathComponent(request.slug),
            logicalRoot: request.authorization.logicalRoot, outputDigest: request.outputDigest,
            fileHashes: hashes, filesystemIdentity: identity, fileIdentities: identities, updatedAt: now(),
            planID: request.planID, operationID: request.operationID, attemptID: request.attemptID,
            ownerSetDigest: request.ownerSetDigest, targetGroupID: request.targetGroupID,
            receiptPending: request.receiptPending, persistedOrigin: request.origin)
        record.centralEntityKey = address.key
        record.centralEntityURL = entity
        record.entryIdentity = entryIdentity
        record.linkTarget = entity.path
        record.contentChannel = address.channel.recordValue
        record.migrationSourceID = migrationSourceID
        return record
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

    func uninstall(id: String, identity: ManagedInstallationIdentity, authorization: ManagedInstallationAuthorization,
                   access: LocalInstallationAccess? = nil) throws {
        try removeInstallation(id: id, identity: identity, authorization: authorization, access: access, externalOnly: false)
    }

    func uninstallExternal(id: String, identity: ManagedInstallationIdentity, authorization: ManagedInstallationAuthorization,
                           access: LocalInstallationAccess? = nil) throws {
        try removeInstallation(id: id, identity: identity, authorization: authorization, access: access, externalOnly: true)
    }

    private func removeInstallation(id: String, identity: ManagedInstallationIdentity, authorization: ManagedInstallationAuthorization,
                                    access: LocalInstallationAccess?, externalOnly: Bool) throws {
        try checkAccess(access); try validateManagedIdentity(identity)
        let files = ManagedRecordFiles(directory: stateDirectory), lock = try files.lock(); defer { lock.release() }
        var body = try files.load()
        let anchor = try ManagedDirectory(url: authorization.rootURL, create: false)
        if let removal = body.removals?.first(where: { $0.record.id == id }) {
            guard removal.record.identity == identity, removal.record.product == authorization.product,
                  removal.record.rootURL.path == authorization.rootURL.path else { throw ManagedInstallationError.ownershipMismatch }
            try finishRemoval(removal, body: &body, files: files, anchor: anchor)
            return
        }
        guard let record = body.records.first(where: { $0.id == id }), record.identity == identity,
              record.product == authorization.product, record.rootURL.path == authorization.rootURL.path else { throw ManagedInstallationError.ownershipMismatch }
        if externalOnly, case .externalPlugin = record.origin {} else if externalOnly { throw ManagedInstallationError.ownershipMismatch }
        guard !body.pending.contains(where: { $0.phase != "abandoned" && sameTarget($0.draft, authorization, record.slug) }) else { throw ManagedInstallationError.recoveryRequired }
        _ = try requireIntact(record, anchor: anchor)
        try checkAccess(access)
        let removal = ManagedPendingRemoval(record: record, capturedName: ".agenthub-removed-" + UUID().uuidString,
            removesLink: record.centralEntityKey != nil)
        body.removals = (body.removals ?? []) + [removal]; try files.save(body)
        try finishRemoval(removal, body: &body, files: files, anchor: anchor)
    }

    private func recoverRemovals(identity: ManagedInstallationIdentity, authorization: ManagedInstallationAuthorization,
                                 body: inout ManagedRecordBody, files: ManagedRecordFiles, anchor: ManagedDirectory) throws {
        for removal in body.removals ?? [] where removal.record.identity == identity && removal.record.product == authorization.product && removal.record.rootURL.path == authorization.rootURL.path {
            try finishRemoval(removal, body: &body, files: files, anchor: anchor)
        }
    }

    private func finishRemoval(_ removal: ManagedPendingRemoval, body: inout ManagedRecordBody,
                               files: ManagedRecordFiles, anchor: ManagedDirectory) throws {
        if removal.removesLink == true || removal.record.centralEntityKey != nil {
            try finishLinkRemoval(removal, body: &body, files: files, anchor: anchor)
            return
        }
        let record = removal.record, backend = try AnchoredRoot.open(url: anchor.url)
        if !(try backend.exists(relativePath: removal.capturedName)) {
            _ = try requireIntact(record, anchor: anchor)
            try anchor.revalidate()
            guard renameatx_np(anchor.fd, record.slug, anchor.fd, removal.capturedName, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0,
                  fsync(anchor.fd) == 0 else { throw ManagedInstallationError.recoveryRequired }
        }
        let captured = try managedTree(anchor: anchor, relative: removal.capturedName)
        guard captured.identity == record.filesystemIdentity, captured.hashes == record.fileHashes,
              captured.identities == record.fileIdentities else {
            // A competing rename must not strand a foreign target under our
            // recovery name. Restore it only with exclusive publication.
            try anchor.revalidate()
            _ = renameatx_np(anchor.fd, removal.capturedName, anchor.fd, record.slug, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY))
            _ = fsync(anchor.fd)
            throw ManagedInstallationError.modifiedTarget
        }
        guard !(try backend.exists(relativePath: record.slug)) else { throw ManagedInstallationError.modifiedTarget }
        if record.manifestReferenceOwned == true {
            if let other = body.records.firstIndex(where: { $0.id != record.id && $0.rootURL.path == record.rootURL.path }) {
                body.records[other].manifestReferenceOwned = true
            } else {
                let authorization = try ManagedInstallationAuthorization(home: record.homeDirectory, product: record.product,
                    projectDirectory: record.projectDirectory, configurationRoot: record.configurationRoot)
                if let url = authorization.manifestURL {
                    let manifestAnchor = try ManagedDirectory(url: url.deletingLastPathComponent(), create: false)
                    let manifestRoot = try AnchoredRoot.open(url: manifestAnchor.url)
                    let original = try manifestRoot.read(relativePath: url.lastPathComponent)
                    do {
                        let bytes = try SkillsManifestEditor.removing(original: original, packagePath: record.rootURL.path)
                        let attempt = try manifestRoot.stageReplace(relativePath: url.lastPathComponent, newBytes: bytes,
                            expected: ExpectedFile(sha256: ContentDigest.bytes(original), identity: manifestRoot.fileIdentity(relativePath: url.lastPathComponent)))
                        guard case .committed = try manifestRoot.commitReplace(attempt.id) else { throw ManagedInstallationError.recoveryRequired }
                    } catch ManifestEditError.notFound { /* A prior admitted removal already committed this edit. */ }
                    catch { throw ManagedInstallationError.modifiedTarget }
                }
            }
        }
        // Retain the private captured directory as a recovery copy. Never follow
        // or recursively delete through a mutable Agent directory path.
        body.records.removeAll { $0.id == record.id }
        body.removals?.removeAll { $0.record.id == record.id }; try files.save(body)
    }

    private func finishLinkRemoval(_ removal: ManagedPendingRemoval, body: inout ManagedRecordBody,
                                   files: ManagedRecordFiles, anchor: ManagedDirectory) throws {
        let record = removal.record
        let backend = try AnchoredRoot.open(url: anchor.url)
        if try backend.exists(relativePath: record.slug) {
            _ = try requireIntact(record, anchor: anchor)
            let node = try backend.symlinkNode(relativePath: record.slug)
            guard node.identity == record.entryIdentity, node.target == record.linkTarget else { throw ManagedInstallationError.modifiedTarget }
            try backend.unlinkSymlink(relativePath: record.slug, expected: node.identity)
        }
        if let key = record.centralEntityKey {
            let keep = body.records.contains { $0.id != record.id && $0.centralEntityKey == key }
            try releaseCentralInstallation(home: record.homeDirectory, key: key, installationID: record.id, keepEntity: keep)
        }
        if record.manifestReferenceOwned == true {
            if let other = body.records.firstIndex(where: { $0.id != record.id && $0.rootURL.path == record.rootURL.path }) {
                body.records[other].manifestReferenceOwned = true
            } else {
                let authorization = try ManagedInstallationAuthorization(home: record.homeDirectory, product: record.product,
                    projectDirectory: record.projectDirectory, configurationRoot: record.configurationRoot)
                if let url = authorization.manifestURL {
                    let manifestAnchor = try ManagedDirectory(url: url.deletingLastPathComponent(), create: false)
                    let manifestRoot = try AnchoredRoot.open(url: manifestAnchor.url)
                    let original = try manifestRoot.read(relativePath: url.lastPathComponent)
                    do {
                        let bytes = try SkillsManifestEditor.removing(original: original, packagePath: record.rootURL.path)
                        let attempt = try manifestRoot.stageReplace(relativePath: url.lastPathComponent, newBytes: bytes,
                            expected: ExpectedFile(sha256: ContentDigest.bytes(original), identity: manifestRoot.fileIdentity(relativePath: url.lastPathComponent)))
                        guard case .committed = try manifestRoot.commitReplace(attempt.id) else { throw ManagedInstallationError.recoveryRequired }
                    } catch ManifestEditError.notFound {}
                    catch { throw ManagedInstallationError.modifiedTarget }
                }
            }
        }
        body.records.removeAll { $0.id == record.id }
        body.removals?.removeAll { $0.record.id == record.id }
        try files.save(body)
    }

    private func recoverCentral(pending: inout ManagedPendingInstallation, index: Int, identity: ManagedInstallationIdentity,
                                authorization: ManagedInstallationAuthorization, body: inout ManagedRecordBody, files: ManagedRecordFiles,
                                agent: ManagedDirectory, access: LocalInstallationAccess?) throws -> ManagedInstallationRecord? {
        guard let key = pending.draft.centralEntityKey else { throw ManagedInstallationError.recoveryRequired }
        let skills = try CentralSkillRoot(home: authorization.home)
        defer { skills.release() }
        try checkAccess(access)
        if let attempt = pending.backendAttemptID {
            let phase = try skills.backend.phase(of: attempt)
            if phase == .prepared || phase == .staged || phase == .aborted {
                body.pending[index].phase = "abandoned"; try files.save(body); return nil
            }
            guard phase != .conflict else { throw ManagedInstallationError.modifiedTarget }
            if phase != .committed {
                guard pending.phase == "commitAdmitted" || pending.phase == "filesCommitted" else { throw ManagedInstallationError.recoveryRequired }
                guard case .committed = try runBackend({ try skills.backend.commitDirectorySwitch(attempt) }) else { throw ManagedInstallationError.recoveryRequired }
            }
        } else if pending.initialStage != nil {
            let current = try? skills.backend.fileIdentity(relativePath: key)
            let published = current?.kind == .directory && current?.device == pending.stagedIdentity?.device && current?.inode == pending.stagedIdentity?.inode
            if published != true {
                if pending.phase == "commitAdmitted" || pending.phase == "filesCommitted" {
                    try publishInitial(pending, anchor: skills.directory, name: key)
                } else {
                    body.pending[index].phase = "abandoned"; try files.save(body); return nil
                }
            }
        } else if !(try skills.backend.exists(relativePath: key)) {
            body.pending[index].phase = "abandoned"; try files.save(body); return nil
        }
        if let captured = pending.legacyCapturedName {
            try parkLegacyDirectory(slug: pending.draft.slug, captured: captured, expected: nil, agent: agent)
        }
        guard let target = pending.draft.linkTarget ?? pending.draft.centralEntityURL?.path else { throw ManagedInstallationError.recoveryRequired }
        let entry = try ensureEntrySymlink(backend: try AnchoredRoot.open(url: agent.url), slug: pending.draft.slug, target: target, owned: nil)
        let installed = try managedTree(anchor: skills.directory, relative: key)
        guard installed.hashes == pending.draft.fileHashes, installed.identity.device == pending.stagedIdentity?.device,
              installed.identity.inode == pending.stagedIdentity?.inode else { throw ManagedInstallationError.modifiedTarget }
        if body.records.contains(where: { $0.id == pending.draft.id }) || pending.manifestReferenceWasPresent == true {
            try requireManifestReference(authorization)
        }
        try commitManifest(prepareManifest(authorization))
        try requireManifestReference(authorization)
        var complete = pending.draft
        complete.fileHashes = installed.hashes
        complete.fileIdentities = installed.identities
        complete.filesystemIdentity = installed.identity
        complete.entryIdentity = entry
        complete.linkTarget = target
        complete.updatedAt = now()
        guard let channel = CentralSkillChannel.parse(complete.contentChannel) else { throw ManagedInstallationError.corruptState }
        let (address, origin) = centralInstallAddress(complete, channel: channel)
        for index in body.records.indices where body.records[index].centralEntityKey == key && body.records[index].id != complete.id
            && body.records[index].contentChannel == complete.contentChannel {
            guard body.records[index].fileHashes != installed.hashes || body.records[index].filesystemIdentity != installed.identity else { continue }
            body.records[index].fileHashes = installed.hashes
            body.records[index].fileIdentities = installed.identities
            body.records[index].filesystemIdentity = installed.identity
            body.records[index].outputDigest = complete.outputDigest
            body.records[index].revisionID = complete.revisionID
            body.records[index].updatedAt = complete.updatedAt
            switch body.records[index].origin {
            case .hubCheckout: break
            case .hubRevision(let asset, _, let binding, let plan, let operation, let attempt, let owners, let group):
                body.records[index].origin = .hubRevision(assetID: asset, revisionID: complete.revisionID, bindingID: binding,
                    planID: plan, operationID: operation, attemptID: attempt, ownerSetDigest: owners, targetGroupID: group)
            case .externalPlugin(let plugin, let external, let name, let hub, let version, _):
                body.records[index].origin = .externalPlugin(pluginID: plugin, externalID: external, externalName: name,
                    hubAssetID: hub, upstreamVersion: version, contentDigest: complete.outputDigest)
            }
        }
        body.records.removeAll { $0.id == complete.id }
        body.records.append(complete)
        try noteInstalled(skills: skills, address: address, origin: origin, slug: complete.slug,
            digest: ContentDigest.treeHashes(installed.hashes), installationID: complete.id, migrationSourceID: complete.migrationSourceID)
        body.pending.remove(at: index)
        try files.save(body)
        return complete
    }
}

struct ManagedInstallerHooks: Sendable {
    var afterPrepared: (@Sendable () throws -> Void)? = nil
    var afterStaging: (@Sendable () throws -> Void)? = nil
    var beforeCommit: (@Sendable () throws -> Void)? = nil
    var afterCommit: (@Sendable () throws -> Void)? = nil
}

struct ManagedTreeSnapshot {
    let identity: FileIdentity
    let hashes: [String: String]
    let identities: [String: FileIdentity]
}

/// Bounded, descriptor-relative observation. Empty/extra directories, symlinks,
/// devices and hardlink/identity changes cannot be silently lost by a whole-tree update.
func managedTree(anchor: ManagedDirectory, relative: String) throws -> ManagedTreeSnapshot {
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
