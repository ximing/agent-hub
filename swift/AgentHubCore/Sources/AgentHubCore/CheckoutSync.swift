import AgentHubContract
import Foundation

public protocol SkillCheckoutWriting: Sendable {
    @discardableResult
    func apply(
        accountID: String,
        assetID: String,
        slug: String,
        revisionID: String,
        files: [LocalSkillCheckoutFile],
        serviceURL: String?
    ) throws -> URL
    func remove(accountID: String, assetIDs: Set<String>)
    func prune(accountID: String, keeping: Set<String>)
}

extension LocalSkillCheckoutStore: SkillCheckoutWriting {}

public struct CheckoutSyncItem: Codable, Equatable, Sendable {
    public var assetID: String
    public var status: String
    public var path: String?
    public var message: String?

    public init(assetID: String, status: String, path: String? = nil, message: String? = nil) {
        self.assetID = assetID
        self.status = status
        self.path = path
        self.message = message
    }
}

public struct CheckoutSyncReport: Codable, Equatable, Sendable {
    public var accountID: String
    public var complete: Bool
    public var pruned: Bool
    public var items: [CheckoutSyncItem]

    public init(accountID: String, complete: Bool, pruned: Bool, items: [CheckoutSyncItem]) {
        self.accountID = accountID
        self.complete = complete
        self.pruned = pruned
        self.items = items
    }

    public var succeeded: Bool {
        complete && items.allSatisfy { $0.status == "written" || $0.status == "removed" }
    }
}

public enum CheckoutSyncService {
    public static func syncAll(
        hub: any ContentHub,
        store: any SkillCheckoutWriting,
        accountID: String,
        serviceURL: String?,
        shouldContinue: @Sendable () async -> Bool = { true },
        writeGate: @Sendable () -> Bool = { true }
    ) async throws -> CheckoutSyncReport {
        let listing: AssetListing
        do {
            listing = try await ContentWorkflow.listAllAssets(kind: "skill", hub: hub)
        } catch {
            throw error
        }
        return try await apply(
            assets: listing.items.filter { $0.kind.raw == "skill" },
            complete: listing.complete,
            hub: hub,
            store: store,
            accountID: accountID,
            serviceURL: serviceURL,
            prune: listing.complete,
            shouldContinue: shouldContinue,
            writeGate: writeGate
        )
    }

    public static func syncAsset(
        assetID: String,
        hub: any ContentHub,
        store: any SkillCheckoutWriting,
        accountID: String,
        serviceURL: String?,
        shouldContinue: @Sendable () async -> Bool = { true },
        writeGate: @Sendable () -> Bool = { true }
    ) async throws -> CheckoutSyncReport {
        let asset = try await hub.asset(id: assetID)
        guard asset.kind.raw == "skill" else {
            throw ContentWorkflowError.validation("only a skill can be checked out")
        }
        return try await apply(
            assets: [asset],
            complete: true,
            hub: hub,
            store: store,
            accountID: accountID,
            serviceURL: serviceURL,
            prune: false,
            shouldContinue: shouldContinue,
            writeGate: writeGate
        )
    }

    public static func markdownPath(accountID: String, assetID: String, store: LocalSkillCheckoutStore) -> URL? {
        store.record(accountID: accountID, assetID: assetID)?.markdownURL
    }

    private static func apply(
        assets: [Asset],
        complete: Bool,
        hub: any ContentHub,
        store: any SkillCheckoutWriting,
        accountID: String,
        serviceURL: String?,
        prune: Bool,
        shouldContinue: @Sendable () async -> Bool,
        writeGate: @Sendable () -> Bool
    ) async throws -> CheckoutSyncReport {
        var items: [CheckoutSyncItem] = []
        var seen = Set<String>()
        if !complete {
            items.append(CheckoutSyncItem(
                assetID: "*",
                status: "stopped",
                message: "the skill list is incomplete, so existing checkouts were not removed"
            ))
        }
        for asset in assets {
            if await stopped(shouldContinue, writeGate: writeGate) {
                items.append(CheckoutSyncItem(assetID: asset.id.raw, status: "stopped", message: "canceled before this checkout was written"))
                return CheckoutSyncReport(accountID: accountID, complete: false, pruned: false, items: items)
            }
            seen.insert(asset.id.raw)
            guard let head = asset.headRevisionId?.raw else {
                if Task.isCancelled || !writeGate() {
                    items.append(CheckoutSyncItem(assetID: asset.id.raw, status: "stopped", message: "canceled before this checkout was written"))
                    return CheckoutSyncReport(accountID: accountID, complete: false, pruned: false, items: items)
                }
                store.remove(accountID: accountID, assetIDs: [asset.id.raw])
                items.append(CheckoutSyncItem(assetID: asset.id.raw, status: "removed", message: "the skill has no revision"))
                continue
            }
            let revision: Revision
            do {
                revision = try await hub.revision(assetId: asset.id.raw, revisionId: head)
            } catch {
                items.append(CheckoutSyncItem(assetID: asset.id.raw, status: "failed", message: "the head revision could not be read"))
                continue
            }
            if await stopped(shouldContinue, writeGate: writeGate) {
                items.append(CheckoutSyncItem(assetID: asset.id.raw, status: "stopped", message: "canceled before this checkout was written"))
                return CheckoutSyncReport(accountID: accountID, complete: false, pruned: false, items: items)
            }
            guard revision.id.raw == head, revision.assetId.raw == asset.id.raw else {
                items.append(CheckoutSyncItem(assetID: asset.id.raw, status: "stopped", message: "the head revision does not match the asset"))
                continue
            }
            guard case let .skill(content) = revision.content else {
                items.append(CheckoutSyncItem(assetID: asset.id.raw, status: "stopped", message: "this revision is not a skill"))
                continue
            }
            let files = content.files.map {
                LocalSkillCheckoutFile(relativePath: $0.relativePath, text: $0.text, executable: $0.executable)
            }
            if Task.isCancelled || !writeGate() {
                items.append(CheckoutSyncItem(assetID: asset.id.raw, status: "stopped", message: "canceled before this checkout was written"))
                return CheckoutSyncReport(accountID: accountID, complete: false, pruned: false, items: items)
            }
            do {
                let url = try store.apply(
                    accountID: accountID,
                    assetID: asset.id.raw,
                    slug: asset.slug,
                    revisionID: revision.id.raw,
                    files: files,
                    serviceURL: serviceURL
                )
                items.append(CheckoutSyncItem(assetID: asset.id.raw, status: "written", path: url.path))
            } catch let error as LocalSkillCheckoutError {
                items.append(CheckoutSyncItem(assetID: asset.id.raw, status: "stopped", message: message(error)))
            } catch {
                items.append(CheckoutSyncItem(assetID: asset.id.raw, status: "stopped", message: "the checkout could not be written"))
            }
        }
        let continued = await shouldContinue()
        let open = !Task.isCancelled && writeGate()
        let shouldPrune = prune && open && continued
        if shouldPrune {
            store.prune(accountID: accountID, keeping: seen)
        }
        return CheckoutSyncReport(accountID: accountID, complete: complete && open, pruned: shouldPrune, items: items)
    }

    private static func stopped(_ shouldContinue: @Sendable () async -> Bool, writeGate: @Sendable () -> Bool) async -> Bool {
        await ImmediateWriteBoundary.blocked(shouldContinue, writeGate: writeGate)
    }

    private static func message(_ error: LocalSkillCheckoutError) -> String {
        switch error {
        case .invalidLocation: return "the account or skill identifier cannot be a local path"
        case .missingSkillMarkdown: return "this revision has no SKILL.md and was not written"
        case .missingInlineText: return "a file has no inline text, so the previous checkout was kept"
        case .occupiedDirectory: return "the local directory exists and is not owned by this checkout"
        case .externalModification: return "the central skill or installed copy was modified and was not overwritten"
        case .io: return "the checkout could not be written"
        }
    }
}
