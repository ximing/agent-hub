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
public struct PendingExternalReferenceSync: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let installationID: String
    public let identity: ManagedInstallationIdentity
    public let serviceURL: String
    public let accountID: String
    public var hubAssetID: String?
    public let slug: String
    public let title: String
    public let tags: [String]
    public let note: String
    public let reference: ExternalReference
}

public struct ExternalReferenceSyncConsent: Codable, Equatable, Sendable {
    public let serviceURL: String
    public let accountID: String
}

@MainActor @Observable
public final class ExternalReferenceSyncModel {
    public static let pendingMessage = "已安装到此 Mac，云端元数据待同步"
    public private(set) var pending: [PendingExternalReferenceSync]
    public private(set) var failures: [String: PresentedFailure] = [:]
    public private(set) var isSyncing = false
    private var consents: [String: ExternalReferenceSyncConsent]
    public var contextProvider: @MainActor () -> ExternalReferenceSyncContext? = { nil }
    private let persist: @MainActor ([PendingExternalReferenceSync]) throws -> Void
    private let link: @Sendable (String, ManagedInstallationIdentity, String) async throws -> Void
    private let persistConsents: @MainActor ([String: ExternalReferenceSyncConsent]) throws -> Void
    public init(pending: [PendingExternalReferenceSync] = [],
                persist: @escaping @MainActor ([PendingExternalReferenceSync]) throws -> Void = { _ in },
                consents: [String: ExternalReferenceSyncConsent] = [:],
                persistConsents: @escaping @MainActor ([String: ExternalReferenceSyncConsent]) throws -> Void = { _ in },
                link: @escaping @Sendable (String, ManagedInstallationIdentity, String) async throws -> Void = { _, _, _ in }) {
        self.pending = pending; self.persist = persist; self.link = link
        self.consents = consents; self.persistConsents = persistConsents
    }
    public static func persistent(store: ManagedInstallationStore, defaults: UserDefaults = .standard) -> ExternalReferenceSyncModel {
        let key = "external-reference-metadata-outbox-v1"
        let data = defaults.data(forKey: key)
        let values = data.flatMap { try? JSONDecoder().decode([PendingExternalReferenceSync].self, from: $0) } ?? []
        let consentsKey = "external-reference-sync-consents-v1"
        let consents = defaults.data(forKey: consentsKey).flatMap { try? JSONDecoder().decode([String: ExternalReferenceSyncConsent].self, from: $0) } ?? [:]
        return .init(pending: values, persist: { defaults.set(try JSONEncoder().encode($0), forKey: key) },
                     consents: consents, persistConsents: { defaults.set(try JSONEncoder().encode($0), forKey: consentsKey) },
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
            let expectedDigest = policy.allowDigest ? try JSONDecoder().decode(Sha256Hex.self, from: JSONEncoder().encode(digest)) : nil
            let reference = try ExternalReference(pluginId: pluginID, externalId: externalID, externalName: name,
                upstreamVersion: version, expectedDigest: expectedDigest, locatorHints: preview.locatorHints)
            let entry = PendingExternalReferenceSync(id: UUID().uuidString.lowercased(), installationID: record.id, identity: record.identity,
                serviceURL: context.serviceURL, accountID: context.accountID, hubAssetID: nil, slug: record.slug,
                title: policy.allowTitle ? record.assetName : record.slug, tags: policy.allowTags ? (preview.summary.tags ?? []) : [],
                note: note.trimmingCharacters(in: .whitespacesAndNewlines), reference: reference)
            pending.removeAll { $0.installationID == record.id && $0.serviceURL == context.serviceURL && $0.accountID == context.accountID }
            pending.append(entry)
            try persist(pending)
            consents[record.id] = .init(serviceURL: context.serviceURL, accountID: context.accountID)
            try persistConsents(consents)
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
        consents[installationID] = nil
        do {
            try persistConsents(consents)
            let remaining = pending.filter { $0.installationID != installationID }
            try persist(remaining); pending = remaining; failures[installationID] = nil
        } catch { failures[installationID] = externalFailure(error) }
    }
    public func syncUpdateIfSelected(record: ManagedInstallationRecord, preview: ExternalSkillPreview, manifest: PluginManifest) async {
        guard let context = contextProvider(), let consent = consents[record.id],
              consent.accountID == context.accountID, consent.serviceURL == context.serviceURL else { return }
        let note = pending.first { $0.installationID == record.id && $0.serviceURL == context.serviceURL && $0.accountID == context.accountID }?.note ?? ""
        await enqueueAndSync(record: record, preview: preview, manifest: manifest, note: note, context: context)
    }
    private func synchronize(_ entry: PendingExternalReferenceSync, context: ExternalReferenceSyncContext) async {
        guard !isSyncing, context.isCurrent(), context.accountID == entry.accountID, context.serviceURL == entry.serviceURL else { return }
        isSyncing = true; failures[entry.installationID] = nil
        defer { isSyncing = false }
        do {
            var existing: Asset?
            if let id = entry.hubAssetID {
                existing = try await context.api.asset(id: id)
                try validate(context)
            } else {
                var cursor: String?
                var seen = Set<String>()
                var conflictingSlug = false
                repeat {
                    let page = try await context.api.listAssets(.init(kind: "skill", cursor: cursor, limit: 100, storageMode: .externalReference))
                    try validate(context)
                    if let match = page.items.first(where: { $0.externalReference?.pluginId == entry.reference.pluginId && $0.externalReference?.externalId == entry.reference.externalId }) {
                        existing = match; break
                    }
                    conflictingSlug = conflictingSlug || page.items.contains(where: { $0.slug == entry.slug })
                    cursor = page.nextCursor?.raw
                    if let cursor, !seen.insert(cursor).inserted { throw HubClientError.invalidRequest("服务端返回重复分页游标。") }
                } while cursor != nil
                if existing == nil, conflictingSlug {
                    throw HubClientError.invalidRequest("同名外部引用属于另一来源，请调整云端资产的 slug 后重试。")
                }
            }
            let asset: Asset
            if let existing {
                guard existing.externalReference?.pluginId == entry.reference.pluginId,
                      existing.externalReference?.externalId == entry.reference.externalId else {
                    throw HubClientError.invalidRequest("云端引用与本机来源不符，已停止同步。")
                }
                let update = ExternalReferenceUpdate(externalName: entry.reference.externalName,
                    upstreamVersion: entry.reference.upstreamVersion.map { .value($0) } ?? .null,
                    expectedDigest: entry.reference.expectedDigest.map { .value($0) } ?? .null, locatorHints: entry.reference.locatorHints)
                asset = try await context.api.updateAsset(id: existing.id.raw,
                    request: .init(description: entry.note.isEmpty ? .unchanged : .value(entry.note), externalReference: update), idempotencyKey: entry.id)
            } else {
                asset = try await context.api.createAsset(.init(kind: "skill", slug: entry.slug, title: entry.title,
                    description: entry.note, tags: entry.tags, favorite: false, source: nil,
                    storageMode: .externalReference, externalReference: entry.reference), idempotencyKey: entry.id)
            }
            try validate(context)
            guard asset.externalReference?.pluginId == entry.reference.pluginId,
                  asset.externalReference?.externalId == entry.reference.externalId else {
                throw HubClientError.invalidRequest("服务端未返回匹配的外部引用，元数据仍待同步。")
            }
            // Persist the returned ID before linking so a local-store failure can
            // retry the PATCH without creating another cloud asset.
            if let index = pending.firstIndex(where: { $0.id == entry.id }) { pending[index].hubAssetID = asset.id.raw }
            try persist(pending)
            try await link(entry.installationID, entry.identity, asset.id.raw)
            try validate(context)
            let remaining = pending.filter { $0.id != entry.id }
            try persist(remaining); pending = remaining
        } catch { failures[entry.installationID] = externalFailure(error) }
    }
    private func validate(_ context: ExternalReferenceSyncContext) throws {
        guard context.isCurrent(), !Task.isCancelled else { throw CancellationError() }
    }
}
