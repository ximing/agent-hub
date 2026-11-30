import Darwin
import FileBackend
import Foundation

/// One updatable group owns one directory under `~/.agent-hub/skills/<key>`.
/// `follow` is the moving head. `pin` is a frozen revision and never shares that directory.
enum CentralSkillChannel: Equatable, Sendable {
    case follow
    case pin(String)

    var storageToken: String {
        switch self {
        case .follow: return "follow"
        case .pin(let id): return "pin\n\(id)"
        }
    }

    var recordValue: String {
        switch self {
        case .follow: return "follow"
        case .pin(let id): return "pin:\(id)"
        }
    }

    static func parse(_ raw: String?) -> CentralSkillChannel? {
        guard let raw else { return nil }
        if raw == "follow" { return .follow }
        guard raw.hasPrefix("pin:"), raw.count > 4 else { return nil }
        return .pin(String(raw.dropFirst(4)))
    }
}

struct CentralSkillAddress: Equatable, Sendable {
    var key: String
    var channel: CentralSkillChannel

    func directory(home: URL) -> URL {
        managedCanonicalURL(centralSkillsRoot(home).appendingPathComponent(key, isDirectory: true))
    }
}

func centralSkillsRoot(_ home: URL) -> URL {
    joinedURL(home, ".agent-hub/skills")
}

func centralSkillKeyIsValid(_ key: String) -> Bool {
    key.count == 33 && (key.hasPrefix("h") || key.hasPrefix("e"))
        && key.dropFirst().allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
}

func hubSkillAddress(serviceURL: String, accountID: String, assetID: String, channel: CentralSkillChannel) -> CentralSkillAddress {
    let service = LocalInstallationStore.normalizeServiceURL(serviceURL)
    return centralSkillAddress(prefix: "h", kind: "hub", material: "\(service)\n\(accountID)\n\(assetID)", channel: channel)
}

func externalSkillAddress(pluginID: String, externalID: String, channel: CentralSkillChannel) -> CentralSkillAddress {
    centralSkillAddress(prefix: "e", kind: "ext", material: "\(pluginID)\n\(externalID)", channel: channel)
}

func centralPinID(_ record: ManagedInstallationRecord) -> String {
    switch record.origin {
    case .externalPlugin(_, _, _, _, _, let digest): return digest
    case .hubRevision, .hubCheckout: return record.revisionID
    }
}

func centralInstallAddress(_ request: ManagedDirectoryRequest) -> (CentralSkillAddress, CentralSkillOrigin) {
    switch request.origin {
    case .externalPlugin(let plugin, let external, _, _, _, _):
        let channel: CentralSkillChannel = request.automaticUpdates ? .follow : .pin(request.outputDigest)
        return (externalSkillAddress(pluginID: plugin, externalID: external, channel: channel),
            CentralSkillOrigin(kind: "external", serviceURL: nil, accountID: nil, assetID: nil, pluginID: plugin, externalID: external))
    case .hubRevision, .hubCheckout:
        let channel: CentralSkillChannel = request.automaticUpdates ? .follow : .pin(request.revisionID)
        return (hubSkillAddress(serviceURL: request.identity.serviceURL, accountID: request.identity.accountID,
            assetID: request.assetID, channel: channel),
            CentralSkillOrigin(kind: "hub", serviceURL: request.identity.serviceURL, accountID: request.identity.accountID,
                assetID: request.assetID, pluginID: nil, externalID: nil))
    }
}

func centralInstallAddress(_ record: ManagedInstallationRecord, channel: CentralSkillChannel) -> (CentralSkillAddress, CentralSkillOrigin) {
    switch record.origin {
    case .externalPlugin(let plugin, let external, _, _, _, _):
        return (externalSkillAddress(pluginID: plugin, externalID: external, channel: channel),
            CentralSkillOrigin(kind: "external", serviceURL: nil, accountID: nil, assetID: nil, pluginID: plugin, externalID: external))
    case .hubRevision, .hubCheckout:
        return (hubSkillAddress(serviceURL: record.identity.serviceURL, accountID: record.identity.accountID,
            assetID: record.assetID, channel: channel),
            CentralSkillOrigin(kind: "hub", serviceURL: record.identity.serviceURL, accountID: record.identity.accountID,
                assetID: record.assetID, pluginID: nil, externalID: nil))
    }
}

private func centralSkillAddress(prefix: String, kind: String, material: String, channel: CentralSkillChannel) -> CentralSkillAddress {
    // Source identity and version channel, not file bytes. A content update keeps this directory name.
    let digest = ContentDigest.text("\(kind)\n\(channel.storageToken)\n\(material)")
    return CentralSkillAddress(key: prefix + String(digest.prefix(32)), channel: channel)
}

struct CentralSkillCatalog: Codable {
    var schemaVersion = 1
    var entities: [String: CentralSkillCatalogEntry] = [:]
}

struct CentralSkillCatalogEntry: Codable, Equatable {
    var kind: String
    var serviceURL: String?
    var accountID: String?
    var assetID: String?
    var pluginID: String?
    var externalID: String?
    var channel: String
    var pin: String?
    var digest: String
    var slug: String
    var installations: [String]
    var checkouts: [String]
    var migrationSourceID: String?
}

struct CentralSkillOrigin: Equatable {
    var kind: String
    var serviceURL: String?
    var accountID: String?
    var assetID: String?
    var pluginID: String?
    var externalID: String?

    func matches(_ entry: CentralSkillCatalogEntry) -> Bool {
        entry.kind == kind && entry.serviceURL == serviceURL && entry.accountID == accountID && entry.assetID == assetID
            && entry.pluginID == pluginID && entry.externalID == externalID
    }
}

/// Holds the cross-process lock for `~/.agent-hub/skills`. Callers that already hold the installation ledger lock must take this second.
final class CentralSkillRoot {
    let directory: ManagedDirectory
    let backend: AnchoredRoot
    private let lock: ManagedFileLock
    private var released = false

    init(home: URL) throws {
        let directory = try ManagedDirectory(url: centralSkillsRoot(home), create: true)
        let lock = try ManagedFileLock(root: directory)
        do {
            backend = try AnchoredRoot.open(url: directory.url)
        } catch {
            lock.release()
            throw error
        }
        self.directory = directory
        self.lock = lock
    }

    func release() {
        guard !released else { return }
        released = true
        lock.release()
    }

    deinit { release() }

    func catalog() throws -> CentralSkillCatalog {
        guard let data = try directory.read("catalog.json", limit: 1_048_576) else { return CentralSkillCatalog() }
        guard let catalog = try? JSONDecoder().decode(CentralSkillCatalog.self, from: data), catalog.schemaVersion == 1,
              catalog.entities.keys.allSatisfy(centralSkillKeyIsValid) else { throw ManagedInstallationError.corruptState }
        return catalog
    }

    func saveCatalog(_ catalog: CentralSkillCatalog) throws {
        var catalog = catalog
        catalog.schemaVersion = 1
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try directory.write("catalog.json", data: try encoder.encode(catalog))
    }
}

func ensureEntrySymlink(backend: AnchoredRoot, slug: String, target: String, owned: FileIdentity?) throws -> FileIdentity {
    guard !(try backend.exists(relativePath: slug)) else {
        let node: (identity: FileIdentity, target: String)
        do { node = try backend.symlinkNode(relativePath: slug) }
        catch { throw owned == nil ? ManagedInstallationError.unownedTarget : ManagedInstallationError.modifiedTarget }
        if node.target == target, owned == nil || node.identity == owned { return node.identity }
        guard let owned, node.identity == owned else {
            throw owned == nil ? ManagedInstallationError.unownedTarget : ManagedInstallationError.modifiedTarget
        }
        return try backend.replaceSymlink(relativePath: slug, expected: owned, target: target)
    }
    return try backend.createSymlink(relativePath: slug, target: target)
}

enum CentralCheckoutPublishError: Error {
    case occupied
    case modified
    case io(String)
}

struct CentralCheckoutPublication {
    var rollback: () throws -> Void
}

/// Publishes checkout bytes into the central entity, then points the legacy checkout path at it.
/// An entity already referenced by an installation is not given a second copy and is not overwritten here.
func publishCentralCheckout(home: URL, address: CentralSkillAddress, origin: CentralSkillOrigin, slug: String,
                            digest: String, checkoutRef: String, compatDirectory: URL, temporary: URL,
                            ownsCompat: Bool) throws -> CentralCheckoutPublication {
    do {
        return try publishCentralCheckoutLocked(home: home, address: address, origin: origin, slug: slug, digest: digest,
            checkoutRef: checkoutRef, compatDirectory: compatDirectory, temporary: temporary, ownsCompat: ownsCompat)
    } catch let error as CentralCheckoutPublishError {
        throw error
    } catch {
        throw CentralCheckoutPublishError.occupied
    }
}

private func publishCentralCheckoutLocked(home: URL, address: CentralSkillAddress, origin: CentralSkillOrigin, slug: String,
                                         digest: String, checkoutRef: String, compatDirectory: URL, temporary: URL,
                                         ownsCompat: Bool) throws -> CentralCheckoutPublication {
    let root = try CentralSkillRoot(home: home)
    defer { root.release() }
    let target = address.directory(home: home).path
    var catalog = try root.catalog()
    let previousCatalog = catalog
    let installed = !(catalog.entities[address.key]?.installations.isEmpty ?? true)
    if let entry = catalog.entities[address.key], try root.backend.exists(relativePath: address.key) {
        let live = try liveDigest(root, key: address.key)
        // An edited entity that an installation owns is not replaced. A checkout-only entity can be rewritten by an explicit checkout.
        if live != entry.digest && installed { throw CentralCheckoutPublishError.modified }
    }
    if installed {
        guard try root.backend.exists(relativePath: address.key) else { throw CentralCheckoutPublishError.occupied }
        let live = try liveDigest(root, key: address.key)
        // An installation owns these bytes. A checkout may point at them, but it cannot fork a second copy.
        if live != digest { throw CentralCheckoutPublishError.modified }
        let compat = try attachCompat(compatDirectory: compatDirectory, target: target, ownsCompat: ownsCompat)
        if var entry = catalog.entities[address.key] {
            entry.checkouts.appendUnique(checkoutRef)
            entry.slug = slug
            catalog.entities[address.key] = entry
        }
        try root.saveCatalog(catalog)
        return CentralCheckoutPublication(rollback: {
            try? restoreCatalog(home: home, catalog: previousCatalog)
            try? compat.rollback()
        })
    }
    if try !root.backend.exists(relativePath: address.key),
       let alias = catalog.entities.first(where: { $0.value.matchesOrigin(origin) && $0.value.channel != "follow" && $0.value.digest == digest })?.key,
       try root.backend.exists(relativePath: alias) {
        let aliasTarget = CentralSkillAddress(key: alias, channel: .follow).directory(home: home).path
        let compat = try attachCompat(compatDirectory: compatDirectory, target: aliasTarget, ownsCompat: ownsCompat)
        if var entry = catalog.entities[alias] {
            entry.checkouts.appendUnique(checkoutRef)
            catalog.entities[alias] = entry
        }
        try root.saveCatalog(catalog)
        return CentralCheckoutPublication(rollback: {
            try? restoreCatalog(home: home, catalog: previousCatalog)
            try? compat.rollback()
        })
    }
    let backup = try replaceEntity(root: root, key: address.key, temporary: temporary)
    var entry = catalog.entities[address.key] ?? CentralSkillCatalogEntry(kind: origin.kind, serviceURL: origin.serviceURL,
        accountID: origin.accountID, assetID: origin.assetID, pluginID: origin.pluginID, externalID: origin.externalID,
        channel: address.channel.recordValue, pin: address.channel.pin, digest: digest, slug: slug, installations: [], checkouts: [])
    entry.digest = digest
    entry.slug = slug
    entry.channel = address.channel.recordValue
    entry.pin = address.channel.pin
    entry.checkouts.appendUnique(checkoutRef)
    catalog.entities[address.key] = entry
    let compat = try attachCompat(compatDirectory: compatDirectory, target: target, ownsCompat: ownsCompat)
    do { try root.saveCatalog(catalog) }
    catch {
        try? backup.rollback(root: root, key: address.key)
        try? compat.rollback()
        throw CentralCheckoutPublishError.io("catalog")
    }
    return CentralCheckoutPublication(rollback: {
        try? backup.rollback(root: try CentralSkillRoot(home: home), key: address.key)
        try? compat.rollback()
        try? restoreCatalog(home: home, catalog: previousCatalog)
    })
}

func recordCentralInstallation(home: URL, address: CentralSkillAddress, origin: CentralSkillOrigin, slug: String,
                              digest: String, installationID: String, migrationSourceID: String?) throws {
    let root = try CentralSkillRoot(home: home)
    defer { root.release() }
    var catalog = try root.catalog()
    var entry = catalog.entities[address.key] ?? CentralSkillCatalogEntry(kind: origin.kind, serviceURL: origin.serviceURL,
        accountID: origin.accountID, assetID: origin.assetID, pluginID: origin.pluginID, externalID: origin.externalID,
        channel: address.channel.recordValue, pin: address.channel.pin, digest: digest, slug: slug, installations: [], checkouts: [])
    entry.digest = digest
    entry.slug = slug
    entry.channel = address.channel.recordValue
    entry.pin = address.channel.pin
    entry.migrationSourceID = migrationSourceID ?? entry.migrationSourceID
    entry.installations.appendUnique(installationID)
    catalog.entities[address.key] = entry
    try root.saveCatalog(catalog)
}

func releaseCentralInstallation(home: URL, key: String, installationID: String, keepEntity: Bool = false) throws {
    let root = try CentralSkillRoot(home: home)
    defer { root.release() }
    var catalog = try root.catalog()
    guard var entry = catalog.entities[key] else { return }
    entry.installations.removeAll { $0 == installationID }
    if !keepEntity && entry.installations.isEmpty && entry.checkouts.isEmpty {
        catalog.entities.removeValue(forKey: key)
        try retireEntity(root: root, key: key)
    } else {
        catalog.entities[key] = entry
    }
    try root.saveCatalog(catalog)
}

func removeCentralCheckoutRef(home: URL, address: CentralSkillAddress, checkoutRef: String) {
    guard let root = try? CentralSkillRoot(home: home) else { return }
    defer { root.release() }
    guard var catalog = try? root.catalog() else { return }
    let keys = catalog.entities.keys.filter { catalog.entities[$0]?.checkouts.contains(checkoutRef) == true || $0 == address.key }
    guard !keys.isEmpty else { return }
    for key in keys {
        guard var entry = catalog.entities[key] else { continue }
        entry.checkouts.removeAll { $0 == checkoutRef }
        if entry.installations.isEmpty && entry.checkouts.isEmpty {
            catalog.entities.removeValue(forKey: key)
            try? retireEntity(root: root, key: key)
        } else {
            catalog.entities[key] = entry
        }
    }
    try? root.saveCatalog(catalog)
}

private func liveDigest(_ root: CentralSkillRoot, key: String) throws -> String {
    do { return ContentDigest.treeHashes(try root.backend.snapshotDirectory(relativePath: key).files) }
    catch { throw CentralCheckoutPublishError.modified }
}

private struct EntityBackup {
    var previousName: String?
    var created = false
    func rollback(root: CentralSkillRoot, key: String) throws {
        if created, try root.backend.exists(relativePath: key) {
            try renameChild(root.directory, from: key, to: ".agenthub-failed-" + UUID().uuidString)
        }
        if let previousName {
            try renameChild(root.directory, from: previousName, to: key)
        }
    }
}

private func replaceEntity(root: CentralSkillRoot, key: String, temporary: URL) throws -> EntityBackup {
    if try root.backend.exists(relativePath: key) {
        let identity = try root.backend.fileIdentity(relativePath: key)
        guard identity.kind == .directory else { throw CentralCheckoutPublishError.occupied }
        let live = try liveDigest(root, key: key)
        if let entry = try root.catalog().entities[key], live != entry.digest, !entry.installations.isEmpty {
            throw CentralCheckoutPublishError.modified
        }
        let backup = ".agenthub-removed-" + UUID().uuidString
        try renameChild(root.directory, from: key, to: backup)
        do {
            try renameTemporary(temporary, onto: root.directory, name: key)
            return EntityBackup(previousName: backup, created: true)
        } catch {
            try? renameChild(root.directory, from: backup, to: key)
            throw error
        }
    }
    try renameTemporary(temporary, onto: root.directory, name: key)
    return EntityBackup(previousName: nil, created: true)
}

private struct CompatBackup {
    var parent: ManagedDirectory
    var name: String
    var createdLink = false
    var previousDirectory: String?
    func rollback() throws {
        if createdLink, let node = try? AnchoredRoot.open(url: parent.url).symlinkNode(relativePath: name) {
            try? AnchoredRoot.open(url: parent.url).unlinkSymlink(relativePath: name, expected: node.identity)
        }
        if let previousDirectory {
            try? renameChild(parent, from: previousDirectory, to: name)
        }
    }
}

private func attachCompat(compatDirectory: URL, target: String, ownsCompat: Bool) throws -> CompatBackup {
    let parentURL = compatDirectory.deletingLastPathComponent()
    let name = compatDirectory.lastPathComponent
    let parent = try ManagedDirectory(url: parentURL, create: true)
    var backup = CompatBackup(parent: parent, name: name)
    let backend = try AnchoredRoot.open(url: parent.url)
    if try backend.exists(relativePath: name) {
        if let node = try? backend.symlinkNode(relativePath: name) {
            if node.target == target { return backup }
            guard ownsCompat else { throw CentralCheckoutPublishError.occupied }
            try backend.unlinkSymlink(relativePath: name, expected: node.identity)
        } else {
            let identity = try backend.fileIdentity(relativePath: name)
            guard identity.kind == .directory, ownsCompat else { throw CentralCheckoutPublishError.occupied }
            let parked = ".agenthub-removed-" + UUID().uuidString
            try renameChild(parent, from: name, to: parked)
            backup.previousDirectory = parked
        }
    }
    _ = try backend.createSymlink(relativePath: name, target: target)
    backup.createdLink = true
    return backup
}

private func restoreCatalog(home: URL, catalog: CentralSkillCatalog) throws {
    let root = try CentralSkillRoot(home: home)
    defer { root.release() }
    try root.saveCatalog(catalog)
}

private func retireEntity(root: CentralSkillRoot, key: String) throws {
    guard try root.backend.exists(relativePath: key) else { return }
    guard try root.backend.fileIdentity(relativePath: key).kind == .directory else { return }
    try renameChild(root.directory, from: key, to: ".agenthub-removed-" + UUID().uuidString)
}

private func renameChild(_ root: ManagedDirectory, from: String, to: String) throws {
    guard !from.contains("/"), !to.contains("/"), from != ".", to != "." else { throw CentralCheckoutPublishError.io("rename") }
    try root.revalidate()
    guard renameatx_np(root.fd, from, root.fd, to, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0, fsync(root.fd) == 0 else {
        throw CentralCheckoutPublishError.io("rename")
    }
}

private func renameTemporary(_ temporary: URL, onto root: ManagedDirectory, name: String) throws {
    let parent = try ManagedDirectory(url: temporary.deletingLastPathComponent(), create: false)
    guard renameatx_np(parent.fd, temporary.lastPathComponent, root.fd, name, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0,
          fsync(root.fd) == 0 else { throw CentralCheckoutPublishError.io("publish") }
}

/// Walks path components with lstat. A symlink is allowed only when it is the owned skill directory and its target is one central entity.
func checkoutPathIsContained(home: URL, url: URL, allowingLinkAt allowed: URL? = nil) -> Bool {
    let rootPath = home.path
    let path = url.path
    guard path == rootPath || path.hasPrefix(rootPath + "/") else { return false }
    if checkoutComponentIsLink(home) { return false }
    var current = rootPath
    for part in path.dropFirst(rootPath.count).split(separator: "/") {
        current += "/" + String(part)
        let currentURL = URL(fileURLWithPath: current)
        if checkoutComponentIsLink(currentURL) {
            guard current == allowed?.path, centralCompatLinkIsEntity(home: home, link: currentURL) else { return false }
        }
    }
    return true
}

func centralCompatLinkIsEntity(home: URL, link: URL) -> Bool {
    guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: link.path) else { return false }
    let canonicalTarget = managedCanonicalURL(URL(fileURLWithPath: target)).path
    let name = URL(fileURLWithPath: canonicalTarget).lastPathComponent
    let entity = managedCanonicalURL(centralSkillsRoot(home).appendingPathComponent(name, isDirectory: true)).path
    return canonicalTarget == entity && centralSkillKeyIsValid(name)
}

/// Moves an owned checkout node aside. A symlink is moved as a link and its target is not removed.
func parkOwnedCheckoutNode(_ directory: URL) throws {
    let parked = directory.deletingLastPathComponent().appendingPathComponent(".agenthub-removed-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.moveItem(at: directory, to: parked)
}

private func checkoutComponentIsLink(_ url: URL) -> Bool {
    (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
}

private extension Array where Element == String {
    mutating func appendUnique(_ value: String) {
        if !contains(value) { append(value) }
    }
}

private extension CentralSkillCatalogEntry {
    func matchesOrigin(_ origin: CentralSkillOrigin) -> Bool { origin.matches(self) }
}

private extension CentralSkillChannel {
    var pin: String? {
        if case .pin(let id) = self { return id }
        return nil
    }
}
