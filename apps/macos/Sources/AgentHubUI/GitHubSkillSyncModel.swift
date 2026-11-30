import AgentHubContract
import AgentHubCore
import Foundation
import Observation

public enum GitHubSkillSyncAssetState: Equatable, Sendable {
    case syncing
    case upToDate(Date)
    case updated(revisionID: String, at: Date)
    case conflict(String)
    case failed(String)
}

/// Canonical helper for encoding and parsing GitHub upstream source metadata stored in `Asset.source`.
public enum GitHubSkillUpstreamSource {
    public static let sourceName = "github"

    public static func canonicalURL(from raw: String) -> Result<String, SkillIntakeError> {
        switch GitHubSkillURLParser.parse(raw) {
        case let .success(location):
            return .success(canonicalURL(for: location))
        case let .failure(error):
            return .failure(error)
        }
    }

    public static func canonicalURL(for location: GitHubSkillLocation) -> String {
        "https://github.com/\(location.owner)/\(location.repo)/tree/\(location.ref)/\(location.directory)"
    }

    public static func upstreamURL(for asset: Asset) -> String? {
        guard let source = asset.source,
              source.name.lowercased() == sourceName,
              let externalId = source.externalId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !externalId.isEmpty,
              case .success = GitHubSkillURLParser.parse(externalId)
        else { return nil }
        return externalId
    }

    public static func shortDisplayLabel(for urlString: String) -> String {
        guard case let .success(loc) = GitHubSkillURLParser.parse(urlString) else {
            return urlString
        }
        return "\(loc.owner)/\(loc.repo) · \(loc.directory) (\(loc.ref))"
    }
}

/// Client-side periodic & on-demand upstream GitHub skill sync.
///
/// Fetches the latest files from GitHub for Skill assets whose `Asset.source`
/// points to a valid GitHub directory, compares them against the server Head
/// revision, and publishes a new immutable Revision only when files changed.
@MainActor
@Observable
public final class GitHubSkillSyncModel {
    public static let allowedIntervals = [15, 30, 60, 180]

    public var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: HubLocalPreferences.githubSyncEnabled)
        }
    }

    public var intervalMinutes: Int {
        didSet {
            let clamped = Self.normalizedInterval(intervalMinutes)
            if intervalMinutes != clamped {
                intervalMinutes = clamped
                return
            }
            defaults.set(clamped, forKey: HubLocalPreferences.githubSyncIntervalMinutes)
        }
    }

    public private(set) var isSyncing = false
    public private(set) var syncingAssetIDs: Set<String> = []
    public private(set) var lastCheckedAt: Date?
    public private(set) var summaryStatus = ""
    public private(set) var lastFailure: PresentedFailure?
    public private(set) var assetStates: [String: GitHubSkillSyncAssetState] = [:]
    public private(set) var hasGitHubToken = false
    public private(set) var githubTokenPreview: String?
    public private(set) var tokenStatusMessage: String?
    public private(set) var tokenErrorMessage: String?
    public private(set) var activityStage: BackgroundActivityStage = .checking
    public private(set) var activityDetail = ""

    public var onRevisionPublished: (@MainActor (Asset, Revision) async -> Void)?

    private let session: SessionModel
    private let activity: ActivityModel?
    private let importer: any SkillPackageImporting
    private let tokenStore: any GitHubTokenStoring
    private let defaults: UserDefaults
    private var generation = 0

    public init(
        session: SessionModel,
        activity: ActivityModel? = nil,
        importer: (any SkillPackageImporting)? = nil,
        tokenStore: any GitHubTokenStoring = InMemoryGitHubTokenStore(),
        defaults: UserDefaults = .standard
    ) {
        self.session = session
        self.activity = activity
        self.tokenStore = tokenStore
        self.importer = importer ?? LiveSkillPackageImporter(tokenProvider: {
            await tokenStore.readToken()
        })
        self.defaults = defaults
        if defaults.object(forKey: HubLocalPreferences.githubSyncEnabled) != nil {
            self.enabled = defaults.bool(forKey: HubLocalPreferences.githubSyncEnabled)
        } else {
            self.enabled = true
        }
        let storedInterval = defaults.integer(forKey: HubLocalPreferences.githubSyncIntervalMinutes)
        self.intervalMinutes = storedInterval > 0 ? Self.normalizedInterval(storedInterval) : 30
    }

    public func refreshTokenStatus() async {
        let token = await tokenStore.readToken()
        if let token, !token.isEmpty {
            hasGitHubToken = true
            githubTokenPreview = GitHubTokenMask.preview(for: token)
        } else {
            hasGitHubToken = false
            githubTokenPreview = nil
        }
    }

    public func saveGitHubToken(_ raw: String) async -> Bool {
        tokenErrorMessage = nil
        tokenStatusMessage = nil
        do {
            let validated = try GitHubTokenMask.validate(raw)
            try await tokenStore.saveToken(validated)
            hasGitHubToken = true
            githubTokenPreview = GitHubTokenMask.preview(for: validated)
            tokenStatusMessage = "已保存到本机钥匙串，私有 GitHub 仓库导入与定时同步将自动使用此令牌。"
            return true
        } catch {
            tokenErrorMessage = error.localizedDescription
            return false
        }
    }

    public func clearGitHubToken() async {
        tokenErrorMessage = nil
        tokenStatusMessage = nil
        do {
            try await tokenStore.deleteToken()
            hasGitHubToken = false
            githubTokenPreview = nil
            tokenStatusMessage = "已从本机钥匙串移除 GitHub 令牌。"
        } catch {
            tokenErrorMessage = error.localizedDescription
        }
    }

    public func invalidateAccountScope() {
        generation += 1
        isSyncing = false
        syncingAssetIDs = []
        activityDetail = ""
        activityStage = .checking
        lastCheckedAt = nil
        summaryStatus = ""
        lastFailure = nil
        assetStates = [:]
    }

    public func cancel() {
        generation += 1
        isSyncing = false
        syncingAssetIDs = []
    }

    /// Runs periodic GitHub upstream checks while the app is open, signed in, and enabled.
    public func runPeriodicSync() async {
        // Let initial session restore & asset list load settle before the first background pull.
        do {
            try await session.runtime.sleep(.seconds(10))
        } catch {
            return
        }
        while !Task.isCancelled {
            if enabled, session.phase == .ready, session.authenticated {
                await syncAllTrackedSkills()
            }
            let waitMinutes = Self.normalizedInterval(intervalMinutes)
            var remainingSeconds = waitMinutes * 60
            while remainingSeconds > 0, !Task.isCancelled {
                let step = min(remainingSeconds, 30)
                do {
                    try await session.runtime.sleep(.seconds(step))
                } catch {
                    return
                }
                remainingSeconds -= step
                // If user changed interval down while sleeping, clamp immediately.
                let updatedMax = Self.normalizedInterval(intervalMinutes) * 60
                if remainingSeconds > updatedMax {
                    remainingSeconds = updatedMax
                }
            }
        }
    }

    /// Associates or clears a Skill asset's upstream GitHub source on the server (`PATCH /assets/:id`).
    @discardableResult
    public func setUpstreamGitHubURL(_ rawURL: String?, for asset: Asset) async throws -> Asset {
        guard let api = session.api, session.authenticated else {
            throw HubClientError.invalidRequest("请先登录。")
        }
        guard case .known(.skill) = asset.kind else {
            throw HubClientError.invalidRequest("只有 Skill 支持关联 GitHub 上游源。")
        }
        let sourcePatch: NullablePatch<AssetSourceBody>
        if let raw = rawURL?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let canonical = try GitHubSkillUpstreamSource.canonicalURL(from: raw).get()
            sourcePatch = .value(AssetSourceBody(name: GitHubSkillUpstreamSource.sourceName, externalId: canonical))
        } else {
            sourcePatch = .null
        }
        let updated = try await api.updateAsset(
            id: asset.id.raw,
            request: UpdateAssetRequest(source: sourcePatch),
            idempotencyKey: session.runtime.idempotencyKey()
        )
        if case .null = sourcePatch {
            assetStates.removeValue(forKey: asset.id.raw)
        }
        activity?.record(
            action: "asset.upstream.update",
            summary: sourcePatch == .null ? "已取消关联 GitHub 上游源。" : "已关联 GitHub 上游源。",
            resourceID: asset.id.raw,
            outcome: .succeeded
        )
        return updated
    }

    /// Checks every Skill asset in the user's account that has a GitHub upstream source.
    public func syncAllTrackedSkills() async {
        guard !isSyncing, session.phase == .ready, session.authenticated, let api = session.api else { return }
        let epoch = session.sessionEpoch
        let gen = generation
        isSyncing = true
        activityStage = .checking
        activityDetail = "正在查找关联 GitHub 上游的 Skill"
        lastFailure = nil
        defer {
            if session.sessionEpoch == epoch, generation == gen {
                isSyncing = false
                if syncingAssetIDs.isEmpty { activityDetail = "" }
            }
        }

        do {
            var tracked: [Asset] = []
            var cursor: String?
            var pages = 0
            repeat {
                let page = try await api.listAssets(AssetListQuery(kind: AssetKind.skill.rawValue, cursor: cursor))
                guard isCurrent(epoch: epoch, gen: gen, api: api) else { return }
                for item in page.items where GitHubSkillUpstreamSource.upstreamURL(for: item) != nil {
                    tracked.append(item)
                }
                cursor = page.nextCursor?.raw
                pages += 1
            } while cursor != nil && pages < 50

            guard isCurrent(epoch: epoch, gen: gen, api: api) else { return }
            guard !tracked.isEmpty else {
                lastCheckedAt = session.runtime.now()
                summaryStatus = "没有已关联 GitHub 上游的 Skill"
                return
            }

            var updatedCount = 0
            var unchangedCount = 0
            var failedCount = 0
            activityDetail = "已找到 \(tracked.count) 个关联 Skill，准备逐个同步"

            for asset in tracked {
                guard isCurrent(epoch: epoch, gen: gen, api: api) else { return }
                let outcome = await syncSingleSkillInternal(asset: asset, api: api, epoch: epoch, gen: gen)
                guard isCurrent(epoch: epoch, gen: gen, api: api) else { return }
                switch outcome {
                case .updated: updatedCount += 1
                case .upToDate: unchangedCount += 1
                case .conflict, .failed: failedCount += 1
                case .syncing: break
                }
            }

            lastCheckedAt = session.runtime.now()
            if updatedCount > 0 {
                summaryStatus = "已检查 \(tracked.count) 个 GitHub 技能：\(updatedCount) 个已发布新版本，\(unchangedCount) 个已是最新" + (failedCount > 0 ? "，\(failedCount) 个失败" : "")
            } else if failedCount > 0 {
                summaryStatus = "已检查 \(tracked.count) 个 GitHub 技能：\(unchangedCount) 个最新，\(failedCount) 个失败"
            } else {
                summaryStatus = "已检查 \(tracked.count) 个 GitHub 技能，全部已是最新"
            }
        } catch {
            guard isCurrent(epoch: epoch, gen: gen, api: api) else { return }
            guard !HubFailureMap.isCancellation(error) else { return }
            let presented = HubFailureMap.present(error)
            lastFailure = presented
            summaryStatus = "GitHub 同步检查失败：\(presented.message)"
        }
    }

    /// Manually checks and syncs one specific Skill asset from its GitHub upstream URL.
    @discardableResult
    public func syncSkill(_ asset: Asset) async -> GitHubSkillSyncAssetState {
        guard session.authenticated, let api = session.api else {
            let state = GitHubSkillSyncAssetState.failed("请先登录。")
            assetStates[asset.id.raw] = state
            return state
        }
        guard !syncingAssetIDs.contains(asset.id.raw) else {
            return .syncing
        }
        let epoch = session.sessionEpoch
        let gen = generation
        return await syncSingleSkillInternal(asset: asset, api: api, epoch: epoch, gen: gen)
    }

    private func syncSingleSkillInternal(
        asset: Asset,
        api: any HubAPI,
        epoch: UInt64,
        gen: Int
    ) async -> GitHubSkillSyncAssetState {
        guard let url = GitHubSkillUpstreamSource.upstreamURL(for: asset) else {
            let state = GitHubSkillSyncAssetState.failed("未关联有效的 GitHub 技能链接。")
            assetStates[asset.id.raw] = state
            return state
        }

        syncingAssetIDs.insert(asset.id.raw)
        assetStates[asset.id.raw] = .syncing
        activityStage = .checking
        activityDetail = "正在核对 \(asset.title) 的云端 Head"
        defer {
            if session.sessionEpoch == epoch, generation == gen {
                syncingAssetIDs.remove(asset.id.raw)
                if syncingAssetIDs.isEmpty, !isSyncing { activityDetail = "" }
            }
        }

        do {
            // 1. Read authoritative server asset & current Head revision
            let currentAsset = try await api.asset(id: asset.id.raw)
            guard isCurrent(epoch: epoch, gen: gen, api: api) else { return .failed("已取消") }

            var currentSkillContent: SkillContent?
            if let headID = currentAsset.headRevisionId?.raw {
                let headRevision = try await api.revision(assetId: currentAsset.id.raw, revisionId: headID)
                guard isCurrent(epoch: epoch, gen: gen, api: api) else { return .failed("已取消") }
                if case let .skill(skill) = headRevision.content {
                    currentSkillContent = skill
                }
            }

            // 2. Pull latest package from GitHub
            activityStage = .downloading
            activityDetail = "正在从 GitHub 拉取 \(currentAsset.title)"
            let draft: SkillPackageDraft
            do {
                draft = try await importer.importGitHub(urlString: url)
            } catch {
                guard isCurrent(epoch: epoch, gen: gen, api: api) else { return .failed("已取消") }
                let msg = SkillPackageEditing.intakeMessage(error, hasGitHubToken: hasGitHubToken)
                let state = GitHubSkillSyncAssetState.failed(msg)
                assetStates[asset.id.raw] = state
                activity?.record(
                    action: "github.sync",
                    summary: "\(asset.title) 拉取 GitHub 失败：\(msg)",
                    resourceID: asset.id.raw,
                    outcome: .failed,
                    failure: HubFailureMap.present(error)
                )
                return state
            }
            guard isCurrent(epoch: epoch, gen: gen, api: api) else { return .failed("已取消") }

            // 3. Validate skill package constraints before publishing
            activityStage = .validating
            activityDetail = "正在校验并比对 \(currentAsset.title)"
            let issues = SkillPackageEditing.issues(files: draft.files, slug: currentAsset.slug)
            if !issues.isEmpty {
                let msg = issues.joined(separator: "；")
                let state = GitHubSkillSyncAssetState.failed("上游内容校验未通过：\(msg)")
                assetStates[asset.id.raw] = state
                return state
            }

            // 4. Compare fetched content against current Head to avoid duplicate revisions
            if let existing = currentSkillContent, Self.matches(draft: draft, existing: existing) {
                let state = GitHubSkillSyncAssetState.upToDate(session.runtime.now())
                assetStates[asset.id.raw] = state
                return state
            }

            // 5. Publish new immutable Revision to Agent Hub server
            activityStage = .syncing
            activityDetail = "正在发布 \(currentAsset.title) 的新版本"
            let contentJSON = try SkillRevisionContent.json(from: draft)
            let created = try await api.createRevision(
                assetId: currentAsset.id.raw,
                request: CreateRevisionRequest(
                    baseRevisionId: currentAsset.headRevisionId?.raw,
                    content: contentJSON
                ),
                idempotencyKey: session.runtime.idempotencyKey()
            )
            guard isCurrent(epoch: epoch, gen: gen, api: api) else { return .failed("已取消") }

            let state = GitHubSkillSyncAssetState.updated(revisionID: created.id.raw, at: session.runtime.now())
            assetStates[asset.id.raw] = state
            activity?.record(
                action: "github.sync",
                summary: "已从 GitHub 同步 \(currentAsset.title) 并发布新版本 \(created.id.raw.prefix(8))。",
                resourceID: created.id.raw,
                outcome: .succeeded
            )
            await onRevisionPublished?(currentAsset, created)
            return state
        } catch {
            guard isCurrent(epoch: epoch, gen: gen, api: api) else { return .failed("已取消") }
            guard !HubFailureMap.isCancellation(error) else { return .failed("已取消") }
            let presented = HubFailureMap.present(error)
            let state: GitHubSkillSyncAssetState = presented.status == 409 || presented.code == "CONFLICT"
                ? .conflict("服务端 Head 已变化，本次未覆盖，请稍后重试。")
                : .failed(presented.message)
            assetStates[asset.id.raw] = state
            activity?.record(
                action: "github.sync",
                summary: "\(asset.title) GitHub 同步失败。",
                resourceID: asset.id.raw,
                outcome: .failed,
                failure: presented
            )
            return state
        }
    }

    /// True when the fetched GitHub draft produces the exact same files and description as the server's Head.
    static func matches(draft: SkillPackageDraft, existing: SkillContent) -> Bool {
        let parsed = SkillFrontmatterParser.parse(draft.file("SKILL.md")?.text ?? "")
        let fetchedDescription = (parsed.description ?? draft.description)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let existingDescription = existing.description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard fetchedDescription == existingDescription else { return false }

        let fetchedFiles = draft.files.sorted { $0.relativePath < $1.relativePath }
        let existingFiles = existing.files.sorted { $0.relativePath < $1.relativePath }
        guard fetchedFiles.count == existingFiles.count else { return false }

        for (lhs, rhs) in zip(fetchedFiles, existingFiles) {
            if lhs.relativePath != rhs.relativePath { return false }
            if lhs.executable != rhs.executable { return false }
            if lhs.byteLength != rhs.byteLength { return false }
            if HubDigest.sha256Hex(Data(lhs.text.utf8)) != rhs.digest.raw { return false }
        }
        return true
    }

    private func isCurrent(epoch: UInt64, gen: Int, api: any HubAPI) -> Bool {
        !Task.isCancelled && session.sessionEpoch == epoch && generation == gen && session.api === api
    }

    private static func normalizedInterval(_ raw: Int) -> Int {
        if allowedIntervals.contains(raw) { return raw }
        return allowedIntervals.min(by: { abs($0 - raw) < abs($1 - raw) }) ?? 30
    }
}
