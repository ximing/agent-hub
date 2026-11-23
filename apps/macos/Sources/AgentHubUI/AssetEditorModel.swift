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
    /// Non-nil while creating a new typed asset, including the partial state after Asset creation.
    public private(set) var draftKind: AssetKind?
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
    /// GitHub skill root pasted into the skill editor. Import does not run until the button is used.
    public var githubSkillURL = ""
    public var selectedSkillPath = "SKILL.md"
    public private(set) var skillIntakeMessage: String?
    @ObservationIgnored
    public var skillImporter: any SkillPackageImporting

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
    private var defaultSkillBody: String?
    private var skillDraft: SkillPackageDraft?

    public init(
        session: SessionModel,
        activity: ActivityModel? = nil,
        skillImporter: (any SkillPackageImporting)? = nil
    ) {
        self.session = session
        self.activity = activity
        self.skillImporter = skillImporter ?? LiveSkillPackageImporter()
    }

    /// Files currently in the skill draft. `body` is the root `SKILL.md` text.
    public var skillFiles: [SkillPackageFile] { skillFilesSnapshot() }

    public var skillFrontmatter: SkillFrontmatter {
        guard let text = skillFilesSnapshot().first(where: { $0.relativePath == "SKILL.md" })?.text else {
            return SkillFrontmatter(
                name: nil,
                description: nil,
                disableModelInvocation: nil,
                body: "",
                issues: [SkillIntakeError.missingSkillMarkdown.errorDescription ?? "缺少 SKILL.md"]
            )
        }
        return SkillPackageEditing.frontmatter(text)
    }

    /// Preview issues. Save is refused while this list is non-empty.
    public var skillIssues: [String] {
        SkillPackageEditing.issues(
            files: skillFilesSnapshot(),
            slug: slug.trimmingCharacters(in: .whitespacesAndNewlines)
        )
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
        draftKind = nil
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

    /// Starts a local draft with the complete request shape required by the selected kind.
    /// No Prompt conversion or server mutation happens until `createAssetAndRevision` is called.
    public func beginNewDraft(kind: AssetKind) {
        requestID += 1
        assetID = nil
        asset = nil
        draftKind = kind
        headRevision = nil
        baseRevisionID = nil
        savedRevision = nil
        revisionSaved = false
        baseConflict = false
        failure = nil
        phase = .ready
        clearDraft()
        tagsText = kind.rawValue

        switch kind {
        case .prompt:
            content = .object([
                "kind": .string("prompt"),
                "description": .null,
                "body": .string(""),
                "variables": .array([]),
            ])
        case .command:
            content = .object([
                "kind": .string("command"),
                "callName": .string("new-command"),
                "description": .null,
                "argumentHint": .null,
                "body": .string(""),
                "parameters": .array([]),
                "invocation": .string("userOnly"),
                "disableModelInvocation": .bool(true),
                "nativeEntry": .object([
                    "claudeCommand": .bool(true),
                    "grokCommand": .bool(false),
                    "codexPreset": .bool(false),
                ]),
                "codexPreset": .null,
            ])
        case .skill:
            let draft = SkillPackageEditor.manualDraft(slug: "new-skill", description: "Agent Hub Skill")
            defaultSkillBody = draft.file("SKILL.md")?.text
            selectedSkillPath = "SKILL.md"
            skillIntakeMessage = nil
            adoptDraft(draft)
        case .rule:
            body = "Prefer small, reviewable changes.\n"
            content = .object([
                "kind": .string("rule"),
                "body": .string(body),
                "pathPatterns": .array([.string("**/*")]),
                "matchBase": .string("project"),
                "triggerEvents": .array([.string("read"), .string("write")]),
                "scope": .string("project"),
                "targets": .array([
                    .object([
                        "product": .string("claude"),
                        "nativeEntry": .string("paths"),
                    ]),
                ]),
                "perTargetOptions": .array([]),
            ])
        }
    }

    /// Creates the Asset once, then appends its first Revision. If only the Asset succeeds,
    /// the same typed draft remains dirty and a retry calls only `createRevision`.
    @discardableResult
    public func createAssetAndRevision() async -> Revision? {
        guard let kind = draftKind, let api = session.api else {
            failMutation(saveFailure(action: "asset.create"))
            return nil
        }
        synchronizeNewDraftMetadata()
        if draftKind == .skill, !skillIssues.isEmpty {
            failMutation(
                PresentedFailure(
                    code: "INVALID_REQUEST",
                    message: skillIssues.joined(separator: "\n"),
                    status: nil
                ),
                action: "asset.create",
                resourceID: assetID
            )
            return nil
        }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSlug = slug.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, PromptText.isSlug(trimmedSlug),
              !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              content != nil
        else {
            failMutation(
                PresentedFailure(
                    code: "INVALID_REQUEST",
                    message: "需要标题、合法 slug（小写字母、数字和短横线）和非空正文。",
                    status: nil
                ),
                action: "asset.create",
                resourceID: assetID
            )
            return nil
        }

        if assetID == nil {
            requestID += 1
            let request = requestID
            let description = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            let tags = tagsText.split(separator: ",").map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }.filter { !$0.isEmpty }
            beginSave()
            do {
                let created = try await api.createAsset(
                    CreateAssetRequest(
                        kind: kind.rawValue,
                        slug: trimmedSlug,
                        title: trimmedTitle,
                        description: description.isEmpty ? nil : description,
                        tags: tags,
                        favorite: favorite,
                        source: nil
                    ),
                    idempotencyKey: SessionModel.idempotencyKey()
                )
                guard requestID == request, draftKind == kind, assetID == nil else {
                    endSave()
                    return nil
                }
                assetID = created.id.raw
                asset = created
                baseRevisionID = created.headRevisionId?.raw
                applyOriginalMetadata(created)
                phase = .ready
                failure = nil
                endSave()
                activity?.record(
                    action: "asset.create",
                    summary: "\(kind.rawValue) Asset 已创建，等待首个 Revision。",
                    resourceID: created.id.raw,
                    outcome: .succeeded
                )
            } catch {
                guard requestID == request, draftKind == kind, assetID == nil else {
                    endSave()
                    return nil
                }
                endSave()
                failMutation(HubFailureMap.present(error), action: "asset.create")
                return nil
            }
        }

        guard asset?.kind.raw == kind.rawValue else {
            failMutation(
                PresentedFailure(
                    code: "INVALID_REQUEST",
                    message: "服务端返回的 Asset 类型与新建草稿不一致；未发送 Revision。",
                    status: nil
                ),
                action: "revision.create",
                resourceID: assetID
            )
            return nil
        }
        guard let revision = await saveRevision() else { return nil }
        await reloadCreatedAssetHead(fallback: revision)
        return savedRevision ?? revision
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
        if editingSkill {
            projectSkillContent()
            if !skillIssues.isEmpty {
                failMutation(
                    PresentedFailure(
                        code: "INVALID_REQUEST",
                        message: skillIssues.joined(separator: "\n"),
                        status: nil
                    ),
                    action: "revision.create",
                    resourceID: assetID
                )
                return nil
            }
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

    private func reloadCreatedAssetHead(fallback revision: Revision) async {
        guard let assetID, let api = session.api else { return }
        requestID += 1
        let request = requestID
        do {
            let fetchedAsset = try await api.asset(id: assetID)
            guard fetchedAsset.id.raw == assetID,
                  let headID = fetchedAsset.headRevisionId?.raw
            else {
                throw HubClientError.decoding("created asset response has no Head revision")
            }
            let fetchedHead = try await api.revision(assetId: assetID, revisionId: headID)
            guard fetchedHead.assetId.raw == assetID else {
                throw HubClientError.decoding("revision response asset id does not match the request")
            }
            guard requestID == request, self.assetID == assetID else { return }
            asset = fetchedAsset
            headRevision = fetchedHead
            baseRevisionID = fetchedHead.id.raw
            savedRevision = fetchedHead
            revisionSaved = true
            applyMetadataDraft(fetchedAsset)
            applyOriginalMetadata(fetchedAsset)
            applyRevisionDraft(fetchedHead)
            phase = .ready
            failure = nil
        } catch {
            guard requestID == request, self.assetID == assetID else { return }
            // The Revision mutation already succeeded. Keep that fact and the returned
            // Revision even when the confirmation reads fail; never repeat either mutation.
            headRevision = revision
            baseRevisionID = revision.id.raw
            savedRevision = revision
            revisionSaved = true
            phase = .ready
            failure = HubFailureMap.present(error)
        }
    }

    private func synchronizeNewDraftMetadata() {
        guard let kind = draftKind, case var .object(object)? = content else { return }
        let description = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .prompt:
            object["description"] = description.isEmpty ? .null : .string(description)
        case .command:
            object["callName"] = .string(slug.trimmingCharacters(in: .whitespacesAndNewlines))
            object["description"] = description.isEmpty ? .null : .string(description)
        case .skill:
            applySkillTemplateIfUntouched()
            let files = skillFilesSnapshot()
            object["description"] = .string(skillContentDescription(for: files))
            object["files"] = .array(files.map(Self.skillFileValue))
            if object["requiredSemantics"] == nil {
                object["requiredSemantics"] = Self.defaultSkillSemantics
            }
            if object["optionalExtensions"] == nil {
                object["optionalExtensions"] = .array([])
            }
        case .rule:
            break
        }
        content = .object(object)
    }

    private func contentForSaving() -> JSONValue? {
        if editingSkill {
            let files = skillFilesSnapshot()
            guard files.contains(where: { $0.relativePath == "SKILL.md" }) else { return nil }
            return skillJSON(files: files, description: skillContentDescription(for: files))
        }
        guard case var .object(object)? = content else { return nil }
        switch asset?.kind.raw {
        case "prompt", "command", "rule":
            object["body"] = .string(body)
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
        if let revision, case let .skill(skill) = revision.content {
            let files = skill.files.map {
                SkillPackageFile(
                    relativePath: $0.relativePath,
                    text: $0.text ?? "",
                    mediaType: $0.mediaType,
                    executable: $0.executable
                )
            }
            skillDraft = SkillPackageDraft(
                suggestedSlug: asset?.slug ?? slug,
                description: skill.description,
                files: files
            )
            body = files.first { $0.relativePath == "SKILL.md" }?.text ?? ""
            defaultSkillBody = nil
            if skillDraft?.file(selectedSkillPath) == nil {
                selectedSkillPath = "SKILL.md"
            }
        } else {
            skillDraft = nil
            defaultSkillBody = nil
            body = Self.textBody(of: revision) ?? ""
        }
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
        defaultSkillBody = nil
        skillDraft = nil
        selectedSkillPath = "SKILL.md"
        skillIntakeMessage = nil
        githubSkillURL = ""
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

    private static func utf8Digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Rewrites the untouched manual template when slug, title, or summary changes.
    public func refreshSkillTemplateFromMetadata() {
        guard editingSkill else { return }
        applySkillTemplateIfUntouched()
    }

    public func noteSkillIntake(_ message: String) {
        skillIntakeMessage = message
    }

    /// Reads a chosen skill root. The caller must already hold the security scope.
    public func importLocalSkillDirectory(url: URL) {
        skillIntakeMessage = nil
        do {
            adoptImported(try skillImporter.readLocalDirectory(url: url))
        } catch {
            skillIntakeMessage = SkillPackageEditing.intakeMessage(error)
        }
    }

    public func importGitHubSkill() async {
        skillIntakeMessage = nil
        do {
            adoptImported(try await skillImporter.importGitHub(urlString: githubSkillURL))
        } catch {
            skillIntakeMessage = SkillPackageEditing.intakeMessage(error)
        }
    }

    public func addSkillFile(relativePath: String, text: String, executable: Bool) {
        mutateSkillDraft(select: relativePath) { draft in
            try SkillPackageEditing.add(draft, relativePath: relativePath, text: text, executable: executable)
        }
    }

    public func removeSkillFile(relativePath: String) {
        mutateSkillDraft { draft in
            try SkillPackageEditing.remove(draft, relativePath: relativePath)
        }
    }

    public func replaceSkillFile(relativePath: String, text: String) {
        mutateSkillDraft { draft in
            try SkillPackageEditing.replace(draft, relativePath: relativePath, text: text)
        }
    }

    public func setSkillExecutable(relativePath: String, executable: Bool) {
        mutateSkillDraft { draft in
            try SkillPackageEditing.setExecutable(draft, relativePath: relativePath, executable: executable)
        }
    }

    private var editingSkill: Bool {
        draftKind == .skill || asset?.kind.raw == "skill"
    }

    private func resolvedSkillDescription() -> String {
        let summaryText = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !summaryText.isEmpty { return summaryText }
        let titleText = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !titleText.isEmpty { return titleText }
        return "Agent Hub Skill"
    }

    private func applySkillTemplateIfUntouched() {
        guard let template = defaultSkillBody, body == template else { return }
        let description = resolvedSkillDescription()
        let trimmedSlug = slug.trimmingCharacters(in: .whitespacesAndNewlines)
        let slugForTemplate = PromptText.isSlug(trimmedSlug) ? trimmedSlug : "new-skill"
        let generated = SkillPackageEditor.manualTemplate(slug: slugForTemplate, description: description)
        let base = draftIncludingBody() ?? SkillPackageEditor.manualDraft(slug: slugForTemplate, description: description)
        guard let replaced = try? SkillPackageEditing.replace(base, relativePath: "SKILL.md", text: generated) else { return }
        var updated = replaced
        updated.description = description
        updated.suggestedSlug = slugForTemplate
        defaultSkillBody = generated
        adoptDraft(updated)
    }

    private func adoptImported(_ draft: SkillPackageDraft) {
        defaultSkillBody = nil
        adoptDraft(draft, select: "SKILL.md")
        let trimmedSlug = slug.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedSlug.isEmpty {
            let suggested = draft.suggestedSlug.trimmingCharacters(in: .whitespacesAndNewlines)
            if !suggested.isEmpty { slug = suggested }
        }
        if summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let suggested = draft.description.trimmingCharacters(in: .whitespacesAndNewlines)
            if !suggested.isEmpty { summary = suggested }
        }
        skillIntakeMessage = nil
    }

    private func adoptDraft(_ draft: SkillPackageDraft, select path: String? = nil) {
        skillDraft = draft
        if let skill = draft.file("SKILL.md") {
            body = skill.text
        }
        if let path {
            selectedSkillPath = path
        } else if draft.file(selectedSkillPath) == nil {
            selectedSkillPath = "SKILL.md"
        }
        projectSkillContent()
    }

    private func mutateSkillDraft(
        select path: String? = nil,
        _ mutate: (SkillPackageDraft) throws -> SkillPackageDraft
    ) {
        guard let draft = draftIncludingBody() else { return }
        do {
            let updated = try mutate(draft)
            if let current = updated.file("SKILL.md")?.text, current != body {
                defaultSkillBody = nil
            }
            adoptDraft(updated, select: path)
            skillIntakeMessage = nil
        } catch {
            skillIntakeMessage = SkillPackageEditing.intakeMessage(error)
        }
    }

    private func projectSkillContent() {
        let files = skillFilesSnapshot()
        content = skillJSON(files: files, description: skillContentDescription(for: files))
    }

    private func skillContentDescription(for files: [SkillPackageFile]) -> String {
        let markdown = files.first { $0.relativePath == "SKILL.md" }?.text ?? ""
        let parsed = SkillPackageEditing.frontmatter(markdown)
        if let description = parsed.description,
           !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return description
        }
        return resolvedSkillDescription()
    }

    private func skillJSON(files: [SkillPackageFile], description: String) -> JSONValue {
        var object: [String: JSONValue]
        if case let .object(current)? = content {
            object = current
        } else {
            object = [:]
        }
        object["kind"] = .string("skill")
        object["description"] = .string(description)
        if object["requiredSemantics"] == nil {
            object["requiredSemantics"] = Self.defaultSkillSemantics
        }
        if object["optionalExtensions"] == nil {
            object["optionalExtensions"] = .array([])
        }
        object["files"] = .array(files.map(Self.skillFileValue))
        return .object(object)
    }

    private func skillFilesSnapshot() -> [SkillPackageFile] {
        if var draft = skillDraft {
            if let index = draft.files.firstIndex(where: { $0.relativePath == "SKILL.md" }) {
                draft.files[index].text = body
            }
            return draft.files
        }
        var files = skillFilesFromContent()
        if let index = files.firstIndex(where: { $0.relativePath == "SKILL.md" }) {
            files[index].text = body
        }
        return files
    }

    private func draftIncludingBody() -> SkillPackageDraft? {
        if var draft = skillDraft {
            if let index = draft.files.firstIndex(where: { $0.relativePath == "SKILL.md" }) {
                draft.files[index].text = body
            }
            return draft
        }
        let files = skillFilesSnapshot()
        guard !files.isEmpty else { return nil }
        return SkillPackageDraft(
            suggestedSlug: slug,
            description: resolvedSkillDescription(),
            files: files
        )
    }

    private func skillFilesFromContent() -> [SkillPackageFile] {
        guard case let .object(object)? = content,
              case let .array(files)? = object["files"]
        else { return [] }
        return files.compactMap { value in
            guard case let .object(file) = value,
                  case let .string(path)? = file["relativePath"],
                  case let .string(mediaType)? = file["mediaType"],
                  case let .bool(executable)? = file["executable"]
            else { return nil }
            let text: String
            if case let .string(value)? = file["text"] {
                text = value
            } else {
                text = ""
            }
            return SkillPackageFile(
                relativePath: path,
                text: text,
                mediaType: mediaType,
                executable: executable
            )
        }
    }

    private static let defaultSkillSemantics: JSONValue = .object([
        "invocation": .string("userOnly"),
        "toolAuthorization": .bool(false),
        "subAgent": .bool(false),
        "dynamicPreprocess": .bool(false),
    ])

    private static func skillFileValue(_ file: SkillPackageFile) -> JSONValue {
        .object([
            "relativePath": .string(file.relativePath),
            "byteLength": .number(Double(file.byteLength)),
            "digest": .string(utf8Digest(file.text)),
            "mediaType": .string(file.mediaType),
            "executable": .bool(file.executable),
            "text": .string(file.text),
        ])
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
