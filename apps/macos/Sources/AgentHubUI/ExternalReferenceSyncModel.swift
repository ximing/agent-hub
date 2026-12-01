import AgentHubContract
import AgentHubCore
import Foundation
import Observation

public struct ExternalReferenceSyncContext {
    public let api: any HubAPI
    public let serviceURL: String
    public let accountID: String
    public let isCurrent: @MainActor () -> Bool
    public init(api: any HubAPI, serviceURL: String, accountID: String, isCurrent: @escaping @MainActor () -> Bool) {
        self.api = api; self.serviceURL = LocalInstallationStore.normalizeServiceURL(serviceURL)
        self.accountID = accountID; self.isCurrent = isCurrent
    }
}

/// A bounded outbox containing only the metadata the user elected to sync.
/// It deliberately cannot contain Skill files, upstream descriptions or credentials.
public typealias PendingExternalReferenceSync = ExternalMetadataEntry
public typealias ExternalReferenceSyncConsent = ExternalMetadataConsent

@MainActor @Observable
public final class ExternalReferenceSyncModel {
    public static let pendingMessage = "已安装到此 Mac，云端元数据待同步"
    public private(set) var pending: [PendingExternalReferenceSync]
    public private(set) var failures: [String: PresentedFailure] = [:]
    public private(set) var isSyncing = false
    private var consents: [String: ExternalReferenceSyncConsent]
    private var revokedGenerations: [String: UInt64]
    public var contextProvider: @MainActor () -> ExternalReferenceSyncContext? = { nil }
    private let persist: @MainActor ([PendingExternalReferenceSync]) throws -> Void
    private let link: @Sendable (String, ManagedInstallationIdentity, String) async throws -> Void
    private let persistConsents: @MainActor ([String: ExternalReferenceSyncConsent]) throws -> Void
    private let persistRevoked: @MainActor ([String: UInt64]) throws -> Void
    private let authorization = ConsentMirror()
    public init(pending: [PendingExternalReferenceSync] = [],
                persist: @escaping @MainActor ([PendingExternalReferenceSync]) throws -> Void = { _ in },
                consents: [String: ExternalReferenceSyncConsent] = [:],
                persistConsents: @escaping @MainActor ([String: ExternalReferenceSyncConsent]) throws -> Void = { _ in },
                revokedGenerations: [String: UInt64] = [:],
                persistRevoked: @escaping @MainActor ([String: UInt64]) throws -> Void = { _ in },
                link: @escaping @Sendable (String, ManagedInstallationIdentity, String) async throws -> Void = { _, _, _ in }) {
        self.pending = pending; self.persist = persist; self.link = link
        self.consents = consents; self.persistConsents = persistConsents
        self.revokedGenerations = revokedGenerations; self.persistRevoked = persistRevoked
        authorization.replace(consents: consents, revoked: revokedGenerations, entries: pending)
    }
    public static func persistent(store: ManagedInstallationStore, defaults: UserDefaults = .standard) -> ExternalReferenceSyncModel {
        let key = "external-reference-metadata-outbox-v1"
        let data = defaults.data(forKey: key)
        let values = data.flatMap { try? JSONDecoder().decode([PendingExternalReferenceSync].self, from: $0) } ?? []
        let consentsKey = "external-reference-sync-consents-v1"
        let consents = defaults.data(forKey: consentsKey).flatMap { try? JSONDecoder().decode([String: ExternalReferenceSyncConsent].self, from: $0) } ?? [:]
        let revokedKey = "external-reference-sync-revoked-generations-v1"
        let revoked = defaults.data(forKey: revokedKey).flatMap { try? JSONDecoder().decode([String: UInt64].self, from: $0) } ?? [:]
        return .init(pending: values, persist: { defaults.set(try JSONEncoder().encode($0), forKey: key) },
                     consents: consents, persistConsents: { defaults.set(try JSONEncoder().encode($0), forKey: consentsKey) },
                     revokedGenerations: revoked, persistRevoked: { defaults.set(try JSONEncoder().encode($0), forKey: revokedKey) },
                     link: { try await store.setExternalHubAssetID(id: $0, identity: $1, hubAssetID: $2) })
    }
    public func isPending(_ id: String) -> Bool { pending.contains { $0.installationID == id } || failures[id] != nil }
    public func canRetry(_ id: String) -> Bool {
        guard !isSyncing, let context = contextProvider(), context.isCurrent() else { return false }
        return pending.contains { $0.installationID == id && $0.serviceURL == context.serviceURL && $0.accountID == context.accountID }
    }
    public func enqueueAndSync(record: ManagedInstallationRecord, preview: ExternalSkillPreview, manifest: PluginManifest,
                               note: String, context: ExternalReferenceSyncContext) async {
        guard case .externalPlugin(let pluginID, let externalID, let name, _, let version, let digest) = record.origin else { return }
        do {
            let policy = manifest.metadataSyncPolicy
            let entry = try ExternalMetadataSync.makeEntry(
                record: record, policy: policy, title: policy.allowTitle ? record.assetName : record.slug,
                tags: policy.allowTags ? (preview.summary.tags ?? []) : [], note: note,
                pluginID: pluginID, externalID: externalID, externalName: name, upstreamVersion: version,
                digest: digest, locatorHints: preview.locatorHints, serviceURL: context.serviceURL, accountID: context.accountID)
            pending.removeAll { $0.installationID == record.id && $0.serviceURL == context.serviceURL && $0.accountID == context.accountID }
            pending.append(entry)
            try persist(pending)
            let revoked = revokedGenerations[record.id] ?? 0
            let current = consents[record.id]?.generation ?? 0
            consents[record.id] = .init(serviceURL: context.serviceURL, accountID: context.accountID, generation: max(revoked, current) + 1)
            try persistConsents(consents)
            authorization.replace(consents: consents, revoked: revokedGenerations, entries: pending)
            await synchronize(entry, context: context)
        } catch { failures[record.id] = externalFailure(error) }
    }
    public func retry(_ installationID: String) async {
        guard let context = contextProvider(), let entry = pending.first(where: {
            $0.installationID == installationID && $0.serviceURL == context.serviceURL && $0.accountID == context.accountID
        }) else { return }
        await synchronize(entry, context: context)
    }
    public func disableAutomaticSync(_ installationID: String) {
        if let consent = consents[installationID] {
            let prior = revokedGenerations[installationID] ?? 0
            revokedGenerations[installationID] = max(prior, consent.generation)
        }
        consents[installationID] = nil
        let remaining = pending.filter { $0.installationID != installationID }
        pending = remaining
        authorization.replace(consents: consents, revoked: revokedGenerations, entries: pending)
        do {
            try persistConsents(consents)
            try persistRevoked(revokedGenerations)
            try persist(remaining)
            failures[installationID] = nil
        } catch { failures[installationID] = externalFailure(error) }
    }
    /// Updates the pending reference from a consent that already exists. It does not write a new consent.
    public func syncUpdateIfSelected(record: ManagedInstallationRecord, preview: ExternalSkillPreview, manifest: PluginManifest) async {
        guard let context = contextProvider(), let consent = consents[record.id],
              consent.accountID == context.accountID, consent.serviceURL == context.serviceURL,
              consent.generation > (revokedGenerations[record.id] ?? 0) else { return }
        let note = pending.first { $0.installationID == record.id && $0.serviceURL == context.serviceURL && $0.accountID == context.accountID }?.note ?? ""
        do {
            let entry = try makeEntry(record: record, preview: preview, manifest: manifest, note: note, context: context)
            pending.removeAll { $0.installationID == record.id && $0.serviceURL == context.serviceURL && $0.accountID == context.accountID }
            pending.append(entry)
            try persist(pending)
            authorization.replace(consents: consents, revoked: revokedGenerations, entries: pending)
            await synchronize(entry, context: context)
        } catch { failures[record.id] = externalFailure(error) }
    }
    private func makeEntry(record: ManagedInstallationRecord, preview: ExternalSkillPreview, manifest: PluginManifest,
                           note: String, context: ExternalReferenceSyncContext) throws -> PendingExternalReferenceSync {
        guard case .externalPlugin(let pluginID, let externalID, let name, _, let version, let digest) = record.origin else {
            throw ExternalMetadataError.unboundAccount
        }
        let policy = manifest.metadataSyncPolicy
        return try ExternalMetadataSync.makeEntry(
            record: record, policy: policy, title: policy.allowTitle ? record.assetName : record.slug,
            tags: policy.allowTags ? (preview.summary.tags ?? []) : [], note: note,
            pluginID: pluginID, externalID: externalID, externalName: name, upstreamVersion: version,
            digest: digest, locatorHints: preview.locatorHints, serviceURL: context.serviceURL, accountID: context.accountID)
    }
    private func synchronize(_ entry: PendingExternalReferenceSync, context: ExternalReferenceSyncContext) async {
        guard !isSyncing, context.isCurrent(), context.accountID == entry.accountID, context.serviceURL == entry.serviceURL else { return }
        guard let consent = consents[entry.installationID],
              consent.accountID == context.accountID,
              LocalInstallationStore.normalizeServiceURL(consent.serviceURL) == context.serviceURL,
              consent.generation > (revokedGenerations[entry.installationID] ?? 0) else { return }
        let generation = consent.generation
        authorization.replace(consents: consents, revoked: revokedGenerations, entries: pending)
        isSyncing = true; failures[entry.installationID] = nil
        defer { isSyncing = false }
        let mirror = authorization
        let entryID = entry.id
        let installationID = entry.installationID
        let service = context.serviceURL
        let account = context.accountID
        do {
            let stillCurrent = context.isCurrent
            _ = try await ExternalMetadataSync.publish(
                entry: entry, serviceURL: context.serviceURL, accountID: context.accountID,
                isCurrent: { await MainActor.run { stillCurrent() } },
                listAssets: { try await context.api.listAssets($0) },
                fetchAsset: { try await context.api.asset(id: $0) },
                createAsset: { try await context.api.createAsset($0, idempotencyKey: $1) },
                updateAsset: { try await context.api.updateAsset(id: $0, request: $1, idempotencyKey: $2) },
                rememberHubAssetID: { assetID in
                    if let index = self.pending.firstIndex(where: { $0.id == entry.id }) { self.pending[index].hubAssetID = assetID }
                    try self.persist(self.pending)
                    self.authorization.replace(consents: self.consents, revoked: self.revokedGenerations, entries: self.pending)
                },
                link: { try await self.link(entry.installationID, entry.identity, $0) },
                mutationAuthorized: {
                    mirror.allows(entryID: entryID, installationID: installationID, serviceURL: service, accountID: account, generation: generation)
                })
            let remaining = pending.filter { $0.id != entry.id }
            try persist(remaining); pending = remaining
            authorization.replace(consents: consents, revoked: revokedGenerations, entries: pending)
        } catch ExternalMetadataError.consentRevoked {
            // The grant was withdrawn before create or update. Nothing was sent, and this is not a retryable failure.
        } catch { failures[entry.installationID] = externalFailure(error) }
    }
}

/// Live consent and pending ids for the publish gate. The model updates it before every await returns to the network check.
private final class ConsentMirror: @unchecked Sendable {
    private let lock = NSLock()
    private var consents: [String: ExternalMetadataConsent] = [:]
    private var revoked: [String: UInt64] = [:]
    private var entryInstallation: [String: String] = [:]

    func replace(consents: [String: ExternalMetadataConsent], revoked: [String: UInt64], entries: [ExternalMetadataEntry]) {
        lock.lock()
        self.consents = consents
        self.revoked = revoked
        var map: [String: String] = [:]
        for entry in entries { map[entry.id] = entry.installationID }
        entryInstallation = map
        lock.unlock()
    }

    func allows(entryID: String, installationID: String, serviceURL: String, accountID: String, generation: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard entryInstallation[entryID] == installationID else { return false }
        guard let consent = consents[installationID],
              consent.generation == generation,
              consent.accountID == accountID,
              LocalInstallationStore.normalizeServiceURL(consent.serviceURL) == LocalInstallationStore.normalizeServiceURL(serviceURL),
              generation > (revoked[installationID] ?? 0) else { return false }
        return true
    }
}
