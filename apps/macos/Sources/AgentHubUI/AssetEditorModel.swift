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
    /// A canceled refresh may retain ready data; consumers requiring a fresh response check this separately.
    public private(set) var lastLoadSucceeded = false

    public var title = "" { didSet { noteTextEdit(oldValue, title) } }
    public var slug = "" { didSet { noteTextEdit(oldValue, slug) } }
    public var summary = "" { didSet { noteTextEdit(oldValue, summary) } }
    public var tagsText = "" { didSet { noteTextEdit(oldValue, tagsText) } }
    public var favorite = false { didSet { if oldValue != favorite { noteDraftEdit() } } }
    public var body = "" { didSet { noteTextEdit(oldValue, body) } }
    /// Complete server content for advanced editors. `body` is applied to the known textual content shapes on save.
    public var content: JSONValue? {
        didSet { if DraftInputBytes.content(oldValue) != DraftInputBytes.content(content) { noteDraftEdit() } }
    }
    /// GitHub skill root pasted into the skill editor. Import does not run until the button is used.
    public var githubSkillURL = ""
    /// Canonical GitHub upstream URL captured from the latest successful GitHub import in this draft.
    public private(set) var importedGitHubSourceURL: String?
    /// Called after a Skill revision is stored on the server, including when the editor selection has since moved on.
    public var onRevisionSaved: (@MainActor (Asset, Revision) async -> Void)?
    public var selectedSkillPath = "SKILL.md"
    public private(set) var skillIntakeMessage: String?
    @ObservationIgnored
    public var skillImporter: any SkillPackageImporting

    private let session: SessionModel
    private let activity: ActivityModel?
    private var requestID = 0
    private let reads = ReadTaskSlot()
    private let intakeReads = ReadTaskSlot()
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
    private var originalSkillFiles: [SkillPackageFile] = []
    private var originalDefaultSkillBody: String?
    private var draftSessionID = UUID()
    private var draftVersion: UInt64 = 0
    private var projectsDraft = false

    public init(
        session: SessionModel,
        activity: ActivityModel? = nil,
        skillImporter: (any SkillPackageImporting)? = nil
    ) {
        self.session = session
        self.activity = activity
        self.skillImporter = skillImporter ?? LiveSkillPackageImporter()
    }

    /// Copy/use reads share authentication and event reporting, never this editing session's drafts or selection.
    func makeReadModel() -> AssetEditorModel {
        AssetEditorModel(session: session, activity: activity)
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
        metadataIsDirty || revisionIsDirty
    }

    private var metadataIsDirty: Bool {
        DraftInputBytes.text(title) != DraftInputBytes.text(originalTitle) ||
            DraftInputBytes.text(slug) != DraftInputBytes.text(originalSlug) ||
            DraftInputBytes.text(summary) != DraftInputBytes.text(originalSummary) ||
            DraftInputBytes.text(tagsText) != DraftInputBytes.text(originalTagsText) || favorite != originalFavorite
    }

    private var revisionIsDirty: Bool {
        DraftInputBytes.text(body) != DraftInputBytes.text(originalBody) ||
            DraftInputBytes.content(content) != DraftInputBytes.content(originalContent) ||
            DraftInputBytes.files(skillFilesSnapshot()) != DraftInputBytes.files(originalSkillFiles)
    }

    public func captureTransitionDraft() -> AssetEditorTransitionSnapshot {
        var bytes = Data()
        for value in [assetID ?? "", baseRevisionID ?? "", asset?.kind.raw ?? "", draftKind?.rawValue ?? "",
                      title, slug, summary, tagsText, body] {
            DraftInputBytes.append(value, to: &bytes)
        }
        bytes.append(favorite ? 1 : 0)
        bytes.append(DraftInputBytes.content(content))
        bytes.append(DraftInputBytes.files(skillFilesSnapshot()))
        return AssetEditorTransitionSnapshot(sessionID: draftSessionID, version: draftVersion, inputBytes: bytes)
    }

    /// Server projections may normalize a saved input. Only user edits advance
    /// the version; creating an Asset does not replace the local draft session.
    public func isCurrentTransitionDraft(_ snapshot: AssetEditorTransitionSnapshot) -> Bool {
        snapshot.sessionID == draftSessionID && snapshot.version == draftVersion
    }

    @discardableResult
    public func discardTransitionDraft(_ snapshot: AssetEditorTransitionSnapshot) -> Bool {
        guard !isSaving, isCurrentTransitionDraft(snapshot) else { return false }
        cancelReads()
        requestID += 1
        projectDraft {
            title = originalTitle
            slug = originalSlug
            summary = originalSummary
            tagsText = originalTagsText
            favorite = originalFavorite
            body = originalBody
            content = originalContent
            skillDraft = originalSkillFiles.isEmpty ? nil : SkillPackageDraft(
                suggestedSlug: originalSlug, description: originalSummary, files: originalSkillFiles
            )
            defaultSkillBody = originalDefaultSkillBody
        }
        draftVersion &+= 1
        failure = nil
        baseConflict = false
        return true
    }

    /// Explicit full-save proof. A returned Asset or ready phase alone is not
    /// success. Writes are sequential and never retried or rolled back here.
    public func saveForTransition(snapshot: AssetEditorTransitionSnapshot) async -> Bool {
        guard !isSaving, captureTransitionDraft() == snapshot, !Task.isCancelled else { return false }
        let createsRevision = draftKind != nil && !revisionSaved
        if createsRevision {
            guard await createAssetAndRevision() != nil,
                  isCurrentTransitionDraft(snapshot), failure == nil, !Task.isCancelled else { return false }
        }
        guard isCurrentTransitionDraft(snapshot), !Task.isCancelled else { return false }
        if metadataIsDirty {
            guard await saveMetadata() != nil,
                  isCurrentTransitionDraft(snapshot), !Task.isCancelled else { return false }
        }
        if revisionIsDirty, !createsRevision {
            guard await saveRevision() != nil,
                  isCurrentTransitionDraft(snapshot), !Task.isCancelled else { return false }
        }
        return isCurrentTransitionDraft(snapshot) && failure == nil && !isDirty && !Task.isCancelled
    }

    private func noteTextEdit(_ old: String, _ new: String) {
        if DraftInputBytes.text(old) != DraftInputBytes.text(new) { noteDraftEdit() }
    }

    private func noteDraftEdit() { if !projectsDraft { draftVersion &+= 1 } }

    private func projectDraft(_ action: () -> Void) {
        let previous = projectsDraft
        projectsDraft = true
        defer { projectsDraft = previous }
        action()
    }

    public var currentHeadRevisionID: String? {
        headRevision?.id.raw ?? asset?.headRevisionId?.raw
    }

    /// Copies a historical revision into the editor. The save base stays the current head.
    public func seedDraft(from revision: Revision, asset: Asset) -> String? {
        if isDirty {
            return "当前草稿未保存。先保存或放弃后再从历史版本新建草稿。"
        }
        guard revision.assetId.raw == asset.id.raw else {
            return "该版本不属于当前资产。"
        }
        cancelReads()
        requestID += 1
        assetID = asset.id.raw
        draftKind = nil
        self.asset = asset
        headRevision = revision.id.raw == asset.headRevisionId?.raw ? revision : nil
        baseRevisionID = asset.headRevisionId?.raw
        savedRevision = nil
        revisionSaved = false
        baseConflict = false
        failure = nil
        phase = .ready
        projectDraft {
            applyMetadataDraft(asset)
            applyOriginalMetadata(asset)
            applyRevisionDraftProjection(revision)
            if revision.id.raw != asset.headRevisionId?.raw {
                originalBody = ""
                originalContent = nil
                originalSkillFiles = []
                if !isDirty { originalBody = " " }
            }
        }
        draftVersion &+= 1
        return nil
    }

    /// Changes selection synchronously and invalidates every older load or save response.
    public func select(assetID: String?) {
        let normalized = assetID?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard self.assetID != normalized || (normalized == nil && draftKind != nil) else { return }
        draftSessionID = UUID()
        cancelReads()
        requestID += 1
        lastLoadSucceeded = false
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
        draftSessionID = UUID()
        cancelReads()
        requestID += 1
        lastLoadSucceeded = false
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
        originalTitle = title
        originalSlug = slug
        originalSummary = summary
        originalTagsText = tagsText
        originalFavorite = favorite
        originalBody = body
        originalContent = content
        originalSkillFiles = skillFilesSnapshot()
        originalDefaultSkillBody = defaultSkillBody
        draftVersion = 0
    }

    /// Creates the Asset once, then appends its first Revision. If only the Asset succeeds,
    /// the same typed draft remains dirty and a retry calls only `createRevision`.
    @discardableResult
    public func createAssetAndRevision() async -> Revision? {
        let creationRequest = requestID
        guard let kind = draftKind, let api = session.api else {
            failMutation(saveFailure(action: "asset.create"))
            return nil
        }
        projectDraft { synchronizeNewDraftMetadata() }
        let creationSnapshot = captureTransitionDraft()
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

        beginSave()
        defer { endSave() }

        if assetID == nil {
            cancelReads()
            let request = requestID
            let description = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            let tags = tagsText.split(separator: ",").map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }.filter { !$0.isEmpty }
            beginSave()
            do {
                let upstreamSource: AssetSourceBody? = (kind == .skill ? importedGitHubSourceURL : nil).map {
                    AssetSourceBody(name: GitHubSkillUpstreamSource.sourceName, externalId: $0)
                }
                let created = try await api.createAsset(
                    CreateAssetRequest(
                        kind: kind.rawValue,
                        slug: trimmedSlug,
                        title: trimmedTitle,
                        description: description.isEmpty ? nil : description,
                        tags: tags,
                        favorite: favorite,
                        source: upstreamSource
                    ),
                    idempotencyKey: session.runtime.idempotencyKey()
                )
                activity?.record(
                    action: "asset.create",
                    summary: "\(kind.rawValue) Asset 已创建，等待首个 Revision。",
                    resourceID: created.id.raw,
                    outcome: .succeeded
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
            } catch {
                guard requestID == request, draftKind == kind, assetID == nil else {
                    endSave()
                    recordMutationFailure(HubFailureMap.present(error), action: "asset.create", resourceID: nil)
                    return nil
                }
                endSave()
                failMutation(HubFailureMap.present(error), action: "asset.create")
                return nil
            }
        }

        guard isCurrentTransitionDraft(creationSnapshot), !Task.isCancelled else { return nil }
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
        guard requestID == creationRequest, assetID == revision.assetId.raw else { return revision }
        guard isCurrentTransitionDraft(creationSnapshot) else { return revision }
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
        guard !isSaving else { return }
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

        cancelReads()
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
                idempotencyKey: session.runtime.idempotencyKey()
            )
            activity?.record(action: "asset.update", summary: "资产元数据已保存。", resourceID: assetID, outcome: .succeeded)
            guard requestID == request, self.assetID == assetID else {
                endSave()
                return updated
            }
            cancelReads()
            asset = updated
            applyOriginalMetadata(updated)
            if snapshot.metadataEquals(self) {
                applyMetadataDraft(updated)
            }
            phase = .ready
            failure = nil
            endSave()
            return updated
        } catch {
            guard requestID == request, self.assetID == assetID else {
                endSave()
                recordMutationFailure(HubFailureMap.present(error), action: "asset.update", resourceID: assetID)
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
            projectDraft { projectSkillContent() }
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

        cancelReads()
        let request = requestID
        let base = baseRevisionID
        let bodySnapshot = body
        let contentSnapshot = content
        let skillFilesSnapshot = skillFilesSnapshot()
        revisionSaved = false
        baseConflict = false
        savedRevision = nil
        beginSave()
        let assetAtSave = asset
        do {
            let revision = try await api.createRevision(
                assetId: assetID,
                request: CreateRevisionRequest(baseRevisionId: base, content: contentToSave),
                idempotencyKey: session.runtime.idempotencyKey()
            )
            if let assetAtSave, assetAtSave.id.raw == assetID, case .skill = revision.content {
                await onRevisionSaved?(assetAtSave, revision)
            }
            if editingSkill,
               let canonicalURL = importedGitHubSourceURL,
               asset?.source?.externalId != canonicalURL {
                if let updatedAsset = try? await api.updateAsset(
                    id: assetID,
                    request: UpdateAssetRequest(source: .value(AssetSourceBody(
                        name: GitHubSkillUpstreamSource.sourceName,
                        externalId: canonicalURL
                    ))),
                    idempotencyKey: session.runtime.idempotencyKey()
                ) {
                    asset = updatedAsset
                }
            }
            activity?.record(action: "revision.create", summary: "新 Revision 已保存。", resourceID: revision.id.raw, outcome: .succeeded)
            guard requestID == request, self.assetID == assetID else {
                endSave()
                return revision
            }
            cancelReads()
            headRevision = revision
            baseRevisionID = revision.id.raw
            savedRevision = revision
            revisionSaved = true
            originalBody = bodySnapshot
            originalContent = contentToSave
            originalSkillFiles = skillFilesSnapshot
            originalDefaultSkillBody = nil
            projectDraft {
                if DraftInputBytes.text(body) == DraftInputBytes.text(bodySnapshot) {
                    body = Self.textBody(of: revision) ?? bodySnapshot
                }
                if DraftInputBytes.content(content) == DraftInputBytes.content(contentSnapshot) {
                    content = contentToSave
                }
            }
            failure = nil
            phase = .ready
            endSave()
            return revision
        } catch {
            guard requestID == request, self.assetID == assetID else {
                endSave()
                recordMutationFailure(HubFailureMap.present(error), action: "revision.create", resourceID: assetID)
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
        cancelReads()
        lastLoadSucceeded = false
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
        let request = requestID
        let preserveDirtyDraft = preservingOnFailure && isDirty
        let inputAtReadStart = captureTransitionDraft()
        phase = .loading
        failure = nil
        let read = reads.start { try await Self.readHead(api: api, assetID: assetID) }
        defer {
            reads.finish(read.id)
            if reads.isCurrent(read.id), requestID == request, phase == .loading {
                phase = asset == nil ? .idle : .ready
            }
        }
        do {
            let (fetchedAsset, fetchedHead) = try await read.value { [weak self] in
                guard let self, self.requestID == request, self.reads.isCurrent(read.id) else { return }
                self.reads.cancel()
                if self.phase == .loading { self.phase = self.asset == nil ? .idle : .ready }
            }
            guard reads.isCurrent(read.id), requestID == request, self.assetID == assetID else { return }
            lastLoadSucceeded = true
            asset = fetchedAsset
            headRevision = fetchedHead
            if !preserveDirtyDraft, isCurrentTransitionDraft(inputAtReadStart) {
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
            guard reads.isCurrent(read.id), requestID == request, self.assetID == assetID else { return }
            guard let presented = HubFailureMap.presentRead(error) else { return }
            failFetch(presented, preserving: preservingOnFailure)
        }
    }

    /// Cancel only reads. Confirmed writes and draft/save accounting survive view cancellation.
    public func cancelReads() {
        if reads.isActive { lastLoadSucceeded = false }
        reads.cancel()
        intakeReads.cancel()
        if phase == .loading { phase = asset == nil ? .idle : .ready }
    }

    private static func readHead(api: any HubAPI, assetID: String) async throws -> (Asset, Revision?) {
        let asset = try await api.asset(id: assetID)
        try Task.checkCancellation()
        guard asset.id.raw == assetID else {
            throw HubClientError.decoding("asset response id does not match the request")
        }
        guard let headID = asset.headRevisionId?.raw else { return (asset, nil) }
        let revision = try await api.revision(assetId: assetID, revisionId: headID)
        try Task.checkCancellation()
        guard revision.assetId.raw == assetID, revision.id.raw == headID else {
            throw HubClientError.decoding("revision response does not match the requested Head")
        }
        return (asset, revision)
    }

    private func reloadCreatedAssetHead(fallback revision: Revision) async {
        guard let assetID, let api = session.api else { return }
        reads.cancel()
        let request = requestID
        let confirmationSnapshot = captureTransitionDraft()
        let preserveMetadataDraft = metadataIsDirty
        let read = reads.start { try await Self.readHead(api: api, assetID: assetID) }
        defer { reads.finish(read.id) }
        do {
            let (fetchedAsset, head) = try await read.value()
            guard let fetchedHead = head else {
                throw HubClientError.decoding("created asset response has no Head revision")
            }
            guard reads.isCurrent(read.id), requestID == request, self.assetID == assetID else { return }
            lastLoadSucceeded = true
            asset = fetchedAsset
            headRevision = fetchedHead
            baseRevisionID = fetchedHead.id.raw
            savedRevision = fetchedHead
            revisionSaved = true
            applyOriginalMetadata(fetchedAsset)
            if isCurrentTransitionDraft(confirmationSnapshot) {
                if !preserveMetadataDraft { applyMetadataDraft(fetchedAsset) }
                applyRevisionDraft(fetchedHead)
            }
            phase = .ready
            failure = nil
        } catch {
            guard reads.isCurrent(read.id), requestID == request, self.assetID == assetID else { return }
            // The Revision mutation already succeeded. Keep that fact and the returned
            // Revision even when the confirmation reads fail; never repeat either mutation.
            headRevision = revision
            baseRevisionID = revision.id.raw
            savedRevision = revision
            revisionSaved = true
            phase = .ready
            failure = HubFailureMap.presentRead(error)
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
            if object["requiredSemantics"] == nil || draftKind == .skill {
                object["requiredSemantics"] = inferredSkillSemantics(files: files)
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
        projectDraft {
            title = asset.title
            slug = asset.slug
            summary = asset.description ?? ""
            tagsText = asset.tags.joined(separator: ", ")
            favorite = asset.favorite
        }
    }

    private func applyOriginalMetadata(_ asset: Asset) {
        originalTitle = asset.title
        originalSlug = asset.slug
        originalSummary = asset.description ?? ""
        originalTagsText = asset.tags.joined(separator: ", ")
        originalFavorite = asset.favorite
    }

    private func applyRevisionDraft(_ revision: Revision?) {
        projectDraft { applyRevisionDraftProjection(revision) }
    }

    private func applyRevisionDraftProjection(_ revision: Revision?) {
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
        originalSkillFiles = skillFilesSnapshot()
        originalDefaultSkillBody = defaultSkillBody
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
        originalSkillFiles = []
        originalDefaultSkillBody = nil
        defaultSkillBody = nil
        skillDraft = nil
        selectedSkillPath = "SKILL.md"
        skillIntakeMessage = nil
        githubSkillURL = ""
        importedGitHubSourceURL = nil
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
            recordMutationFailure(presented, action: action, resourceID: resourceID ?? assetID)
        }
    }

    private func recordMutationFailure(_ presented: PresentedFailure, action: String, resourceID: String?) {
        activity?.record(
            action: action,
            summary: presented.status == 409 ? "保存冲突，草稿与 base 均保留。" : "保存未确认，草稿保留。",
            resourceID: resourceID,
            outcome: .failed,
            failure: presented
        )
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
        intakeReads.cancel()
        skillIntakeMessage = nil
        do {
            adoptImported(try skillImporter.readLocalDirectory(url: url))
        } catch {
            skillIntakeMessage = SkillPackageEditing.intakeMessage(error)
        }
    }

    public func importGitHubSkill() async {
        skillIntakeMessage = nil
        let url = githubSkillURL
        let request = requestID
        let importer = skillImporter
        let read = intakeReads.start { try await importer.importGitHub(urlString: url) }
        defer { intakeReads.finish(read.id) }
        do {
            let draft = try await read.value()
            guard intakeReads.isCurrent(read.id), requestID == request, githubSkillURL == url else { return }
            adoptImported(draft)
            if case let .success(canonical) = GitHubSkillUpstreamSource.canonicalURL(from: url) {
                importedGitHubSourceURL = canonical
            }
        } catch {
            guard intakeReads.isCurrent(read.id), requestID == request, githubSkillURL == url,
                  !HubFailureMap.isCancellation(error) else { return }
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
        guard let template = defaultSkillBody, DraftInputBytes.text(body) == DraftInputBytes.text(template) else { return }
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
        if object["requiredSemantics"] == nil || draftKind == .skill {
            object["requiredSemantics"] = inferredSkillSemantics(files: files)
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

    private func inferredSkillSemantics(files: [SkillPackageFile]) -> JSONValue {
        let markdown = files.first { $0.relativePath == "SKILL.md" }?.text ?? ""
        // Validation reports malformed native metadata before saving. Keeping an
        // invalid draft restrictive here never weakens an existing revision.
        return (try? SkillInvocationSemantics.requiredSemantics(for: markdown)) ?? .object([
            "invocation": .string("userOnly"), "toolAuthorization": .bool(false),
            "subAgent": .bool(false), "dynamicPreprocess": .bool(false),
        ])
    }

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
            DraftInputBytes.text(title) == DraftInputBytes.text(model.title) &&
                DraftInputBytes.text(slug) == DraftInputBytes.text(model.slug) &&
                DraftInputBytes.text(summary) == DraftInputBytes.text(model.summary) &&
                DraftInputBytes.text(tagsText) == DraftInputBytes.text(model.tagsText) && favorite == model.favorite
        }
    }
}
