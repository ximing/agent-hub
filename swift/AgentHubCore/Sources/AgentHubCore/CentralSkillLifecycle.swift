import Darwin
import FileBackend
import Foundation

func runBackend<T>(_ body: () throws -> T) throws -> T {
    do { return try body() }
    catch let error as FileBackendError {
        switch error.code {
        case .externalWriteConflict: throw ManagedInstallationError.modifiedTarget
        case .recoveryRequired: throw ManagedInstallationError.recoveryRequired
        case .notFound: throw ManagedInstallationError.missingTarget
        default: throw ManagedInstallationError.io(error.message)
        }
    }
}

/// A real directory can be replaced. A symlink is not a selected directory and is not opened.
func selectedRealSkillDirectory(_ backend: AnchoredRoot, _ slug: String) throws -> Bool {
    guard try backend.exists(relativePath: slug) else { return false }
    if (try? backend.symlinkNode(relativePath: slug)) != nil { return false }
    return try backend.fileIdentity(relativePath: slug).kind == .directory
}

func parkLegacyDirectory(slug: String, captured: String, expected: FileIdentity?, agent: ManagedDirectory) throws {
    let backend = try AnchoredRoot.open(url: agent.url)
    guard try backend.exists(relativePath: slug) else {
        if try backend.exists(relativePath: captured) { return }
        throw ManagedInstallationError.missingTarget
    }
    if (try? backend.symlinkNode(relativePath: slug)) != nil { return }
    let identity = try backend.fileIdentity(relativePath: slug)
    guard identity.kind == .directory, expected == nil || identity == expected else { throw ManagedInstallationError.modifiedTarget }
    guard !(try backend.exists(relativePath: captured)) else { throw ManagedInstallationError.recoveryRequired }
    try agent.revalidate()
    guard renameatx_np(agent.fd, slug, agent.fd, captured, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0, fsync(agent.fd) == 0 else {
        throw ManagedInstallationError.io("park previous skill directory")
    }
}

func noteInstalled(skills: CentralSkillRoot, address: CentralSkillAddress, origin: CentralSkillOrigin, slug: String,
                   digest: String, installationID: String, migrationSourceID: String?) throws {
    var catalog = try skills.catalog()
    var entry = catalog.entities[address.key] ?? CentralSkillCatalogEntry(kind: origin.kind, serviceURL: origin.serviceURL,
        accountID: origin.accountID, assetID: origin.assetID, pluginID: origin.pluginID, externalID: origin.externalID,
        channel: address.channel.recordValue, pin: channelPin(address.channel), digest: digest, slug: slug,
        installations: [], checkouts: [], migrationSourceID: migrationSourceID)
    entry.digest = digest
    entry.slug = slug
    entry.channel = address.channel.recordValue
    entry.pin = channelPin(address.channel)
    entry.kind = origin.kind
    entry.serviceURL = origin.serviceURL
    entry.accountID = origin.accountID
    entry.assetID = origin.assetID
    entry.pluginID = origin.pluginID
    entry.externalID = origin.externalID
    entry.migrationSourceID = migrationSourceID ?? entry.migrationSourceID
    if !entry.installations.contains(installationID) { entry.installations.append(installationID) }
    catalog.entities[address.key] = entry
    try skills.saveCatalog(catalog)
}

func refreshSharers(_ body: inout ManagedRecordBody, from complete: ManagedInstallationRecord) {
    guard let key = complete.centralEntityKey else { return }
    for index in body.records.indices where body.records[index].centralEntityKey == key && body.records[index].id != complete.id
        && body.records[index].contentChannel == complete.contentChannel {
        if body.records[index].filesystemIdentity == complete.filesystemIdentity && body.records[index].fileHashes == complete.fileHashes {
            guard case .externalPlugin(_, _, _, _, let oldVersion, _) = body.records[index].origin,
                  case .externalPlugin(_, _, _, _, let newVersion, _) = complete.origin, oldVersion != newVersion else { continue }
        }
        body.records[index].fileHashes = complete.fileHashes
        body.records[index].fileIdentities = complete.fileIdentities
        body.records[index].filesystemIdentity = complete.filesystemIdentity
        body.records[index].outputDigest = complete.outputDigest
        body.records[index].revisionID = complete.revisionID
        body.records[index].updatedAt = complete.updatedAt
        switch body.records[index].origin {
        case .hubCheckout: break
        case .hubRevision(let asset, _, let binding, let plan, let operation, let attempt, let owners, let group):
            body.records[index].origin = .hubRevision(assetID: asset, revisionID: complete.revisionID, bindingID: binding,
                planID: plan, operationID: operation, attemptID: attempt, ownerSetDigest: owners, targetGroupID: group)
        case .externalPlugin(let plugin, let external, let name, let hub, _, _):
            guard case .externalPlugin(_, _, _, _, let version, _) = complete.origin else { continue }
            body.records[index].origin = .externalPlugin(pluginID: plugin, externalID: external, externalName: name,
                hubAssetID: hub, upstreamVersion: version, contentDigest: complete.outputDigest)
        }
    }
}

func channelPin(_ channel: CentralSkillChannel) -> String? {
    if case .pin(let id) = channel { return id }
    return nil
}

/// Moves intact ledger-owned real directories into the central store and replaces each selected entry with a symlink.
/// Unmanaged names, broken links, and externally modified trees are left untouched. The ledger is saved after each conversion.
func migrateLegacyInstallationRecords(_ body: inout ManagedRecordBody, files: ManagedRecordFiles) throws -> Bool {
    let pending = Set(body.pending.filter { $0.phase != "abandoned" }.map { $0.draft.rootURL.path + "\n" + $0.draft.slug })
    let indices = body.records.indices.filter { body.records[$0].centralEntityKey == nil && !pending.contains(body.records[$0].rootURL.path + "\n" + body.records[$0].slug) }
    guard !indices.isEmpty else { return false }
    var groups: [String: [Int]] = [:]
    for index in indices { groups[migrationGroup(body.records[index]), default: []].append(index) }
    var changed = false
    for members in groups.values {
        let ordered = members.sorted { lhs, rhs in
            let left = body.records[lhs], right = body.records[rhs]
            if left.updatedAt != right.updatedAt { return left.updatedAt > right.updatedAt }
            return left.id < right.id
        }
        guard let sourceIndex = ordered.first(where: { intactLegacy($0, body: body) != nil }) else { continue }
        let source = body.records[sourceIndex]
        let channel: CentralSkillChannel = source.automaticUpdates ? .follow : .pin(centralPinID(source))
        let (address, origin) = centralInstallAddress(source, channel: channel)
        let skills = try CentralSkillRoot(home: source.homeDirectory)
        var failed = false
        do {
            let installed: ManagedTreeSnapshot
            if try skills.backend.exists(relativePath: address.key) {
                let live = try managedTree(anchor: skills.directory, relative: address.key)
                guard live.hashes == source.fileHashes else { skills.release(); continue }
                installed = live
                try convertLegacyRecord(sourceIndex, body: &body, skills: skills, address: address, origin: origin, installed: installed, sourceID: source.id)
            } else {
                let agent = try ManagedDirectory(url: source.rootURL, create: false)
                try moveLegacyToEntity(agent: agent, slug: source.slug, skills: skills, key: address.key, expected: source.filesystemIdentity)
                do {
                    installed = try managedTree(anchor: skills.directory, relative: address.key)
                    let target = address.directory(home: source.homeDirectory).path
                    let entry = try ensureEntrySymlink(backend: try AnchoredRoot.open(url: agent.url), slug: source.slug, target: target, owned: nil)
                    assignCentral(&body.records[sourceIndex], address: address, home: source.homeDirectory, installed: installed, entry: entry, migrationSourceID: source.id)
                    try noteInstalled(skills: skills, address: address, origin: origin, slug: source.slug,
                        digest: ContentDigest.treeHashes(installed.hashes), installationID: source.id, migrationSourceID: source.id)
                } catch {
                    let agentBackend = try? AnchoredRoot.open(url: agent.url)
                    if let agentBackend, let node = try? agentBackend.symlinkNode(relativePath: source.slug),
                       node.target == address.directory(home: source.homeDirectory).path {
                        try? agentBackend.unlinkSymlink(relativePath: source.slug, expected: node.identity)
                    }
                    if (try? agentBackend?.exists(relativePath: source.slug)) != true,
                       (try? skills.backend.exists(relativePath: address.key)) == true {
                        try? skills.directory.revalidate()
                        _ = renameatx_np(skills.directory.fd, address.key, agent.fd, source.slug, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY))
                    }
                    throw error
                }
            }
            try files.save(body)
            changed = true
            for index in ordered where index != sourceIndex && intactLegacy(index, body: body)?.hashes == installed.hashes {
                try convertLegacyRecord(index, body: &body, skills: skills, address: address, origin: origin, installed: installed, sourceID: source.id)
                try files.save(body)
            }
        } catch {
            failed = true
            skills.release()
            throw error
        }
        if !failed { skills.release() }
    }
    return changed
}

func retargetContentChannel(_ record: inout ManagedInstallationRecord, peers: [ManagedInstallationRecord], enabled: Bool) throws {
    guard record.centralEntityKey != nil else { record.automaticUpdates = enabled; return }
    if record.automaticUpdates == enabled { return }
    let channel: CentralSkillChannel = enabled ? .follow : .pin(centralPinID(record))
    let (address, origin) = centralInstallAddress(record, channel: channel)
    guard let oldKey = record.centralEntityKey else { return }
    let current: CentralSkillChannel = record.automaticUpdates ? .follow : .pin(centralPinID(record))
    // A schema-1 record can decode as a Hub origin while its directory key still belongs to the
    // install that wrote it. Do not move that directory onto a different origin.
    guard centralInstallAddress(record, channel: current).0.key == oldKey else {
        record.automaticUpdates = enabled
        return
    }
    if address.key == oldKey { record.automaticUpdates = enabled; return }
    let agent = try ManagedDirectory(url: record.rootURL, create: false)
    let currentRoot = try ManagedDirectory(url: centralSkillsRoot(record.homeDirectory), create: false)
    let live = try managedTree(anchor: currentRoot, relative: oldKey)
    // The entity directory itself must still be the one we installed. A local edit inside it is
    // kept: this path only moves that directory to the other version slot and does not write upstream bytes.
    guard live.identity == record.filesystemIdentity else { throw ManagedInstallationError.modifiedTarget }
    let agentBackend = try AnchoredRoot.open(url: agent.url)
    let node = try agentBackend.symlinkNode(relativePath: record.slug)
    guard node.identity == record.entryIdentity, node.target == record.linkTarget else { throw ManagedInstallationError.modifiedTarget }
    let skills = try CentralSkillRoot(home: record.homeDirectory)
    defer { skills.release() }
    let catalog = try skills.catalog()
    if let destination = catalog.entities[address.key], destination.channel != address.channel.recordValue {
        throw ManagedInstallationError.versionConflict
    }
    let others = !peers.isEmpty || !(catalog.entities[oldKey]?.checkouts.isEmpty ?? true)
        || !(catalog.entities[oldKey]?.installations.filter { $0 != record.id }.isEmpty ?? true)
    let destinationExists = try skills.backend.exists(relativePath: address.key)
    if destinationExists {
        let destinationTree = try managedTree(anchor: skills.directory, relative: address.key)
        if let entry = catalog.entities[address.key], ContentDigest.treeHashes(destinationTree.hashes) != entry.digest {
            throw ManagedInstallationError.modifiedTarget
        }
        try retargetRecord(&record, skills: skills, agentBackend: agentBackend, address: address, origin: origin, installed: destinationTree)
        try moveCatalogInstallation(skills: skills, from: oldKey, to: address.key, record: record, origin: origin, retireSource: !others)
        return
    }
    if !others {
        let oldTarget = record.linkTarget
        try renameSkillKey(skills: skills, from: oldKey, to: address.key)
        do {
            let installed = try managedTree(anchor: skills.directory, relative: address.key)
            try retargetRecord(&record, skills: skills, agentBackend: agentBackend, address: address, origin: origin, installed: installed)
            try moveCatalogInstallation(skills: skills, from: oldKey, to: address.key, record: record, origin: origin, retireSource: true)
        } catch {
            if (try? skills.backend.exists(relativePath: address.key)) == true {
                try? renameSkillKey(skills: skills, from: address.key, to: oldKey)
            }
            if let oldTarget, let node = try? agentBackend.symlinkNode(relativePath: record.slug), node.target != oldTarget {
                _ = try? agentBackend.replaceSymlink(relativePath: record.slug, expected: node.identity, target: oldTarget)
            }
            throw error
        }
        return
    }
    try cloneSkillKey(skills: skills, from: oldKey, to: address.key)
    let installed = try managedTree(anchor: skills.directory, relative: address.key)
    try retargetRecord(&record, skills: skills, agentBackend: agentBackend, address: address, origin: origin, installed: installed)
    try moveCatalogInstallation(skills: skills, from: oldKey, to: address.key, record: record, origin: origin, retireSource: false)
}

private func migrationGroup(_ record: ManagedInstallationRecord) -> String {
    let channel = record.automaticUpdates ? "follow" : "pin:" + centralPinID(record)
    switch record.origin {
    case .hubRevision, .hubCheckout:
        return "hub\n\(record.identity.serviceURL)\n\(record.identity.accountID)\n\(record.assetID)\n\(channel)"
    case .externalPlugin(let plugin, let external, _, _, _, _):
        return "ext\n\(plugin)\n\(external)\n\(channel)"
    }
}

private func intactLegacy(_ index: Int, body: ManagedRecordBody) -> ManagedTreeSnapshot? {
    let record = body.records[index]
    guard record.centralEntityKey == nil, let agent = try? ManagedDirectory(url: record.rootURL, create: false),
          let tree = try? managedTree(anchor: agent, relative: record.slug),
          tree.identity == record.filesystemIdentity, tree.hashes == record.fileHashes,
          tree.identities == record.fileIdentities else { return nil }
    return tree
}

private func moveLegacyToEntity(agent: ManagedDirectory, slug: String, skills: CentralSkillRoot, key: String, expected: FileIdentity) throws {
    let identity = try AnchoredRoot.open(url: agent.url).fileIdentity(relativePath: slug)
    guard identity == expected, identity.kind == .directory else { throw ManagedInstallationError.modifiedTarget }
    try agent.revalidate(); try skills.directory.revalidate()
    guard renameatx_np(agent.fd, slug, skills.directory.fd, key, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0,
          fsync(agent.fd) == 0, fsync(skills.directory.fd) == 0 else { throw ManagedInstallationError.io("move skill into central store") }
}

private func convertLegacyRecord(_ index: Int, body: inout ManagedRecordBody, skills: CentralSkillRoot, address: CentralSkillAddress,
                                 origin: CentralSkillOrigin, installed: ManagedTreeSnapshot, sourceID: String) throws {
    let record = body.records[index]
    let agent = try ManagedDirectory(url: record.rootURL, create: false)
    let captured = ".agenthub-removed-" + UUID().uuidString
    try parkLegacyDirectory(slug: record.slug, captured: captured, expected: record.filesystemIdentity, agent: agent)
    let target = address.directory(home: record.homeDirectory).path
    let entry = try ensureEntrySymlink(backend: try AnchoredRoot.open(url: agent.url), slug: record.slug, target: target, owned: nil)
    assignCentral(&body.records[index], address: address, home: record.homeDirectory, installed: installed, entry: entry, migrationSourceID: sourceID)
    try noteInstalled(skills: skills, address: address, origin: origin, slug: record.slug,
        digest: ContentDigest.treeHashes(installed.hashes), installationID: record.id, migrationSourceID: sourceID)
}

private func assignCentral(_ record: inout ManagedInstallationRecord, address: CentralSkillAddress, home: URL,
                           installed: ManagedTreeSnapshot, entry: FileIdentity, migrationSourceID: String) {
    record.centralEntityKey = address.key
    record.centralEntityURL = address.directory(home: home)
    record.linkTarget = record.centralEntityURL?.path
    record.contentChannel = address.channel.recordValue
    record.entryIdentity = entry
    record.filesystemIdentity = installed.identity
    record.fileHashes = installed.hashes
    record.fileIdentities = installed.identities
    record.migrationSourceID = migrationSourceID
}

private func renameSkillKey(skills: CentralSkillRoot, from: String, to: String) throws {
    try skills.directory.revalidate()
    guard renameatx_np(skills.directory.fd, from, skills.directory.fd, to, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0,
          fsync(skills.directory.fd) == 0 else { throw ManagedInstallationError.io("rename central skill") }
}

private func cloneSkillKey(skills: CentralSkillRoot, from: String, to: String) throws {
    let source = try managedTree(anchor: skills.directory, relative: from)
    let stage = ".agenthub-stage-" + UUID().uuidString
    for path in source.hashes.keys.sorted() {
        let bytes = try skills.backend.read(relativePath: from + "/" + path)
        _ = try skills.backend.createFile(relativePath: stage + "/" + path, bytes: bytes)
        if let identity = source.identities[path], identity.mode & 0o111 != 0 {
            let url = skills.directory.url.appendingPathComponent(stage).appendingPathComponent(path)
            let parent = try ManagedDirectory(url: url.deletingLastPathComponent(), create: false)
            let fd = openat(parent.fd, url.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw ManagedInstallationError.io("copy executable") }
            defer { close(fd) }
            guard fchmod(fd, 0o700) == 0, fsync(fd) == 0 else { throw ManagedInstallationError.io("copy executable") }
        }
    }
    try renameSkillKey(skills: skills, from: stage, to: to)
}

private func retargetRecord(_ record: inout ManagedInstallationRecord, skills: CentralSkillRoot, agentBackend: AnchoredRoot,
                            address: CentralSkillAddress, origin: CentralSkillOrigin, installed: ManagedTreeSnapshot) throws {
    let target = address.directory(home: record.homeDirectory).path
    let entry = try ensureEntrySymlink(backend: agentBackend, slug: record.slug, target: target, owned: record.entryIdentity)
    record.centralEntityKey = address.key
    record.centralEntityURL = address.directory(home: record.homeDirectory)
    record.linkTarget = target
    record.contentChannel = address.channel.recordValue
    record.entryIdentity = entry
    record.filesystemIdentity = installed.identity
    record.fileHashes = installed.hashes
    record.fileIdentities = installed.identities
    record.automaticUpdates = address.channel == .follow
    _ = skills
    _ = origin
}

func migrateLegacyInstallations(_ body: inout ManagedRecordBody, files: ManagedRecordFiles) throws -> Bool {
    try migrateLegacyInstallationRecords(&body, files: files)
}

private func moveCatalogInstallation(skills: CentralSkillRoot, from: String, to: String, record: ManagedInstallationRecord,
                                     origin: CentralSkillOrigin, retireSource: Bool) throws {
    var catalog = try skills.catalog()
    if var source = catalog.entities[from] {
        source.installations.removeAll { $0 == record.id }
        if retireSource && source.installations.isEmpty && source.checkouts.isEmpty {
            catalog.entities.removeValue(forKey: from)
            if try skills.backend.exists(relativePath: from), try skills.backend.fileIdentity(relativePath: from).kind == .directory {
                let parked = ".agenthub-removed-" + UUID().uuidString
                try? renameSkillKey(skills: skills, from: from, to: parked)
            }
        } else { catalog.entities[from] = source }
    }
    let digest = ContentDigest.treeHashes(record.fileHashes)
    var entry = catalog.entities[to] ?? CentralSkillCatalogEntry(kind: origin.kind, serviceURL: origin.serviceURL,
        accountID: origin.accountID, assetID: origin.assetID, pluginID: origin.pluginID, externalID: origin.externalID,
        channel: record.contentChannel ?? "follow", pin: record.contentChannel.flatMap { CentralSkillChannel.parse($0)?.pin },
        digest: digest, slug: record.slug, installations: [], checkouts: [], migrationSourceID: record.migrationSourceID)
    entry.channel = record.contentChannel ?? entry.channel
    entry.pin = record.contentChannel.flatMap { CentralSkillChannel.parse($0)?.pin }
    entry.digest = digest
    entry.slug = record.slug
    if !entry.installations.contains(record.id) { entry.installations.append(record.id) }
    catalog.entities[to] = entry
    try skills.saveCatalog(catalog)
}

private extension CentralSkillChannel {
    var pin: String? { if case .pin(let id) = self { return id }; return nil }
}
