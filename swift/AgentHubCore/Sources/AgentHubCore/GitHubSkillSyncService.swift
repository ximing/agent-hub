import AgentHubContract
import Foundation

public struct GitHubSyncItem: Codable, Equatable, Sendable {
    public var assetID: String
    public var outcome: String
    public var revisionID: String?
    public var message: String?
    /// Stable code for App copy. CLI text stays on `message` and is not translated here.
    public var failureCode: String?

    public init(assetID: String, outcome: String, revisionID: String? = nil, message: String? = nil, failureCode: String? = nil) {
        self.assetID = assetID
        self.outcome = outcome
        self.revisionID = revisionID
        self.message = message
        self.failureCode = failureCode
    }
}

public enum GitHubSkillSyncService {
    /// Reads the current Head, pulls the upstream package, and publishes only when the files or description differ.
    /// A 409 is reported and is not retried against a newer Head.
    public static func syncAsset(
        assetID: String,
        hub: any ContentHub,
        importer: any SkillPackageImporting,
        idempotencyKey: String,
        hasToken: Bool,
        shouldContinue: @Sendable () async -> Bool = { true },
        writeGate: @Sendable () -> Bool = { true },
        onPublished: (@Sendable (Asset, Revision) async -> Void)? = nil
    ) async -> GitHubSyncItem {
        if await stopped(shouldContinue, writeGate: writeGate) {
            return GitHubSyncItem(assetID: assetID, outcome: "canceled", message: "canceled before this asset was written")
        }
        let asset: Asset
        do {
            asset = try await hub.asset(id: assetID)
        } catch {
            return failed(assetID, error, hasToken: hasToken)
        }
        guard asset.kind.raw == "skill", let url = GitHubUpstream.upstreamURL(for: asset) else {
            return GitHubSyncItem(assetID: assetID, outcome: "failed", message: "this asset has no GitHub skill upstream")
        }
        let existing: SkillContent?
        do {
            existing = try await headSkill(asset, hub: hub)
        } catch {
            return failed(assetID, error, hasToken: hasToken)
        }
        if await stopped(shouldContinue, writeGate: writeGate) {
            return GitHubSyncItem(assetID: assetID, outcome: "canceled", message: "canceled before this asset was written")
        }
        let draft: SkillPackageDraft
        do {
            draft = try await importer.importGitHub(urlString: url)
        } catch {
            return failed(assetID, error, hasToken: hasToken)
        }
        let issues = SkillPackageIssues.collect(files: draft.files, slug: asset.slug)
        if !issues.isEmpty {
            return GitHubSyncItem(assetID: assetID, outcome: "failed", message: issues.joined(separator: "\n"))
        }
        if let existing, GitHubSkillComparison.matches(draft: draft, existing: existing) {
            return GitHubSyncItem(assetID: assetID, outcome: "upToDate", message: "upstream matches the current head")
        }
        if await stopped(shouldContinue, writeGate: writeGate) {
            return GitHubSyncItem(assetID: assetID, outcome: "canceled", message: "canceled before this asset was written")
        }
        let content: JSONValue
        do {
            content = try SkillRevisionContent.json(from: draft)
        } catch {
            return GitHubSyncItem(assetID: assetID, outcome: "failed", message: error.localizedDescription)
        }
        if Task.isCancelled || !writeGate() {
            return GitHubSyncItem(assetID: assetID, outcome: "canceled", message: "canceled before this asset was written")
        }
        do {
            let revision = try await hub.createRevision(
                assetId: asset.id.raw,
                request: CreateRevisionRequest(baseRevisionId: asset.headRevisionId?.raw, content: content),
                idempotencyKey: idempotencyKey
            )
            let rejected = asset.headRevisionId.map { [$0.raw] } ?? []
            try ContentWorkflow.requirePublished(revision, assetID: asset.id.raw, distinctFrom: rejected)
            await onPublished?(asset, revision)
            return GitHubSyncItem(assetID: assetID, outcome: "updated", revisionID: revision.id.raw)
        } catch let error as HubClientError {
            if case .conflict = error {
                return GitHubSyncItem(
                    assetID: assetID,
                    outcome: "conflict",
                    message: "the asset head changed; this sync did not overwrite it"
                )
            }
            return failed(assetID, error, hasToken: hasToken)
        } catch {
            return failed(assetID, error, hasToken: hasToken)
        }
    }

    public static func syncAll(
        hub: any ContentHub,
        importer: any SkillPackageImporting,
        idempotencyKey: String,
        hasToken: Bool,
        shouldContinue: @Sendable () async -> Bool = { true },
        writeGate: @Sendable () -> Bool = { true }
    ) async throws -> [GitHubSyncItem] {
        let listing = try await ContentWorkflow.listAllAssets(kind: "skill", hub: hub)
        var items: [GitHubSyncItem] = []
        if !listing.complete {
            items.append(GitHubSyncItem(
                assetID: "*",
                outcome: "failed",
                message: "the skill list stopped before the last page; remaining assets were not written"
            ))
        }
        for asset in listing.items where GitHubUpstream.upstreamURL(for: asset) != nil {
            if await stopped(shouldContinue, writeGate: writeGate) {
                items.append(GitHubSyncItem(assetID: asset.id.raw, outcome: "canceled", message: "canceled before this asset was written"))
                break
            }
            let item = await syncAsset(
                assetID: asset.id.raw,
                hub: hub,
                importer: importer,
                idempotencyKey: idempotencyKey + ":" + asset.id.raw,
                hasToken: hasToken,
                shouldContinue: shouldContinue,
                writeGate: writeGate
            )
            items.append(item)
            if item.outcome == "canceled" { break }
        }
        return items
    }

    /// Patches source metadata only. A successful link is not a published revision.
    public static func setUpstream(assetID: String, rawURL: String?, hub: any ContentHub, idempotencyKey: String,
                                   writeGate: @Sendable () -> Bool = { true }) async throws -> Asset {
        if Task.isCancelled || !writeGate() { throw CancellationError() }
        let asset = try await hub.asset(id: assetID)
        if Task.isCancelled || !writeGate() { throw CancellationError() }
        guard asset.kind.raw == "skill" else {
            throw ContentWorkflowError.validation("only a skill can link a GitHub upstream")
        }
        let source: NullablePatch<AssetSourceBody>
        if let rawURL {
            let canonical = try GitHubUpstream.canonicalURL(from: rawURL).get()
            source = .value(AssetSourceBody(name: GitHubUpstream.sourceName, externalId: canonical))
        } else {
            source = .null
        }
        if Task.isCancelled || !writeGate() { throw CancellationError() }
        return try await hub.updateAsset(
            id: assetID,
            request: UpdateAssetRequest(source: source),
            idempotencyKey: idempotencyKey
        )
    }

    private static func stopped(_ shouldContinue: @Sendable () async -> Bool, writeGate: @Sendable () -> Bool) async -> Bool {
        await ImmediateWriteBoundary.blocked(shouldContinue, writeGate: writeGate)
    }

    private static func headSkill(_ asset: Asset, hub: any ContentHub) async throws -> SkillContent? {
        guard let head = asset.headRevisionId?.raw else { return nil }
        let revision = try await hub.revision(assetId: asset.id.raw, revisionId: head)
        guard revision.id.raw == head, revision.assetId.raw == asset.id.raw else {
            throw ContentWorkflowError.validation("head revision does not match the asset")
        }
        if case let .skill(content) = revision.content { return content }
        return nil
    }

    private static func failed(_ assetID: String, _ error: Error, hasToken: Bool) -> GitHubSyncItem {
        if error is CancellationError {
            return GitHubSyncItem(assetID: assetID, outcome: "canceled", message: "canceled before this asset was written")
        }
        let failure = GitHubAccessFailure.classify(error, hasToken: hasToken)
        return GitHubSyncItem(assetID: assetID, outcome: "failed", message: failure.cliMessage, failureCode: failure.failureCode)
    }
}
