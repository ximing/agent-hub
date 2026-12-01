import AgentHubContract
import Darwin
import Foundation

public enum ExternalMetadataError: Error, Equatable, Sendable {
    case corrupt
    case accountMismatch
    case noteTooLong
    case unboundAccount
    /// The saved consent was revoked before this create or update started.
    case consentRevoked
}

/// Safe consent and reference metadata. Skill bytes, upstream descriptions and locator secrets are not representable here.
public struct ExternalMetadataEntry: Codable, Equatable, Sendable, Identifiable {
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

    public init(id: String, installationID: String, identity: ManagedInstallationIdentity, serviceURL: String, accountID: String,
                hubAssetID: String?, slug: String, title: String, tags: [String], note: String, reference: ExternalReference) {
        self.id = id
        self.installationID = installationID
        self.identity = identity
        self.serviceURL = serviceURL
        self.accountID = accountID
        self.hubAssetID = hubAssetID
        self.slug = slug
        self.title = title
        self.tags = tags
        self.note = note
        self.reference = reference
    }
}

public struct ExternalMetadataConsent: Codable, Equatable, Sendable {
    public let serviceURL: String
    public let accountID: String
    /// Increases on an explicit grant. A refresh may proceed only when this value is still current.
    public let generation: UInt64

    public init(serviceURL: String, accountID: String, generation: UInt64 = 1) {
        self.serviceURL = serviceURL
        self.accountID = accountID
        self.generation = generation
    }

    private enum CodingKeys: String, CodingKey {
        case serviceURL, accountID, generation
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        serviceURL = try container.decode(String.self, forKey: .serviceURL)
        accountID = try container.decode(String.self, forKey: .accountID)
        generation = try container.decodeIfPresent(UInt64.self, forKey: .generation) ?? 1
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(serviceURL, forKey: .serviceURL)
        try container.encode(accountID, forKey: .accountID)
        try container.encode(generation, forKey: .generation)
    }
}

/// Consent captured before a refresh. The locked refresh compares this generation and does not write a missing consent back.
public struct ExternalMetadataAuthorization: Equatable, Sendable {
    public var installationID: String
    public var serviceURL: String
    public var accountID: String
    public var generation: UInt64

    public init(installationID: String, serviceURL: String, accountID: String, generation: UInt64) {
        self.installationID = installationID
        self.serviceURL = serviceURL
        self.accountID = accountID
        self.generation = generation
    }
}

public struct ExternalMetadataSnapshot: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var entries: [ExternalMetadataEntry]
    public var consents: [String: ExternalMetadataConsent]
    /// Highest consent generation revoked for an installation. A later explicit grant uses a greater generation.
    public var revokedGenerations: [String: UInt64]

    public init(schemaVersion: Int = 1, entries: [ExternalMetadataEntry] = [], consents: [String: ExternalMetadataConsent] = [:],
                revokedGenerations: [String: UInt64] = [:]) {
        self.schemaVersion = schemaVersion
        self.entries = entries
        self.consents = consents
        self.revokedGenerations = revokedGenerations
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, entries, consents, revokedGenerations
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        entries = try container.decodeIfPresent([ExternalMetadataEntry].self, forKey: .entries) ?? []
        consents = try container.decodeIfPresent([String: ExternalMetadataConsent].self, forKey: .consents) ?? [:]
        revokedGenerations = try container.decodeIfPresent([String: UInt64].self, forKey: .revokedGenerations) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(entries, forKey: .entries)
        try container.encode(consents, forKey: .consents)
        try container.encode(revokedGenerations, forKey: .revokedGenerations)
    }
}

/// `~/Library/Application Support/AgentHub/external-metadata/outbox.json` under the injected home.
public struct ExternalMetadataOutboxStore: Sendable {
    public let directory: URL
    public let fileURL: URL

    public init(home: URL) {
        directory = StatePaths(home: home).applicationSupport.appendingPathComponent("external-metadata", isDirectory: true)
        fileURL = directory.appendingPathComponent("outbox.json", isDirectory: false)
    }

    /// A missing file is an empty snapshot and is not created. Corrupt JSON is not treated as empty.
    public func load() throws -> ExternalMetadataSnapshot {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return ExternalMetadataSnapshot() }
        let directory = try ManagedDirectory(url: self.directory, create: false)
        guard let data = try directory.read("outbox.json", limit: 1_048_576) else { return ExternalMetadataSnapshot() }
        let snapshot = try decode(data)
        guard snapshot.schemaVersion == 1 else { throw ExternalMetadataError.corrupt }
        return snapshot
    }

    /// Explicit grant. Replaces the same installation, service and account, then writes a new consent generation.
    /// The lock covers the read, the edit and the write. Callers cannot save an older snapshot over that result.
    public func enqueue(_ entry: ExternalMetadataEntry) throws {
        let safe = try ExternalMetadataSync.storedEntry(entry)
        try mutate { snapshot in
            let revoked = snapshot.revokedGenerations[safe.installationID] ?? 0
            let current = snapshot.consents[safe.installationID]?.generation ?? 0
            let generation = max(revoked, current) + 1
            snapshot.entries.removeAll {
                $0.installationID == safe.installationID && $0.serviceURL == safe.serviceURL && $0.accountID == safe.accountID
            }
            snapshot.entries.append(safe)
            snapshot.consents[safe.installationID] = ExternalMetadataConsent(
                serviceURL: safe.serviceURL, accountID: safe.accountID, generation: generation)
        }
    }

    /// Refresh from a consent the caller already observed. The comparison happens inside the outbox lock.
    /// A missing, revoked, or newer consent is left unchanged, so a stale refresh cannot grant authorization again.
    @discardableResult
    public func refresh(_ entry: ExternalMetadataEntry, expected: ExternalMetadataAuthorization) throws -> Bool {
        let safe = try ExternalMetadataSync.storedEntry(entry)
        var accepted = false
        try mutate { snapshot in
            guard expected.installationID == safe.installationID,
                  LocalInstallationStore.normalizeServiceURL(expected.serviceURL) == LocalInstallationStore.normalizeServiceURL(safe.serviceURL),
                  expected.accountID == safe.accountID else { return }
            guard let consent = snapshot.consents[safe.installationID],
                  consent.generation == expected.generation,
                  LocalInstallationStore.normalizeServiceURL(consent.serviceURL) == LocalInstallationStore.normalizeServiceURL(expected.serviceURL),
                  consent.accountID == expected.accountID else { return }
            let revoked = snapshot.revokedGenerations[safe.installationID] ?? 0
            guard consent.generation > revoked else { return }
            snapshot.entries.removeAll {
                $0.installationID == safe.installationID && $0.serviceURL == safe.serviceURL && $0.accountID == safe.accountID
            }
            snapshot.entries.append(safe)
            accepted = true
        }
        return accepted
    }

    /// Re-reads the outbox. Create and update may start only when this entry and the expected consent generation are still current.
    public func allowsSubmission(entryID: String, installationID: String, serviceURL: String, accountID: String, generation: UInt64) -> Bool {
        let service = LocalInstallationStore.normalizeServiceURL(serviceURL)
        guard let snapshot = try? load(), snapshot.schemaVersion == 1 else { return false }
        guard snapshot.entries.contains(where: {
            $0.id == entryID && $0.installationID == installationID && $0.accountID == accountID &&
                LocalInstallationStore.normalizeServiceURL($0.serviceURL) == service
        }) else { return false }
        guard let consent = snapshot.consents[installationID],
              consent.generation == generation,
              consent.accountID == accountID,
              LocalInstallationStore.normalizeServiceURL(consent.serviceURL) == service else { return false }
        let revoked = snapshot.revokedGenerations[installationID] ?? 0
        return generation > revoked
    }

    public func rememberHubAssetID(entryID: String, hubAssetID: String) throws {
        try mutate { snapshot in
            guard let index = snapshot.entries.firstIndex(where: { $0.id == entryID }) else { return }
            snapshot.entries[index].hubAssetID = hubAssetID
        }
    }

    public func drop(entryID: String) throws {
        try mutate { snapshot in
            snapshot.entries.removeAll { $0.id == entryID }
        }
    }

    /// Removes one installation's entries and consent and records the revoked generation. Other accounts stay.
    public func revoke(installationID: String) throws {
        try mutate { snapshot in
            if let consent = snapshot.consents[installationID] {
                let prior = snapshot.revokedGenerations[installationID] ?? 0
                snapshot.revokedGenerations[installationID] = max(prior, consent.generation)
            }
            snapshot.entries.removeAll { $0.installationID == installationID }
            snapshot.consents.removeValue(forKey: installationID)
        }
    }

    /// Holds the outbox lock from the fresh read through the publish of the new bytes. Network calls stay outside.
    private func mutate(_ body: (inout ExternalMetadataSnapshot) throws -> Void) throws {
        let directory = try ManagedDirectory(url: self.directory, create: true)
        let lock = try OutboxTransactionLock(directory: directory)
        defer { lock.release() }
        var snapshot = ExternalMetadataSnapshot()
        if let data = try directory.read("outbox.json", limit: 1_048_576) {
            snapshot = try decode(data)
            guard snapshot.schemaVersion == 1 else { throw ExternalMetadataError.corrupt }
        }
        let original = snapshot
        try body(&snapshot)
        guard snapshot.schemaVersion == 1 else { throw ExternalMetadataError.corrupt }
        if snapshot == original { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try directory.write("outbox.json", data: try encoder.encode(snapshot))
    }

    private func decode(_ data: Data) throws -> ExternalMetadataSnapshot {
        do { return try JSONDecoder().decode(ExternalMetadataSnapshot.self, from: data) }
        catch { throw ExternalMetadataError.corrupt }
    }
}

public enum ExternalMetadataSync {
    /// Opaque ids from the plugin locator contract, plus `url` after structural checks.
    /// Any other key is free text and is dropped. A keyword miss is not evidence that a value is safe.
    private static let identifierKeys: Set<String> = ["spaceId"]
    private static let urlKeys: Set<String> = ["url"]
    private static let safeQueryNames: Set<String> = ["ref", "rev", "version"]
    private static let credentialQueryNames: Set<String> = [
        "token", "access_token", "refresh_token", "id_token", "password", "passwd", "pwd", "secret",
        "signature", "sig", "jwt", "code", "api_key", "apikey", "api-key", "auth", "authorization",
        "credential", "credentials", "client_secret", "key", "x-amz-signature", "x-amz-credential",
        "x-amz-security-token", "x-amz-algorithm", "x-amz-date", "x-amz-signedheaders", "x-amz-expires",
        "googleaccessid",
    ]

    public static func sanitizedLocatorHints(_ hints: [String: String]) -> [String: String] {
        var kept: [String: String] = [:]
        for (key, value) in hints {
            guard let safe = sanitizedLocator(key: key, value: value) else { continue }
            kept[key] = safe
        }
        return kept
    }

    /// Copies one entry with locator hints reduced to values this process can prove are not credentials.
    public static func storedEntry(_ entry: ExternalMetadataEntry) throws -> ExternalMetadataEntry {
        let reference = try ExternalReference(
            pluginId: entry.reference.pluginId, externalId: entry.reference.externalId,
            externalName: entry.reference.externalName, upstreamVersion: entry.reference.upstreamVersion,
            expectedDigest: entry.reference.expectedDigest, locatorHints: sanitizedLocatorHints(entry.reference.locatorHints))
        return ExternalMetadataEntry(
            id: entry.id, installationID: entry.installationID, identity: entry.identity,
            serviceURL: entry.serviceURL, accountID: entry.accountID, hubAssetID: entry.hubAssetID,
            slug: entry.slug, title: entry.title, tags: entry.tags, note: entry.note, reference: reference)
    }

    private static func sanitizedLocator(key: String, value: String) -> String? {
        if identifierKeys.contains(key) { return safeIdentifier(value) }
        if urlKeys.contains(key) { return sanitizedURL(value) }
        return nil
    }

    private static func safeIdentifier(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...128).contains(trimmed.utf16.count), !containsCredentialMaterial(trimmed) else { return nil }
        guard let first = trimmed.unicodeScalars.first, CharacterSet.alphanumerics.contains(first) else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return trimmed
    }

    private static func sanitizedURL(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...256).contains(trimmed.utf16.count), !trimmed.contains("@"), !containsCredentialMaterial(trimmed) else { return nil }
        guard var components = URLComponents(string: trimmed) else { return nil }
        guard let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return nil }
        if components.user != nil || components.password != nil || components.fragment != nil { return nil }
        guard let host = components.host, !host.isEmpty else { return nil }
        if let items = components.queryItems {
            var kept: [URLQueryItem] = []
            for item in items {
                let name = item.name.lowercased()
                if credentialQueryNames.contains(name) { continue }
                guard safeQueryNames.contains(name), let itemValue = item.value, let safe = safeIdentifier(itemValue) else { return nil }
                kept.append(URLQueryItem(name: name, value: safe))
            }
            components.queryItems = kept.isEmpty ? nil : kept
        }
        components.scheme = scheme
        components.fragment = nil
        components.user = nil
        components.password = nil
        guard let result = components.string, (1...256).contains(result.utf16.count), !containsCredentialMaterial(result) else { return nil }
        return result
    }

    private static func containsCredentialMaterial(_ text: String) -> Bool {
        let lower = text.lowercased()
        let markers = [
            "ghp_", "gho_", "ghu_", "ghs_", "ghr_", "github_pat_", "glpat-",
            "xoxb-", "xoxp-", "xoxa-", "xoxs-", "xoxr-", "ah_pat_", "ah_session_", "-----begin ",
        ]
        if markers.contains(where: { lower.contains($0) }) { return true }
        let scalars = Array(text.unicodeScalars)
        let prefix: [UnicodeScalar] = ["A", "K", "I", "A"]
        guard scalars.count >= 20 else { return false }
        for index in 0...(scalars.count - 20) {
            guard scalars[index..<(index + 4)].elementsEqual(prefix) else { continue }
            let tail = scalars[(index + 4)..<(index + 20)]
            if tail.allSatisfy({ (48...57).contains($0.value) || (65...90).contains($0.value) }) { return true }
        }
        return false
    }

    public static func makeEntry(id: String = UUID().uuidString.lowercased(), record: ManagedInstallationRecord,
                                 policy: PluginManifest.MetadataSyncPolicy, title: String, tags: [String], note: String,
                                 pluginID: String, externalID: String, externalName: String, upstreamVersion: String?,
                                 digest: String, locatorHints: [String: String], serviceURL: String, accountID: String,
                                 hubAssetID: String? = nil) throws -> ExternalMetadataEntry {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf16.count <= 4000 else { throw ExternalMetadataError.noteTooLong }
        let expectedDigest = policy.allowDigest ? try JSONDecoder().decode(Sha256Hex.self, from: JSONEncoder().encode(digest)) : nil
        let reference = try ExternalReference(
            pluginId: pluginID, externalId: externalID, externalName: externalName, upstreamVersion: upstreamVersion,
            expectedDigest: expectedDigest, locatorHints: sanitizedLocatorHints(locatorHints))
        return ExternalMetadataEntry(
            id: id, installationID: record.id, identity: record.identity,
            serviceURL: LocalInstallationStore.normalizeServiceURL(serviceURL), accountID: accountID, hubAssetID: hubAssetID,
            slug: record.slug, title: policy.allowTitle ? title : record.slug,
            tags: policy.allowTags ? tags : [], note: trimmed, reference: reference)
    }

    /// Lists or patches only after the account, service and `isCurrent` check. A stored hub id is never used to create a second asset.
    @MainActor
    public static func publish(entry: ExternalMetadataEntry, serviceURL: String, accountID: String,
                               isCurrent: nonisolated(nonsending) () async -> Bool,
                               listAssets: @MainActor (AssetListQuery) async throws -> AssetPage,
                               fetchAsset: @MainActor (String) async throws -> Asset,
                               createAsset: @MainActor (CreateAssetRequest, String?) async throws -> Asset,
                               updateAsset: @MainActor (String, UpdateAssetRequest, String?) async throws -> Asset,
                               rememberHubAssetID: @MainActor (String) throws -> Void,
                               link: @MainActor (String) async throws -> Void,
                               emptyDescriptionIsNull: Bool = false,
                               mutationAuthorized: (@Sendable () -> Bool)? = nil) async throws -> Asset {
        let service = LocalInstallationStore.normalizeServiceURL(serviceURL)
        guard entry.accountID == accountID, entry.serviceURL == service else { throw ExternalMetadataError.accountMismatch }
        let safe = try storedEntry(entry)
        guard await isCurrent(), !Task.isCancelled else { throw CancellationError() }
        var existing: Asset?
        if let id = entry.hubAssetID {
            existing = try await fetchAsset(id)
            guard await isCurrent(), !Task.isCancelled else { throw CancellationError() }
        } else {
            var cursor: String?
            var seen = Set<String>()
            var conflictingSlug = false
            repeat {
                let page = try await listAssets(AssetListQuery(kind: "skill", cursor: cursor, limit: 100, storageMode: .externalReference))
                guard await isCurrent(), !Task.isCancelled else { throw CancellationError() }
                if let match = page.items.first(where: {
                    $0.externalReference?.pluginId == entry.reference.pluginId && $0.externalReference?.externalId == entry.reference.externalId
                }) {
                    existing = match
                    break
                }
                conflictingSlug = conflictingSlug || page.items.contains { $0.slug == entry.slug }
                cursor = page.nextCursor?.raw
                if let cursor, !seen.insert(cursor).inserted {
                    throw HubClientError.invalidRequest("服务端返回重复分页游标。")
                }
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
            let update = ExternalReferenceUpdate(
                externalName: safe.reference.externalName,
                upstreamVersion: safe.reference.upstreamVersion.map { .value($0) } ?? .null,
                expectedDigest: safe.reference.expectedDigest.map { .value($0) } ?? .null,
                locatorHints: safe.reference.locatorHints)
            let description: NullablePatch<String> = entry.note.isEmpty ? .unchanged : .value(entry.note)
            guard await isCurrent(), !Task.isCancelled else { throw CancellationError() }
            guard mutationAuthorized?() ?? true else { throw ExternalMetadataError.consentRevoked }
            asset = try await updateAsset(existing.id.raw, UpdateAssetRequest(description: description, externalReference: update), entry.id)
        } else {
            let description = entry.note.isEmpty && emptyDescriptionIsNull ? nil : entry.note
            guard await isCurrent(), !Task.isCancelled else { throw CancellationError() }
            guard mutationAuthorized?() ?? true else { throw ExternalMetadataError.consentRevoked }
            asset = try await createAsset(CreateAssetRequest(
                kind: "skill", slug: safe.slug, title: safe.title, description: description, tags: safe.tags,
                favorite: false, source: nil, storageMode: .externalReference, externalReference: safe.reference), safe.id)
        }
        guard await isCurrent(), !Task.isCancelled else { throw CancellationError() }
        guard asset.externalReference?.pluginId == entry.reference.pluginId,
              asset.externalReference?.externalId == entry.reference.externalId else {
            throw HubClientError.invalidRequest("服务端未返回匹配的外部引用，元数据仍待同步。")
        }
        try rememberHubAssetID(asset.id.raw)
        try await link(asset.id.raw)
        guard await isCurrent(), !Task.isCancelled else { throw CancellationError() }
        return asset
    }
}

/// Blocking lock for one outbox read-modify-write. Installation locks stay non-blocking and are a different file.
private final class OutboxTransactionLock {
    private var fd: Int32 = -1

    init(directory: ManagedDirectory) throws {
        let opened = try Self.openLock(directory)
        fd = opened
        var stamp = stat()
        guard fstat(fd, &stamp) == 0, posixKind(stamp.st_mode) == "file", stamp.st_uid == geteuid(), stamp.st_nlink == 1 else {
            release()
            throw ManagedInstallationError.invalidAuthorization
        }
        while flock(fd, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            release()
            throw ManagedInstallationError.io("lock outbox")
        }
        if fchmod(fd, 0o600) != 0 {
            release()
            throw ManagedInstallationError.io("protect outbox lock")
        }
    }

    /// Darwin returns `ENOENT` from `openat(O_CREAT|O_NOFOLLOW)` when another process creates this name in the same window.
    /// A symlink still fails with `ELOOP` and is not opened.
    private static func openLock(_ directory: ManagedDirectory) throws -> Int32 {
        let createFlags = O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        let existingFlags = O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        for _ in 0..<8 {
            let opened = openat(directory.fd, ".outbox.lock", createFlags, 0o600)
            if opened >= 0 { return opened }
            let error = errno
            if error == EINTR || error == ENOENT { continue }
            if error == EEXIST {
                let existing = openat(directory.fd, ".outbox.lock", existingFlags)
                if existing >= 0 { return existing }
                let again = errno
                if again == ENOENT || again == EINTR { continue }
            }
            break
        }
        throw ManagedInstallationError.io("open outbox lock")
    }

    func release() {
        if fd >= 0 {
            _ = flock(fd, LOCK_UN)
            close(fd)
            fd = -1
        }
    }

    deinit { release() }
}
