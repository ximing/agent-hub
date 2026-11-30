import AgentHubCore
import Foundation
import Observation

/// Owns the temporary fetch directory. Cleanup is idempotent and also runs when
/// a superseded fetch returns after the view has left the source.
public final class ExternalSkillPreview: @unchecked Sendable {
    public let summary: ExternalSkillSummary
    public let externalPackage: ExternalSkillPackage
    public let package: SkillPackageDraft
    public let directory: URL
    public let upstreamVersion: String?
    public let locatorHints: [String: String]
    public let digest: String
    public let parsedFrontmatter: SkillFrontmatter
    public let diagnostics: [String]
    /// Reasons installation is refused. Notes such as a binary signature or the
    /// resolved directory stay in `diagnostics` and are not shown as failures.
    public let installBlockers: [String]
    public let canInstall: Bool
    private let lock = NSLock()
    private var cleanupAction: (@Sendable () -> Void)?

    public init(summary: ExternalSkillSummary, externalPackage: ExternalSkillPackage, directory: URL,
                upstreamVersion: String? = nil, locatorHints: [String: String] = [:],
                cleanup: @escaping @Sendable () -> Void = {}) {
        self.summary = summary
        self.externalPackage = externalPackage
        self.package = externalPackage.textDraft
        self.directory = directory
        self.upstreamVersion = upstreamVersion
        self.locatorHints = locatorHints
        self.digest = externalPackage.treeDigest
        let markdownText = externalPackage.file("SKILL.md")?.text
        let parsed = SkillFrontmatterParser.parse(markdownText ?? "")
        self.parsedFrontmatter = parsed

        var notes: [String] = []
        var blockers: [String] = []
        if externalPackage.files.isEmpty {
            blockers.append(SkillIntakeError.emptyPackage.errorDescription ?? "技能包里没有文件。")
        }
        if let markdownText {
            let binaryFiles = externalPackage.binaryFiles
            if !binaryFiles.isEmpty {
                let names = binaryFiles.map(\.relativePath).joined(separator: "、")
                notes.append("包含 \(binaryFiles.count) 个二进制文件（\(names)），不作为文本预览，安装时将原样保留并校验完整性。")
            }
            if externalPackage.files.contains(where: { $0.relativePath != "SKILL.md" && ($0.text?.contains("\r") == true) }) {
                notes.append("部分辅助文件含 CR 换行；源文件将原样保留。")
            }
            blockers += parsed.issues.map { String(describing: $0) }
            if let slug = parsed.name {
                if !PluginManifestValidator.validID(slug) {
                    blockers.append("name 必须是小写字母、数字和连字符组成的合法 slug。")
                } else {
                    notes.append("最终安装目录：\(slug)")
                }
            }
            if parsed.description?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                blockers.append(SkillIntakeError.emptyDescription.errorDescription ?? "SKILL.md 的 description 不能为空。")
            }
            self.canInstall = !externalPackage.files.isEmpty
                && externalPackage.files.count <= SkillPackageLimits.maxFiles
                && !markdownText.contains("\r")
                && externalPackage.files.allSatisfy({ !$0.relativePath.split(separator: "/").contains(".filebackend") })
                && parsed.issues.isEmpty
                && parsed.name.map(PluginManifestValidator.validID) == true
                && parsed.description?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        } else {
            blockers.append(SkillIntakeError.missingSkillMarkdown.errorDescription ?? "根上没有 SKILL.md。")
            self.canInstall = false
        }
        self.diagnostics = notes + blockers
        self.installBlockers = blockers
        cleanupAction = cleanup
    }

    public convenience init(summary: ExternalSkillSummary, package: SkillPackageDraft, directory: URL,
                            upstreamVersion: String? = nil, locatorHints: [String: String] = [:],
                            cleanup: @escaping @Sendable () -> Void = {}) {
        self.init(summary: summary, externalPackage: ExternalSkillPackage(draft: package), directory: directory,
                  upstreamVersion: upstreamVersion, locatorHints: locatorHints, cleanup: cleanup)
    }

    public func cleanup() {
        lock.lock(); let action = cleanupAction; cleanupAction = nil; lock.unlock(); action?()
    }
    deinit { cleanup() }
}

public struct ExternalSourceServices: Sendable {
    public var search: @Sendable (ExternalSkillSearchRequest) async throws -> ExternalSkillSearchResult
    public var fetch: @Sendable (ExternalSkillSummary) async throws -> ExternalSkillPreview
    public init(search: @escaping @Sendable (ExternalSkillSearchRequest) async throws -> ExternalSkillSearchResult,
                fetch: @escaping @Sendable (ExternalSkillSummary) async throws -> ExternalSkillPreview) {
        self.search = search; self.fetch = fetch
    }
    public init(pluginID: String, provider: @escaping @Sendable (String) async throws -> any SkillSourceProvider) {
        search = { request in
            try await Task.detached(priority: .userInitiated) {
                try await provider(pluginID).search(request)
            }.value
        }
        fetch = { summary in
            try await Task.detached(priority: .userInitiated) {
                let fetched = try await provider(pluginID).fetch(.init(externalId: summary.externalId, name: summary.name,
                    locatorHints: summary.locatorHints ?? [:]))
                do {
                    return try ExternalSkillPreview(summary: summary, externalPackage: fetched.readExternalPackage(), directory: fetched.skillDirectory,
                        upstreamVersion: fetched.upstreamVersion, locatorHints: fetched.locatorHints, cleanup: { try? fetched.cleanup() })
                } catch { try? fetched.cleanup(); throw error }
            }.value
        }
    }
}

@MainActor @Observable
public final class ExternalSourceBrowserModel {
    public let manifest: PluginManifest
    public var query = ""
    public var filters: [String: PluginValue] = [:]
    public private(set) var items: [ExternalSkillSummary] = []
    public private(set) var page = 0
    public private(set) var pageSize = 20
    public private(set) var total = 0
    public private(set) var hasMore = false
    public private(set) var isSearching = false
    public private(set) var isFetching = false
    public private(set) var preview: ExternalSkillPreview?
    public private(set) var selectedSummary: ExternalSkillSummary?
    public private(set) var failure: PresentedFailure?
    private let services: ExternalSourceServices
    private var searchGeneration = 0
    private var fetchGeneration = 0
    @ObservationIgnored private var activeSearchTask: Task<ExternalSkillSearchResult, Error>?
    @ObservationIgnored private var activeFetchTask: Task<ExternalSkillPreview, Error>?
    public typealias ActivityChange = @MainActor (String, BackgroundActivityItem?) -> Void
    private let activityChange: ActivityChange?
    private let activityNamespace = UUID().uuidString

    public var totalPages: Int {
        guard pageSize > 0 else { return max(page, 1) }
        if total > 0 { return max(1, (total + pageSize - 1) / pageSize) }
        return hasMore ? max(page + 1, 2) : max(page, 1)
    }
    public var hasPreviousPage: Bool { page > 1 }
    public var hasNextPage: Bool { hasMore }

    public init(manifest: PluginManifest, services: ExternalSourceServices, activityChange: ActivityChange? = nil) {
        self.manifest = manifest; self.services = services; self.activityChange = activityChange
        for filter in manifest.filters { filters[filter.key] = filter.defaultValue }
    }

    public func search(nextPage: Bool = false) async {
        guard !nextPage || (hasMore && !isSearching) else { return }
        activeSearchTask?.cancel()
        searchGeneration += 1; let generation = searchGeneration
        let request = ExternalSkillSearchRequest(query: query, filters: filters, page: nextPage ? page + 1 : 1, pageSize: pageSize)
        isSearching = true; failure = nil
        publishSearchActivity()
        defer {
            if generation == searchGeneration {
                isSearching = false
                activeSearchTask = nil
                activityChange?(activityNamespace + "-search", nil)
            }
        }
        if !nextPage { items = []; page = 0; total = 0; hasMore = false }
        let searchService = services.search
        let task = Task.detached(priority: .userInitiated) { try await searchService(request) }
        activeSearchTask = task
        do {
            let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            guard generation == searchGeneration, !Task.isCancelled else { return }
            var seen = Set(items.map(\.id))
            items += result.items.filter { seen.insert($0.id).inserted }
            page = result.page; pageSize = result.pageSize; total = result.total; hasMore = result.hasMore
        } catch {
            if generation == searchGeneration { failure = HubFailureMap.isCancellation(error) ? nil : externalFailure(error) }
        }
    }

    public func goToPage(_ targetPage: Int) async {
        guard targetPage >= 1 else { return }
        activeSearchTask?.cancel()
        searchGeneration += 1; let generation = searchGeneration
        let request = ExternalSkillSearchRequest(query: query, filters: filters, page: targetPage, pageSize: pageSize)
        isSearching = true; failure = nil
        publishSearchActivity()
        defer {
            if generation == searchGeneration {
                isSearching = false
                activeSearchTask = nil
                activityChange?(activityNamespace + "-search", nil)
            }
        }
        let searchService = services.search
        let task = Task.detached(priority: .userInitiated) { try await searchService(request) }
        activeSearchTask = task
        do {
            let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            guard generation == searchGeneration, !Task.isCancelled else { return }
            var seen = Set<String>()
            items = result.items.filter { seen.insert($0.id).inserted }
            page = result.page; pageSize = result.pageSize; total = result.total; hasMore = result.hasMore
        } catch {
            if generation == searchGeneration { failure = HubFailureMap.isCancellation(error) ? nil : externalFailure(error) }
        }
    }

    public func nextPage() async {
        guard hasNextPage else { return }
        await goToPage(page + 1)
    }

    public func previousPage() async {
        guard hasPreviousPage else { return }
        await goToPage(page - 1)
    }

    public func cancelSearch() {
        searchGeneration += 1
        activeSearchTask?.cancel()
        activeSearchTask = nil
        isSearching = false
        activityChange?(activityNamespace + "-search", nil)
    }

    public func select(_ summary: ExternalSkillSummary) async {
        selectedSummary = summary
        activeFetchTask?.cancel()
        fetchGeneration += 1; let generation = fetchGeneration
        preview?.cleanup(); preview = nil; isFetching = true; failure = nil
        publishFetchActivity(for: summary)
        defer {
            if generation == fetchGeneration {
                isFetching = false
                activeFetchTask = nil
                activityChange?(activityNamespace + "-fetch", nil)
            }
        }
        let fetchService = services.fetch
        let task = Task.detached(priority: .userInitiated) { try await fetchService(summary) }
        activeFetchTask = task
        do {
            let fetched = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            guard generation == fetchGeneration, !Task.isCancelled else { fetched.cleanup(); return }
            preview = fetched
        } catch {
            if generation == fetchGeneration { failure = HubFailureMap.isCancellation(error) ? nil : externalFailure(error) }
        }
    }

    public func cancelFetch() {
        fetchGeneration += 1
        activeFetchTask?.cancel()
        activeFetchTask = nil
        isFetching = false
        activityChange?(activityNamespace + "-fetch", nil)
    }

    private func publishSearchActivity() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        activityChange?(activityNamespace + "-search", .init(
            id: activityNamespace + "-search",
            title: manifest.displayName,
            detail: trimmed.isEmpty ? "正在搜索 Skill" : "正在搜索“\(trimmed)”",
            stage: .checking
        ))
    }

    private func publishFetchActivity(for summary: ExternalSkillSummary) {
        activityChange?(activityNamespace + "-fetch", .init(
            id: activityNamespace + "-fetch",
            title: summary.title,
            detail: "正在从 \(manifest.displayName) 获取并校验 Skill",
            stage: .validating
        ))
    }

    public func close() {
        searchGeneration += 1; fetchGeneration += 1
        activeSearchTask?.cancel(); activeSearchTask = nil
        activeFetchTask = nil
        preview?.cleanup(); preview = nil; isFetching = false; isSearching = false
        activityChange?(activityNamespace + "-search", nil)
        activityChange?(activityNamespace + "-fetch", nil)
    }
}
