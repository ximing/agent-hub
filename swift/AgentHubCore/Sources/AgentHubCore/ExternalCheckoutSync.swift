import Foundation

public enum ExternalCheckoutRemoval: Equatable, Sendable {
    case removed
    case keptModified
    case stillReferenced
    case absent
}

public struct ExternalCheckoutSyncItem: Equatable, Sendable {
    public var pluginID: String
    public var externalID: String
    public var status: String
    public var message: String?

    public init(pluginID: String, externalID: String, status: String, message: String? = nil) {
        self.pluginID = pluginID
        self.externalID = externalID
        self.status = status
        self.message = message
    }
}

public struct ExternalCheckoutSyncReport: Equatable, Sendable {
    public var items: [ExternalCheckoutSyncItem]
    public var removed: [String]
    public var keptModified: [String]
    /// The live ledger could not be read. Nothing was pruned, and the sync is not a success.
    public var ledgerUnavailable: Bool

    public init(items: [ExternalCheckoutSyncItem] = [], removed: [String] = [], keptModified: [String] = [], ledgerUnavailable: Bool = false) {
        self.items = items
        self.removed = removed
        self.keptModified = keptModified
        self.ledgerUnavailable = ledgerUnavailable
    }
}

public struct ExternalCheckoutPayload: Sendable {
    public var digest: String
    public var slug: String?
    public var files: [LocalExternalSkillCheckoutFile]

    public init(digest: String, slug: String?, files: [LocalExternalSkillCheckoutFile]) {
        self.digest = digest
        self.slug = slug
        self.files = files
    }
}

/// Marketplace checkout refresh. It does not read the agent automatic-update switch.
public enum ExternalCheckoutSync {
    public static let updateFailedMessage = "未能更新 ~/.agent-hub 检出，已保留上次成功的文件。"
    public static let writeFailedMessage = "未能写入 ~/.agent-hub，已保留上次成功的检出。"
    public static let unnamedMessage = "这个 Skill 没有合法名称，未写入 ~/.agent-hub。"
    public static let disabledMessage = "插件已禁用，未检查更新。"
    public static let missingMessage = "来源插件不可用，未检查更新。"

    public static func liveDigest(store: LocalExternalSkillCheckoutStore, pluginID: String, externalID: String) -> String? {
        guard let record = store.record(pluginID: pluginID, externalID: externalID),
              let directory = readableDirectory(store: store, record: record),
              let package = try? ExternalSkillPackageReader.read(url: directory) else { return nil }
        return package.treeDigest
    }

    /// Deletes the checkout only when nothing still references it and the directory bytes still match the catalog digest.
    public static func removeIfUnused(store: LocalExternalSkillCheckoutStore, pluginID: String, externalID: String,
                                      records: [ManagedInstallationRecord]) -> ExternalCheckoutRemoval {
        if records.contains(where: { references($0, pluginID: pluginID, externalID: externalID) }) { return .stillReferenced }
        guard let record = store.record(pluginID: pluginID, externalID: externalID) else { return .absent }
        guard let live = liveDigest(store: store, pluginID: pluginID, externalID: externalID), live == record.digest else {
            return .keptModified
        }
        store.remove(pluginID: pluginID, externalIDs: [externalID])
        return .removed
    }

    /// Writes a marketplace checkout. When `installationDirectory` is set, the installation ledger lock is held
    /// first and the central skill lock is taken second inside `apply`. Prune uses that same order.
    @discardableResult
    public static func remember(store: LocalExternalSkillCheckoutStore, pluginID: String, externalID: String, slug: String?,
                                files: [LocalExternalSkillCheckoutFile], installationDirectory: URL? = nil) -> String? {
        guard let slug, PluginManifestValidator.validID(slug) else { return unnamedMessage }
        do {
            if let installationDirectory {
                let filesOnDisk = ManagedRecordFiles(directory: installationDirectory)
                let lock = try filesOnDisk.lock(blocking: true)
                defer { lock.release() }
                _ = try store.apply(pluginID: pluginID, externalID: externalID, slug: slug, files: files)
            } else {
                _ = try store.apply(pluginID: pluginID, externalID: externalID, slug: slug, files: files)
            }
            return nil
        } catch {
            return writeFailedMessage
        }
    }

    @MainActor
    public static func sync(records: [ManagedInstallationRecord], listIsComplete: Bool,
                            mayManage: @MainActor (ManagedInstallationRecord) -> Bool,
                            registration: @MainActor (String) -> PluginRegistration?,
                            checkUpdates: @MainActor (String, [ExternalSkillUpdateItem]) async throws -> [ExternalSkillUpdate],
                            fetch: @MainActor (String, String, String, String) async throws -> ExternalCheckoutPayload,
                            store: LocalExternalSkillCheckoutStore,
                            stillReferenced: @MainActor (String, String) -> Bool,
                            installationDirectory: URL? = nil,
                            afterLedgerRead: (@Sendable () -> Void)? = nil,
                            currentRecords: (@MainActor () async -> InstallationLedgerRead)? = nil,
                            shouldContinue: @Sendable () async -> Bool = { true },
                            writeGate: @Sendable () -> Bool = { true }) async -> ExternalCheckoutSyncReport {
        var items: [ExternalCheckoutSyncItem] = []
        var seen = Set<String>()
        for record in records where mayManage(record) {
            guard case .externalPlugin(let pluginID, let externalID, let name, _, let version, let digest) = record.origin else { continue }
            if await stopped(shouldContinue, writeGate: writeGate) {
                items.append(ExternalCheckoutSyncItem(pluginID: pluginID, externalID: externalID, status: "stopped",
                    message: "canceled before this checkout was written"))
                return ExternalCheckoutSyncReport(items: items, removed: [], keptModified: [])
            }
            guard seen.insert(pluginID + "\n" + externalID).inserted else { continue }
            switch ExternalLifecycle.gate(registration(pluginID)) {
            case .disabled:
                items.append(ExternalCheckoutSyncItem(pluginID: pluginID, externalID: externalID, status: "skipped", message: disabledMessage))
                continue
            case .missing:
                items.append(ExternalCheckoutSyncItem(pluginID: pluginID, externalID: externalID, status: "skipped", message: missingMessage))
                continue
            case .ready:
                break
            }
            let plugin = registration(pluginID)
            let capabilities = plugin?.manifest.capabilities ?? []
            if !capabilities.contains("search") {
                items.append(ExternalCheckoutSyncItem(pluginID: pluginID, externalID: externalID, status: "skipped", message: missingMessage))
                continue
            }
            do {
                let current = store.record(pluginID: pluginID, externalID: externalID)
                if capabilities.contains("checkUpdates"), let current, current.digest == digest {
                    let values = try await checkUpdates(pluginID, [
                        ExternalSkillUpdateItem(externalId: externalID, externalName: name, upstreamVersion: version)
                    ])
                    guard let update = values.first(where: { $0.externalId == externalID }) else {
                        items.append(ExternalCheckoutSyncItem(pluginID: pluginID, externalID: externalID, status: "failed",
                            message: "来源没有返回此 Skill 的更新状态。"))
                        continue
                    }
                    if update.confirmsCurrentVersion(installedVersion: version) {
                        items.append(ExternalCheckoutSyncItem(pluginID: pluginID, externalID: externalID, status: "current"))
                        continue
                    }
                }
                let payload = try await fetch(pluginID, externalID, name, record.slug)
                if await stopped(shouldContinue, writeGate: writeGate) {
                    items.append(ExternalCheckoutSyncItem(pluginID: pluginID, externalID: externalID, status: "stopped",
                        message: "canceled before this checkout was written"))
                    return ExternalCheckoutSyncReport(items: items, removed: [], keptModified: [])
                }
                guard stillReferenced(pluginID, externalID) else { continue }
                if store.record(pluginID: pluginID, externalID: externalID)?.digest == payload.digest {
                    items.append(ExternalCheckoutSyncItem(pluginID: pluginID, externalID: externalID, status: "current"))
                    continue
                }
                if Task.isCancelled || !writeGate() {
                    items.append(ExternalCheckoutSyncItem(pluginID: pluginID, externalID: externalID, status: "stopped",
                        message: "canceled before this checkout was written"))
                    return ExternalCheckoutSyncReport(items: items, removed: [], keptModified: [])
                }
                if let message = remember(store: store, pluginID: pluginID, externalID: externalID, slug: payload.slug, files: payload.files,
                                          installationDirectory: installationDirectory) {
                    items.append(ExternalCheckoutSyncItem(pluginID: pluginID, externalID: externalID, status: "failed", message: message))
                } else {
                    items.append(ExternalCheckoutSyncItem(pluginID: pluginID, externalID: externalID, status: "updated"))
                }
            } catch {
                items.append(ExternalCheckoutSyncItem(pluginID: pluginID, externalID: externalID, status: "failed", message: updateFailedMessage))
            }
        }
        var removed: [String] = []
        var kept: [String] = []
        if await stopped(shouldContinue, writeGate: writeGate) {
            return ExternalCheckoutSyncReport(items: items, removed: [], keptModified: [])
        }
        // The directory path reads the ledger and deletes under one installation lock.
        // A snapshot returned by `currentRecords` is not authorization to delete later.
        if let installationDirectory {
            let pruned = await coordinatedPrune(installationDirectory: installationDirectory, store: store,
                shouldContinue: shouldContinue, writeGate: writeGate, afterRead: afterLedgerRead)
            if pruned.ledgerUnavailable {
                return ExternalCheckoutSyncReport(items: items, removed: [], keptModified: [], ledgerUnavailable: true)
            }
            return ExternalCheckoutSyncReport(items: items, removed: pruned.removed, keptModified: pruned.keptModified)
        }
        // Prune from the live installation list. A fetch can outlive the snapshot:
        // an install that lands during the request must not be treated as unused.
        // An unavailable read is not an empty ledger and must not prune.
        let pruneRecords: [ManagedInstallationRecord]?
        var ledgerUnavailable = false
        if let currentRecords {
            let liveRead = await currentRecords()
            // Cancellation during the ledger query is not covered by the check above it.
            if await stopped(shouldContinue, writeGate: writeGate) {
                return ExternalCheckoutSyncReport(items: items, removed: [], keptModified: [])
            }
            switch liveRead {
            case .ready(let live):
                pruneRecords = live
            case .incomplete:
                pruneRecords = nil
            case .unavailable:
                pruneRecords = nil
                ledgerUnavailable = true
            }
        } else if listIsComplete {
            pruneRecords = records
        } else {
            pruneRecords = nil
        }
        if ledgerUnavailable {
            return ExternalCheckoutSyncReport(items: items, removed: [], keptModified: [], ledgerUnavailable: true)
        }
        if let pruneRecords {
            var keeping: [String: Set<String>] = [:]
            for record in pruneRecords {
                guard case .externalPlugin(let pluginID, let externalID, _, _, _, _) = record.origin else { continue }
                keeping[pluginID, default: []].insert(externalID)
            }
            // Plugins that no longer appear in the ledger still have checkouts. An empty ready list must prune them.
            let plugins = Set(keeping.keys).union(store.indexedPluginIDs()).sorted()
            for pluginID in plugins {
                let ids = keeping[pluginID] ?? []
                for externalID in store.indexedExternalIDs(pluginID: pluginID).subtracting(ids).sorted() {
                    if await stopped(shouldContinue, writeGate: writeGate) {
                        return ExternalCheckoutSyncReport(items: items, removed: removed, keptModified: kept)
                    }
                    if Task.isCancelled || !writeGate() {
                        return ExternalCheckoutSyncReport(items: items, removed: removed, keptModified: kept)
                    }
                    switch removeIfUnused(store: store, pluginID: pluginID, externalID: externalID, records: pruneRecords) {
                    case .removed: removed.append(pluginID + "\n" + externalID)
                    case .keptModified: kept.append(pluginID + "\n" + externalID)
                    case .stillReferenced, .absent: break
                    }
                }
            }
        }
        return ExternalCheckoutSyncReport(items: items, removed: removed, keptModified: kept)
    }

    /// Deletes one source under the installation lock. A lock or ledger failure removes nothing.
    /// `afterRead` runs after the locked read and before deletion. Pass `blocking: false` to fail immediately when the lock is busy.
    public static func coordinatedRemoveIfUnused(installationDirectory: URL, store: LocalExternalSkillCheckoutStore,
                                                  pluginID: String, externalID: String,
                                                  shouldContinue: @Sendable () async -> Bool = { true },
                                                  writeGate: @Sendable () -> Bool = { true },
                                                  afterRead: (@Sendable () -> Void)? = nil,
                                                  blocking: Bool = true) async -> ExternalCheckoutSyncReport {
        let files = ManagedRecordFiles(directory: installationDirectory)
        let lock: ManagedFileLock
        do {
            lock = try files.lock(blocking: blocking)
        } catch {
            return ExternalCheckoutSyncReport(ledgerUnavailable: true)
        }
        let hold = LedgerLockHold(lock)
        defer { hold.release() }
        let records: [ManagedInstallationRecord]
        do {
            records = try files.load().records
        } catch {
            return ExternalCheckoutSyncReport(ledgerUnavailable: true)
        }
        afterRead?()
        if await stopped(shouldContinue, writeGate: writeGate) {
            return ExternalCheckoutSyncReport()
        }
        if Task.isCancelled || !writeGate() {
            return ExternalCheckoutSyncReport()
        }
        switch removeIfUnused(store: store, pluginID: pluginID, externalID: externalID, records: records) {
        case .removed:
            return ExternalCheckoutSyncReport(removed: [pluginID + "\n" + externalID])
        case .keptModified:
            return ExternalCheckoutSyncReport(keptModified: [pluginID + "\n" + externalID])
        case .stillReferenced, .absent:
            return ExternalCheckoutSyncReport()
        }
    }

    /// Reads installation references and deletes unreferenced checkouts before releasing the installation lock.
    /// `afterRead` runs after that read and before any deletion, still inside the lock. Checkout writes take this lock first.
    public static func coordinatedPrune(installationDirectory: URL, store: LocalExternalSkillCheckoutStore,
                                        shouldContinue: @Sendable () async -> Bool = { true },
                                        writeGate: @Sendable () -> Bool = { true },
                                        afterRead: (@Sendable () -> Void)? = nil) async -> ExternalCheckoutSyncReport {
        let files = ManagedRecordFiles(directory: installationDirectory)
        let lock: ManagedFileLock
        do {
            lock = try files.lock(blocking: true)
        } catch {
            return ExternalCheckoutSyncReport(ledgerUnavailable: true)
        }
        let hold = LedgerLockHold(lock)
        defer { hold.release() }
        let records: [ManagedInstallationRecord]
        do {
            records = try files.load().records
        } catch {
            return ExternalCheckoutSyncReport(ledgerUnavailable: true)
        }
        afterRead?()
        if await stopped(shouldContinue, writeGate: writeGate) {
            return ExternalCheckoutSyncReport()
        }
        var removed: [String] = []
        var kept: [String] = []
        var keeping: [String: Set<String>] = [:]
        for record in records {
            guard case .externalPlugin(let pluginID, let externalID, _, _, _, _) = record.origin else { continue }
            keeping[pluginID, default: []].insert(externalID)
        }
        let plugins = Set(keeping.keys).union(store.indexedPluginIDs()).sorted()
        for pluginID in plugins {
            let ids = keeping[pluginID] ?? []
            for externalID in store.indexedExternalIDs(pluginID: pluginID).subtracting(ids).sorted() {
                if await stopped(shouldContinue, writeGate: writeGate) {
                    return ExternalCheckoutSyncReport(removed: removed, keptModified: kept)
                }
                if Task.isCancelled || !writeGate() {
                    return ExternalCheckoutSyncReport(removed: removed, keptModified: kept)
                }
                switch removeIfUnused(store: store, pluginID: pluginID, externalID: externalID, records: records) {
                case .removed: removed.append(pluginID + "\n" + externalID)
                case .keptModified: kept.append(pluginID + "\n" + externalID)
                case .stillReferenced, .absent: break
                }
            }
        }
        return ExternalCheckoutSyncReport(removed: removed, keptModified: kept)
    }

    private static func references(_ record: ManagedInstallationRecord, pluginID: String, externalID: String) -> Bool {
        guard case .externalPlugin(let plugin, let external, _, _, _, _) = record.origin else { return false }
        return plugin == pluginID && external == externalID
    }

    private static func readableDirectory(store: LocalExternalSkillCheckoutStore, record: LocalExternalSkillCheckoutRecord) -> URL? {
        let directory = record.markdownURL.deletingLastPathComponent()
        if (try? directory.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
            guard let raw = try? FileManager.default.destinationOfSymbolicLink(atPath: directory.path) else { return nil }
            let target = URL(fileURLWithPath: raw, isDirectory: true, relativeTo: directory.deletingLastPathComponent()).standardizedFileURL
            guard checkoutPathIsContained(home: store.home, url: target) else { return nil }
            if (try? target.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { return nil }
            return target
        }
        guard checkoutPathIsContained(home: store.home, url: directory) else { return nil }
        return directory
    }

    /// The continue query is awaited once. A cancel set inside that query is read here, not by sampling the query again.
    private static func stopped(_ shouldContinue: @Sendable () async -> Bool, writeGate: @Sendable () -> Bool) async -> Bool {
        await ImmediateWriteBoundary.blocked(shouldContinue, writeGate: writeGate)
    }
}

/// Keeps the installation lock alive across the post-read cancellation check. The fd stays in this process.
private final class LedgerLockHold: @unchecked Sendable {
    private let lock: ManagedFileLock
    private var released = false

    init(_ lock: ManagedFileLock) { self.lock = lock }

    func release() {
        if !released {
            released = true
            lock.release()
        }
    }
}
