import AgentHubContract
import AgentHubCore
import CryptoKit
import Foundation

/// Loads one real asset and its Head revision. Drafts are local until an explicit save succeeds.
@MainActor
@Observable
public final class AssetEditorModel {
    public private(set) var assetID: String?
    public private(set) var asset: Asset?
    public private(set) var headRevision: Revision?
    public private(set) var baseRevisionID: String?
    public private(set) var phase: BrowserPhase = .idle
    public private(set) var failure: PresentedFailure?
    public private(set) var isSaving = false
    public private(set) var revisionSaved = false
    public private(set) var baseConflict = false
    public private(set) var savedRevision: Revision?

    public var title = ""
    public var slug = ""
    public var summary = ""
    public var tagsText = ""
    public var favorite = false
    public var body = ""
    /// Complete server content for advanced editors. `body` is applied to the known textual content shapes on save.
    public var content: JSONValue?

    private let session: SessionModel
    private let activity: ActivityModel?
    private var requestID = 0
    private var saveCount = 0
    private var originalTitle = ""
    private var originalSlug = ""
    private var originalSummary = ""
    private var originalTagsText = ""
    private var originalFavorite = false
    private var originalBody = ""
    private var originalContent: JSONValue?

    public init(session: SessionModel, activity: ActivityModel? = nil) {
        self.session = session
        self.activity = activity
    }

    public var presentsSuccess: Bool {
        phase == .ready && asset != nil && failure == nil
    }

    public var isDirty: Bool {
        title != originalTitle || slug != originalSlug || summary != originalSummary ||
            tagsText != originalTagsText || favorite != originalFavorite ||
            body != originalBody || content != originalContent
    }

    public var currentHeadRevisionID: String? {
        headRevision?.id.raw ?? asset?.headRevisionId?.raw
    }

    /// Changes selection synchronously and invalidates every older load or save response.
    public func select(assetID: String?) {
        let normalized = assetID?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard self.assetID != normalized else { return }
        requestID += 1
        self.assetID = normalized?.isEmpty == true ? nil : normalized
        asset = nil
        headRevision = nil
        baseRevisionID = nil
        savedRevision = nil
        revisionSaved = false
        baseConflict = false
        failure = nil
        phase = .idle
        clearDraft()
    }

    public func load(assetID: String) async {
        select(assetID: assetID)
        await fetch(preservingOnFailure: false)
    }

    public func load() async {
        await fetch(preservingOnFailure: false)
    }

    /// Keeps the last asset, Head and drafts when an existing selection cannot be refreshed.
    public func refresh() async {
        await fetch(preservingOnFailure: asset != nil)
    }

    @discardableResult
    public func saveMetadata() async -> Asset? {
        guard let assetID, let api = session.api else {
            failMutation(saveFailure(action: "asset.update"))
            return nil
        }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSlug = slug.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, PromptText.isSlug(trimmedSlug) else {
            let presented = PresentedFailure(
                code: "INVALID_REQUEST",
                message: "需要标题和合法 slug（小写字母、数字和短横线）。",
                status: nil
            )
            failMutation(presented, action: "asset.update", resourceID: assetID)
            return nil
        }

        requestID += 1
        let request = requestID
        let snapshot = DraftSnapshot(
            title: title,
            slug: slug,
            summary: summary,
            tagsText: tagsText,
            favorite: favorite,
            body: body,
            content: content
        )
        let description = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let tags = tagsText.split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
        beginSave()
        do {
            let updated = try await api.updateAsset(
                id: assetID,
                request: UpdateAssetRequest(
                    slug: trimmedSlug,
                    title: trimmedTitle,
                    description: description.isEmpty ? .null : .value(description),
                    tags: tags,
                    favorite: favorite
                ),
                idempotencyKey: SessionModel.idempotencyKey()
            )
            guard requestID == request, self.assetID == assetID else {
                endSave()
                return nil
            }
            asset = updated
            applyOriginalMetadata(updated)
            if snapshot.metadataEquals(self) {
                applyMetadataDraft(updated)
            }
            phase = .ready
            failure = nil
            endSave()
            activity?.record(
                action: "asset.update",
                summary: "资产元数据已保存。",
                resourceID: assetID,
                outcome: .succeeded
            )
            return updated
        } catch {
            guard requestID == request, self.assetID == assetID else {
                endSave()
                return nil
            }
            endSave()
            failMutation(HubFailureMap.present(error), action: "asset.update", resourceID: assetID)
            return nil
        }
    }

    /// Saves against the Head used by the editor. A conflict leaves body, content and base revision untouched.
    @discardableResult
    public func saveRevision() async -> Revision? {
        guard let assetID, let api = session.api else {
            failMutation(saveFailure(action: "revision.create"))
            return nil
        }
        guard let contentToSave = contentForSaving() else {
            let presented = PresentedFailure(
                code: "INVALID_REQUEST",
                message: "没有可保存的 Revision 内容；未知内容可在完整 content 中编辑。",
                status: nil
            )
            failMutation(presented, action: "revision.create", resourceID: assetID)
            return nil
        }
        if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           asset?.kind.raw == "prompt" || asset?.kind.raw == "command" || asset?.kind.raw == "rule"
        {
            let presented = PresentedFailure(code: "INVALID_REQUEST", message: "正文不能为空。", status: nil)
            failMutation(presented, action: "revision.create", resourceID: assetID)
            return nil
        }

        requestID += 1
        let request = requestID
        let base = baseRevisionID
        let bodySnapshot = body
        let contentSnapshot = content
        revisionSaved = false
        baseConflict = false
        savedRevision = nil
        beginSave()
        do {
            let revision = try await api.createRevision(
                assetId: assetID,
                request: CreateRevisionRequest(baseRevisionId: base, content: contentToSave),
                idempotencyKey: SessionModel.idempotencyKey()
            )
            guard requestID == request, self.assetID == assetID else {
                endSave()
                return nil
            }
            headRevision = revision
            baseRevisionID = revision.id.raw
            savedRevision = revision
            revisionSaved = true
            originalBody = bodySnapshot
            originalContent = contentToSave
            if body == bodySnapshot {
                body = Self.textBody(of: revision) ?? bodySnapshot
            }
            if content == contentSnapshot {
                content = contentToSave
            }
            failure = nil
            phase = .ready
            endSave()
            activity?.record(
                action: "revision.create",
                summary: "新 Revision 已保存。",
                resourceID: revision.id.raw,
                outcome: .succeeded
            )
            return revision
        } catch {
            guard requestID == request, self.assetID == assetID else {
                endSave()
                return nil
            }
            let presented = HubFailureMap.present(error)
            baseConflict = presented.status == 409
            endSave()
            failMutation(presented, action: "revision.create", resourceID: assetID)
            return nil
        }
    }

    private func fetch(preservingOnFailure: Bool) async {
        guard let assetID, !assetID.isEmpty else {
            failFetch(
                PresentedFailure(code: "INVALID_REQUEST", message: "先选择一个资产。", status: nil),
                preserving: preservingOnFailure
            )
            return
        }
        guard let api = session.api else {
            failFetch(
                PresentedFailure(code: "MISSING_CREDENTIAL", message: "未登录。", status: nil),
                preserving: preservingOnFailure
            )
            return
        }
        requestID += 1
        let request = requestID
        let preserveDirtyDraft = preservingOnFailure && isDirty
        phase = .loading
        failure = nil
        revisionSaved = false
        baseConflict = false
        do {
            let fetchedAsset = try await api.asset(id: assetID)
            guard fetchedAsset.id.raw == assetID else {
                throw HubClientError.decoding("asset response id does not match the request")
            }
            var fetchedHead: Revision?
            if let headID = fetchedAsset.headRevisionId?.raw {
                let revision = try await api.revision(assetId: assetID, revisionId: headID)
                guard revision.assetId.raw == assetID else {
                    throw HubClientError.decoding("revision response asset id does not match the request")
                }
                fetchedHead = revision
            }
            guard requestID == request, self.assetID == assetID else { return }
            asset = fetchedAsset
            headRevision = fetchedHead
            if !preserveDirtyDraft {
                applyMetadataDraft(fetchedAsset)
                applyOriginalMetadata(fetchedAsset)
                applyRevisionDraft(fetchedHead)
                baseRevisionID = fetchedHead?.id.raw
            }
            phase = .ready
            failure = nil
            activity?.record(
                action: "asset.load",
                summary: fetchedHead == nil ? "资产已读取；当前没有 Head。" : "资产与 Head 已读取。",
                resourceID: assetID,
                outcome: .succeeded
            )
        } catch {
            guard requestID == request, self.assetID == assetID else { return }
            failFetch(HubFailureMap.present(error), preserving: preservingOnFailure)
        }
    }

    private func contentForSaving() -> JSONValue? {
        guard case var .object(object)? = content else { return nil }
        switch asset?.kind.raw {
        case "prompt", "command", "rule":
            object["body"] = .string(body)
        case "skill":
            guard case var .array(files)? = object["files"],
                  let index = files.firstIndex(where: {
                      guard case let .object(file) = $0,
                            case let .string(path)? = file["relativePath"]
                      else { return false }
                      return path == "SKILL.md" || path.hasSuffix("/SKILL.md")
                  }),
                  case var .object(file) = files[index]
            else { return nil }
            file["text"] = .string(body)
            file["byteLength"] = .number(Double(body.utf8.count))
            let digest = SHA256.hash(data: Data(body.utf8)).map { String(format: "%02x", $0) }.joined()
            file["digest"] = .string(digest)
            files[index] = .object(file)
            object["files"] = .array(files)
        default:
            break
        }
        object["kind"] = asset.map { .string($0.kind.raw) }
        return .object(object)
    }

    private func applyMetadataDraft(_ asset: Asset) {
        title = asset.title
        slug = asset.slug
        summary = asset.description ?? ""
        tagsText = asset.tags.joined(separator: ", ")
        favorite = asset.favorite
    }

    private func applyOriginalMetadata(_ asset: Asset) {
        originalTitle = asset.title
        originalSlug = asset.slug
        originalSummary = asset.description ?? ""
        originalTagsText = asset.tags.joined(separator: ", ")
        originalFavorite = asset.favorite
    }

    private func applyRevisionDraft(_ revision: Revision?) {
        body = Self.textBody(of: revision) ?? ""
        content = revision.flatMap { Self.jsonContent(of: $0) }
        originalBody = body
        originalContent = content
    }

    private func clearDraft() {
        title = ""
        slug = ""
        summary = ""
        tagsText = ""
        favorite = false
        body = ""
        content = nil
        originalTitle = ""
        originalSlug = ""
        originalSummary = ""
        originalTagsText = ""
        originalFavorite = false
        originalBody = ""
        originalContent = nil
    }

    private func failFetch(_ presented: PresentedFailure, preserving: Bool) {
        failure = presented
        if preserving, asset != nil {
            phase = .ready
        } else {
            asset = nil
            headRevision = nil
            baseRevisionID = nil
            phase = .failed
        }
        activity?.record(
            action: "asset.load",
            summary: preserving ? "刷新失败，保留旧资产与草稿。" : "资产读取失败。",
            resourceID: assetID,
            outcome: .failed,
            failure: presented
        )
    }

    private func saveFailure(action: String) -> PresentedFailure {
        if session.api == nil {
            return PresentedFailure(code: "MISSING_CREDENTIAL", message: "未登录。", status: nil)
        }
        return PresentedFailure(code: "INVALID_REQUEST", message: "先读取一个资产。", status: nil)
    }

    private func failMutation(_ presented: PresentedFailure, action: String? = nil, resourceID: String? = nil) {
        failure = presented
        if let action {
            activity?.record(
                action: action,
                summary: presented.status == 409 ? "保存冲突，草稿与 base 均保留。" : "保存未确认，草稿保留。",
                resourceID: resourceID ?? assetID,
                outcome: .failed,
                failure: presented
            )
        }
    }

    private func beginSave() {
        saveCount += 1
        isSaving = true
        failure = nil
    }

    private func endSave() {
        saveCount = max(0, saveCount - 1)
        isSaving = saveCount > 0
    }

    private static func jsonContent(of revision: Revision) -> JSONValue? {
        guard let data = try? JSONEncoder().encode(revision.content) else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    private static func textBody(of revision: Revision?) -> String? {
        switch revision?.content {
        case let .prompt(content): return content.body
        case let .command(content): return content.body
        case let .rule(content): return content.body
        case let .skill(content):
            return content.files.first(where: {
                $0.relativePath == "SKILL.md" || $0.relativePath.hasSuffix("/SKILL.md")
            })?.text
        default: return nil
        }
    }

    private struct DraftSnapshot {
        var title: String
        var slug: String
        var summary: String
        var tagsText: String
        var favorite: Bool
        var body: String
        var content: JSONValue?

        @MainActor
        func metadataEquals(_ model: AssetEditorModel) -> Bool {
            title == model.title && slug == model.slug && summary == model.summary &&
                tagsText == model.tagsText && favorite == model.favorite
        }
    }
}
