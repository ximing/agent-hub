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
        GitHubUpstream.canonicalURL(from: raw)
    }

    public static func canonicalURL(for location: GitHubSkillLocation) -> String {
        GitHubUpstream.canonicalURL(for: location)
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
    public static let allowedIntervals = GitHubSyncSchedule.allowedIntervals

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
    private var admission = OperationAdmission()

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
        admission.close()
        admission = OperationAdmission()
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
        admission.close()
        admission = OperationAdmission()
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
        let admission = self.admission
        let access = session.installationAccess
        let sourcePatch: NullablePatch<AssetSourceBody>
        if let raw = rawURL?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let canonical = try GitHubSkillUpstreamSource.canonicalURL(from: raw).get()
            sourcePatch = .value(AssetSourceBody(name: GitHubSkillUpstreamSource.sourceName, externalId: canonical))
        } else {
            sourcePatch = .null
        }
        guard admission.allows(access) else { throw CancellationError() }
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
        guard GitHubSkillUpstreamSource.upstreamURL(for: asset) != nil else {
            let state = GitHubSkillSyncAssetState.failed("未关联有效的 GitHub 技能链接。")
            assetStates[asset.id.raw] = state
            return state
        }

        syncingAssetIDs.insert(asset.id.raw)
        assetStates[asset.id.raw] = .syncing
        activityStage = .downloading
        activityDetail = "正在从 GitHub 拉取 \(asset.title)"
        defer {
            if session.sessionEpoch == epoch, generation == gen {
                syncingAssetIDs.remove(asset.id.raw)
                if syncingAssetIDs.isEmpty, !isSyncing { activityDetail = "" }
            }
        }

        let continueFlag = IsolatedFlag { [weak self] in
            guard let self else { return false }
            return self.isCurrent(epoch: epoch, gen: gen, api: api)
        }
        let admission = self.admission
        let access = session.installationAccess
        let publisher = IsolatedPublish()
        publisher.handler = { [weak self] published, revision in
            await self?.onRevisionPublished?(published, revision)
        }
        let item = await GitHubSkillSyncService.syncAsset(
            assetID: asset.id.raw,
            hub: HubContentHub(api),
            importer: importer,
            idempotencyKey: session.runtime.idempotencyKey(),
            hasToken: hasGitHubToken,
            shouldContinue: { await continueFlag.get() },
            writeGate: { admission.allows(access) },
            onPublished: { published, revision in await publisher.call(published, revision) }
        )
        let state = githubState(item, title: asset.title)
        assetStates[asset.id.raw] = state
        switch state {
        case .updated(let revisionID, _):
            activity?.record(
                action: "github.sync",
                summary: "已从 GitHub 同步 \(asset.title) 并发布新版本 \(revisionID.prefix(8))。",
                resourceID: revisionID,
                outcome: .succeeded
            )
        case .failed(let message):
            activity?.record(
                action: "github.sync",
                summary: "\(asset.title) GitHub 同步失败：\(message)",
                resourceID: asset.id.raw,
                outcome: .failed,
                failure: PresentedFailure(code: item.failureCode ?? "GITHUB", message: message, status: nil)
            )
        case .conflict(let message):
            activity?.record(
                action: "github.sync",
                summary: "\(asset.title) GitHub 同步失败。",
                resourceID: asset.id.raw,
                outcome: .failed,
                failure: PresentedFailure(code: "CONFLICT", message: message, status: 409)
            )
        case .upToDate, .syncing:
            break
        }
        return state
    }

    private func githubState(_ item: GitHubSyncItem, title: String) -> GitHubSkillSyncAssetState {
        switch item.outcome {
        case "updated":
            return .updated(revisionID: item.revisionID ?? "", at: session.runtime.now())
        case "upToDate":
            return .upToDate(session.runtime.now())
        case "conflict":
            return .conflict("服务端 Head 已变化，本次未覆盖，请稍后重试。")
        case "canceled":
            return .failed("已取消")
        default:
            return .failed(githubFailureMessage(item, title: title))
        }
    }

    private func githubFailureMessage(_ item: GitHubSyncItem, title: String) -> String {
        switch item.failureCode {
        case "github-404":
            if hasGitHubToken {
                return "GitHub 返回 404：仓库或目录不存在，或这是私有仓库（可在「设置 → 更新与诊断」配置只读 GitHub Token）"
            }
            return "GitHub 返回 404（若是私有仓库，请在「设置 → 更新与诊断」配置只读 GitHub Token）"
        case "github-401":
            return "GitHub 鉴权失败，请检查 Token 是否过期或具有 Contents: Read-only 权限"
        case "github-403-rate":
            return "GitHub API 请求达到速率限制（403），可在「设置 → 更新与诊断」配置只读 GitHub Token 提高配额，或稍后重试"
        default:
            if let message = item.message, message.contains("\n") {
                return "上游内容校验未通过：\(message.replacingOccurrences(of: "\n", with: "；"))"
            }
            if let message = item.message, !message.isEmpty { return message }
            return "\(title) GitHub 同步失败。"
        }
    }

    /// True when the fetched GitHub draft produces the exact same files and description as the server's Head.
    static func matches(draft: SkillPackageDraft, existing: SkillContent) -> Bool {
        GitHubSkillComparison.matches(draft: draft, existing: existing)
    }

    private func isCurrent(epoch: UInt64, gen: Int, api: any HubAPI) -> Bool {
        !Task.isCancelled && session.sessionEpoch == epoch && generation == gen && session.api === api
    }

    private static func normalizedInterval(_ raw: Int) -> Int {
        GitHubSyncSchedule.normalizedInterval(raw)
    }
}

/// `HubAPI` is main-actor isolated. Content workflows take a sendable hub.
final class HubContentHub: ContentHub, @unchecked Sendable {
    private let api: any HubAPI
    init(_ api: any HubAPI) { self.api = api }
    func listAssets(_ query: AssetListQuery) async throws -> AssetPage { try await api.listAssets(query) }
    func asset(id: String) async throws -> Asset { try await api.asset(id: id) }
    func updateAsset(id: String, request: UpdateAssetRequest, idempotencyKey: String?) async throws -> Asset {
        try await api.updateAsset(id: id, request: request, idempotencyKey: idempotencyKey)
    }
    func createAsset(_ request: CreateAssetRequest, idempotencyKey: String?) async throws -> Asset {
        try await api.createAsset(request, idempotencyKey: idempotencyKey)
    }
    func listRevisions(assetId: String, query: PageQuery) async throws -> RevisionPage {
        try await api.listRevisions(assetId: assetId, query: query)
    }
    func revision(assetId: String, revisionId: String) async throws -> Revision {
        try await api.revision(assetId: assetId, revisionId: revisionId)
    }
    func createRevision(assetId: String, request: CreateRevisionRequest, idempotencyKey: String?) async throws -> Revision {
        try await api.createRevision(assetId: assetId, request: request, idempotencyKey: idempotencyKey)
    }
    func me() async throws -> Me { try await api.me() }
}

final class IsolatedPublish: @unchecked Sendable {
    var handler: (@MainActor (Asset, Revision) async -> Void)?
    func call(_ asset: Asset, _ revision: Revision) async {
        await handler?(asset, revision)
    }
}
