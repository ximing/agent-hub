import AgentHubContract
import AgentHubCore
import ArgumentParser
import Foundation

func usesExplicitMetadataChange(_ invocation: Invocation) -> Bool {
    ["clear-description", "clear-tags", "unfavorite", "clear-source", "source-name", "source-external-id"]
        .contains { invocation.flags[$0] != nil }
}

func contentHub(_ invocation: Invocation, session: URLSession) async throws -> HubAPIClient {
    let serviceURL = try resolveCLIServiceURL(invocation)
    let token = try await resolvedHubToken(invocation, serviceURL: serviceURL)
    let make = invocation.runtime?.makeClient ?? CLIRuntime.defaultMakeClient
    return make(serviceURL, token, session)
}

func requireRuntime(_ invocation: Invocation) throws -> CLIRuntime {
    guard let runtime = invocation.runtime else { throw CLIFailure.usage("CLI runtime is not configured") }
    return runtime
}

func contentFailure(_ error: Error) -> CLIFailure {
    if let failure = error as? CLIFailure { return failure }
    if let failure = mapTransportFailure(error) { return failure }
    if let error = error as? HubClientError { return mapClientError(error, deploy: false) }
    if let error = error as? ContentWorkflowError {
        switch error {
        case let .validation(message):
            return .usage(message)
        case let .unsupported(message):
            return CLIFailure(exitCode: 7, errorCode: "UNSUPPORTED", message: message, details: .null)
        case let .partial(assetID, baseRevisionID, sourceLinked, cause):
            let mapped = contentFailure(cause)
            let retry = "revisions create --asset-id \(assetID) " + (baseRevisionID.map { "--base-revision \($0)" } ?? "--initial")
            return CLIFailure(
                exitCode: mapped.exitCode,
                errorCode: mapped.errorCode,
                message: "asset \(assetID) was saved but the revision was not published. \(mapped.message)",
                details: .object([
                    "assetId": .string(assetID),
                    "assetCreated": .bool(true),
                    "revisionPublished": .bool(false),
                    "baseRevisionId": baseRevisionID.map(JSONValue.string) ?? .null,
                    "sourceLinked": .bool(sourceLinked),
                    "retry": .string(retry),
                ])
            )
        case let .diffTooLarge(message):
            return CLIFailure(exitCode: 2, errorCode: "VALIDATION", message: message, details: .object(["tooLarge": .bool(true)]))
        case let .missingVariables(names):
            return CLIFailure(
                exitCode: 2,
                errorCode: "VALIDATION",
                message: "missing required prompt variables: \(names.joined(separator: ", "))",
                details: .object(["missing": .array(names.map { .string($0) })])
            )
        case let .outputRefused(message):
            return .usage(message)
        }
    }
    if let error = error as? AssetMetadataChangeError {
        switch error {
        case .empty: return .usage("assets update needs at least one field")
        case .descriptionConflict: return .usage("--description and --clear-description conflict")
        case .tagsConflict: return .usage("--tag and --clear-tags conflict")
        case .favoriteConflict: return .usage("--favorite and --unfavorite conflict")
        case .sourceConflict: return .usage("--clear-source conflicts with --source-name")
        case .sourceExternalIDWithoutName: return .usage("--source-external-id requires --source-name")
        }
    }
    if let error = error as? SkillIntakeError {
        return .usage(error.errorDescription ?? "skill package was rejected")
    }
    if let error = error as? GitHubTokenStoreError {
        return .usage(error.errorDescription ?? "GitHub token is invalid")
    }
    if let error = error as? GitHubHTTPError {
        return githubFailure(error, hasToken: false)
    }
    if error is CancellationError {
        return .network("Request was canceled; the server outcome is unknown.")
    }
    return .usage("command failed")
}

func githubFailure(_ error: Error, hasToken: Bool) -> CLIFailure {
    let classified = GitHubAccessFailure.classify(error, hasToken: hasToken)
    let exitCode: Int32
    let errorCode: String
    switch classified {
    case .notFound:
        exitCode = 2
        errorCode = "VALIDATION"
    case .rateLimited:
        exitCode = 6
        errorCode = "NETWORK"
    case .unauthorized:
        exitCode = 8
        errorCode = "FORBIDDEN"
    case .other:
        exitCode = 2
        errorCode = "VALIDATION"
    }
    return CLIFailure(exitCode: exitCode, errorCode: errorCode, message: classified.cliMessage, details: .null)
}

private struct PublicationReport: Encodable {
    var assetId: String
    var revisionId: String?
    var assetCreated: Bool
    var revisionPublished: Bool
    var sourceLinked: Bool
}

func finishPublication(_ invocation: Invocation, _ publication: ContentPublication) throws -> CLIResult {
    let report = PublicationReport(
        assetId: publication.asset.id.raw,
        revisionId: publication.revision?.id.raw,
        assetCreated: publication.assetCreated,
        revisionPublished: publication.revisionPublished,
        sourceLinked: publication.sourceLinked
    )
    let text = """
    id: \(report.assetId)
    revision: \(report.revisionId ?? "none")
    revisionPublished: \(report.revisionPublished)
    saved on the server; not deployed
    """
    return try finish(invocation, value: report, text: text)
}

private struct HeadReadReport: Encodable {
    var assetId: String
    var revisionId: String
    var kind: String
    var readable: Bool
    var text: String
    var omittedFileCount: Int
}

func getAssetHead(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
    let id = try requireIdentifier(try flag(invocation, "id"), name: "id")
    let hub = try await contentHub(invocation, session: session)
    let asset: Asset
    do { asset = try await hub.asset(id: id) } catch { throw contentFailure(error) }
    guard let head = asset.headRevisionId?.raw else {
        throw CLIFailure.usage("asset has no head revision")
    }
    let revision: Revision
    do { revision = try await hub.revision(assetId: id, revisionId: head) } catch { throw contentFailure(error) }
    guard revision.id.raw == head, revision.assetId.raw == asset.id.raw else {
        throw CLIFailure.usage("head revision does not match the asset")
    }
    guard let readable = RevisionBody.readable(revision.content) else {
        throw CLIFailure(
            exitCode: 7,
            errorCode: "UNSUPPORTED",
            message: "revision content kind \(RevisionBody.kindLabel(revision.content)) is not a readable document",
            details: .object([
                "kind": .string(RevisionBody.kindLabel(revision.content)),
                "revisionId": .string(revision.id.raw),
                "readable": .bool(false),
            ])
        )
    }
    let report = HeadReadReport(
        assetId: asset.id.raw,
        revisionId: revision.id.raw,
        kind: readable.kind,
        readable: true,
        text: readable.text,
        omittedFileCount: readable.omittedFileCount
    )
    return try finish(invocation, value: report, text: "\(report.assetId)\t\(report.revisionId)\t\(report.kind)\n\(report.text)")
}

func updateAssetMetadata(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
    let id = try requireIdentifier(try flag(invocation, "id"), name: "id")
    let favorite: Bool?
    if invocation.flags["unfavorite"] == "true" {
        if invocation.favorite { throw CLIFailure.usage("--favorite and --unfavorite conflict") }
        favorite = false
    } else if invocation.favorite {
        favorite = true
    } else {
        favorite = nil
    }
    let change = AssetMetadataChange(
        slug: optionalFlag(invocation, "slug"),
        title: optionalFlag(invocation, "title"),
        description: optionalFlag(invocation, "description"),
        clearDescription: invocation.flags["clear-description"] == "true",
        tags: invocation.tags,
        clearTags: invocation.flags["clear-tags"] == "true",
        favorite: favorite,
        sourceName: optionalFlag(invocation, "source-name"),
        sourceExternalID: optionalFlag(invocation, "source-external-id"),
        clearSource: invocation.flags["clear-source"] == "true"
    )
    let request: UpdateAssetRequest
    do { request = try AssetMetadataChangeBuilder.request(change) } catch { throw contentFailure(error) }
    let hub = try await contentHub(invocation, session: session)
    let asset: Asset
    do {
        asset = try await hub.updateAsset(id: id, request: request, idempotencyKey: invocation.idempotencyKey)
    } catch { throw contentFailure(error) }
    return try finish(invocation, value: asset, text: "\(asset.id.raw)\t\(asset.slug)\t\(asset.title)\nmetadata updated; content was not rewritten")
}

func createAssetContent(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
    let kind = try requireKind(try flag(invocation, "kind"))
    let slug = try requireSlug(try flag(invocation, "slug"))
    let title = try flag(invocation, "title")
    let externalID = optionalFlag(invocation, "source-external-id")
    let sourceName = optionalFlag(invocation, "source-name")
    if externalID != nil && sourceName == nil { throw CLIFailure.usage("--source-external-id requires --source-name") }
    let file = try contentFileURL(try flag(invocation, "content-file"))
    let data: Data
    do { data = try BoundedUTF8File.data(at: file, maximumBytes: NativeContentDocument.maximumBytes) } catch { throw contentFailure(error) }
    let content: JSONValue
    do { content = try NativeContentDocument.json(from: data, kind: kind) } catch { throw contentFailure(error) }
    let hub = try await contentHub(invocation, session: session)
    do {
        let publication = try await ContentWorkflow.publish(
            kind: kind,
            slug: slug,
            title: title,
            description: optionalFlag(invocation, "description"),
            tags: invocation.tags,
            favorite: invocation.favorite,
            source: sourceName.map { AssetSourceBody(name: $0, externalId: externalID) },
            content: content,
            hub: hub,
            assetKey: invocation.idempotencyKey,
            revisionKey: invocation.idempotencyKey + ":revision"
        )
        return try finishPublication(invocation, publication)
    } catch {
        throw contentFailure(error)
    }
}

func contentFileURL(_ path: String) throws -> URL {
    if path.isEmpty || path.contains("\0") { throw CLIFailure.usage("content file path is invalid") }
    return URL(fileURLWithPath: path)
}

struct RevisionsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "revisions",
        abstract: "列出、读取、比较和发布资产版本。",
        subcommands: [RevisionsListCommand.self, RevisionsGetCommand.self, RevisionsDiffCommand.self, RevisionsCreateCommand.self]
    )
}

struct RevisionsListCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "列出一个资产的一页版本。")
    @OptionGroup var globals: GlobalOptions
    @Option(name: .customLong("asset-id")) var assetId: String?
    @Option var cursor: String?
    @Option var limit: String?
    var values: [String: String] { ["asset-id": assetId, "cursor": cursor, "limit": limit].compactMapValues { $0 } }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let assetID = try requireIdentifier(try flag(invocation, "asset-id"), name: "asset-id")
        if let cursor { _ = try requireDecimal(cursor, name: "cursor") }
        let hub = try await contentHub(invocation, session: session)
        let page: RevisionPage
        do {
            page = try await hub.listRevisions(assetId: assetID, query: PageQuery(cursor: cursor, limit: try revisionLimit(limit)))
        } catch { throw contentFailure(error) }
        for item in page.items {
            do { try ContentWorkflow.requireOwned(item, assetID: assetID) } catch { throw contentFailure(error) }
        }
        let report = RevisionListReport(revisions: page.items, nextCursor: page.nextCursor?.raw)
        var lines = ["\(page.items.count) revisions"]
        lines.append(contentsOf: page.items.map { "\($0.id.raw)\t\($0.kind.raw)" })
        if let cursor = page.nextCursor?.raw { lines.append("nextCursor: \(cursor)") }
        return try finish(invocation, value: report, text: lines.joined(separator: "\n"))
    }
}

private struct RevisionListReport: Encodable {
    var revisions: [Revision]
    var nextCursor: String?
}

func revisionLimit(_ raw: String?) throws -> Int? {
    guard let raw else { return nil }
    guard let value = Int(raw), (1...100).contains(value), String(value) == raw else {
        throw CLIFailure.usage("--limit must be an integer from 1 to 100")
    }
    return value
}

struct RevisionsGetCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "get", abstract: "读取一个版本。--output 导出可编辑的内容 JSON。")
    @OptionGroup var globals: GlobalOptions
    @Option(name: .customLong("asset-id")) var assetId: String?
    @Option(name: .customLong("revision-id")) var revisionId: String?
    @Option var output: String?
    @Flag(name: .customLong("overwrite"), help: "覆盖已有的普通输出文件。") var overwrite = false
    var values: [String: String] {
        var result = ["asset-id": assetId, "revision-id": revisionId, "output": output].compactMapValues { $0 }
        if overwrite { result["overwrite"] = "true" }
        return result
    }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let assetID = try requireIdentifier(try flag(invocation, "asset-id"), name: "asset-id")
        let revisionID = try requireIdentifier(try flag(invocation, "revision-id"), name: "revision-id")
        let hub = try await contentHub(invocation, session: session)
        let asset: Asset
        let revision: Revision
        do {
            asset = try await hub.asset(id: assetID)
            revision = try await hub.revision(assetId: assetID, revisionId: revisionID)
        } catch { throw contentFailure(error) }
        do { try ContentWorkflow.requireRequested(revision, assetID: assetID, revisionID: revisionID) } catch { throw contentFailure(error) }
        guard let output else {
            let kind = RevisionBody.kindLabel(revision.content)
            let note = RevisionBody.readable(revision.content) == nil ? "\(kind) is not a readable document" : kind
            return try finish(invocation, value: revision, text: "\(revision.id.raw)\t\(note)")
        }
        let value: JSONValue
        do { value = try ContentWorkflow.contentJSON(from: revision, asset: asset) } catch { throw contentFailure(error) }
        let encoded = try JSONEncoder.pretty.encode(value)
        guard let text = String(data: encoded, encoding: .utf8) else { throw CLIFailure.usage("revision content is not UTF-8") }
        let destination = try contentFileURL(output)
        do { try ExplicitTextOutput.write(text, to: destination, overwrite: overwrite) } catch { throw contentFailure(error) }
        let report = ["path": destination.path, "bytes": String(encoded.count), "kind": revision.kind.raw]
        return try finish(invocation, value: report, text: "\(destination.path)\n\(encoded.count) bytes")
    }
}

private extension JSONEncoder {
    static var pretty: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}

struct RevisionsDiffCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "diff", abstract: "比较同一资产的两个版本。")
    @OptionGroup var globals: GlobalOptions
    @Option(name: .customLong("asset-id")) var assetId: String?
    @Option(name: .customLong("from")) var from: String?
    @Option(name: .customLong("to")) var to: String?
    var values: [String: String] { ["asset-id": assetId, "from": from, "to": to].compactMapValues { $0 } }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let assetID = try requireIdentifier(try flag(invocation, "asset-id"), name: "asset-id")
        let fromID = try requireIdentifier(try flag(invocation, "from"), name: "from")
        let toID = try requireIdentifier(try flag(invocation, "to"), name: "to")
        let hub = try await contentHub(invocation, session: session)
        let older: Revision
        let newer: Revision
        do {
            older = try await hub.revision(assetId: assetID, revisionId: fromID)
            newer = try await hub.revision(assetId: assetID, revisionId: toID)
        } catch { throw contentFailure(error) }
        let diff: RevisionDiff
        do { diff = try ContentWorkflow.diff(older, newer, assetID: assetID, fromID: fromID, toID: toID) } catch { throw contentFailure(error) }
        let report = DiffReport(
            additions: diff.diff.additions,
            deletions: diff.diff.deletions,
            omittedFrom: diff.omittedFrom,
            omittedTo: diff.omittedTo,
            lines: diff.diff.lines.map {
                DiffLine(kind: $0.kind.rawValue, text: $0.text, hasNewline: $0.hasNewline)
            }
        )
        let text = report.lines.map { line in
            let prefix = line.kind == "addition" ? "+" : line.kind == "deletion" ? "-" : " "
            return prefix + line.text
        }.joined(separator: "\n")
        return try finish(invocation, value: report, text: text)
    }
}

private struct DiffReport: Encodable {
    var additions: Int
    var deletions: Int
    var omittedFrom: Int
    var omittedTo: Int
    var lines: [DiffLine]
}

private struct DiffLine: Encodable {
    var kind: String
    var text: String
    var hasNewline: Bool
}

struct RevisionsCreateCommand: CLICommand {
    static let configuration = CommandConfiguration(
        commandName: "create",
        abstract: "发布一个新版本。必须显式给出 --base-revision 或 --initial。409 不会改写到更新的 Head。"
    )
    @OptionGroup var globals: GlobalOptions
    @Option(name: .customLong("asset-id")) var assetId: String?
    @Option(name: .customLong("content-file")) var contentFile: String?
    @Option(name: .customLong("skill-directory")) var skillDirectory: String?
    @Option(name: .customLong("from-revision")) var fromRevision: String?
    @Option(name: .customLong("base-revision")) var baseRevision: String?
    @Flag(name: .customLong("initial"), help: "以空基础版本发布。") var initial = false
    var values: [String: String] {
        var result = ["asset-id": assetId, "content-file": contentFile, "skill-directory": skillDirectory,
                      "from-revision": fromRevision, "base-revision": baseRevision].compactMapValues { $0 }
        if initial { result["initial"] = "true" }
        return result
    }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let assetID = try requireIdentifier(try flag(invocation, "asset-id"), name: "asset-id")
        let sources = [contentFile, skillDirectory, fromRevision].compactMap { $0 }
        guard sources.count == 1 else {
            throw CLIFailure.usage("revisions create needs exactly one of --content-file, --skill-directory, or --from-revision")
        }
        if initial && baseRevision != nil { throw CLIFailure.usage("--base-revision and --initial conflict") }
        let base: String?
        if initial {
            base = nil
        } else if let baseRevision {
            base = try requireIdentifier(baseRevision, name: "base-revision")
        } else {
            throw CLIFailure.usage("revisions create needs --base-revision or --initial")
        }
        let hub = try await contentHub(invocation, session: session)
        let asset: Asset
        do { asset = try await hub.asset(id: assetID) } catch { throw contentFailure(error) }
        let content: JSONValue
        let kind: String
        do {
            if let contentFile {
                let data = try BoundedUTF8File.data(at: try contentFileURL(contentFile), maximumBytes: NativeContentDocument.maximumBytes)
                guard case let .object(object) = try JSONDecoder().decode(JSONValue.self, from: data),
                      case let .string(rawKind) = object["kind"] else {
                    throw ContentWorkflowError.validation("content file has no kind")
                }
                kind = rawKind
                content = try NativeContentDocument.json(from: data, kind: kind)
            } else if let skillDirectory {
                kind = "skill"
                let directory = URL(fileURLWithPath: skillDirectory, isDirectory: true)
                content = try ContentWorkflow.skillContent(directory: directory, slug: asset.slug).0
            } else {
                let historicalID = try requireIdentifier(fromRevision ?? "", name: "from-revision")
                let historical = try await hub.revision(assetId: assetID, revisionId: historicalID)
                try ContentWorkflow.requireRequested(historical, assetID: assetID, revisionID: historicalID)
                content = try ContentWorkflow.contentJSON(from: historical, asset: asset)
                kind = asset.kind.raw
            }
            var rejected: [String] = []
            if fromRevision != nil {
                rejected.append(try requireIdentifier(fromRevision ?? "", name: "from-revision"))
            }
            let revision = try await ContentWorkflow.createRevision(
                assetID: assetID,
                baseRevisionID: base,
                content: content,
                kind: kind,
                hub: hub,
                idempotencyKey: invocation.idempotencyKey + ":revision",
                distinctFrom: rejected
            )
            let report = ["assetId": assetID, "revisionId": revision.id.raw, "revisionPublished": "true"]
            return try finish(invocation, value: report, text: "\(assetID)\t\(revision.id.raw)\nrevision published; not deployed")
        } catch {
            throw contentFailure(error)
        }
    }
}

struct PromptsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "prompts",
        abstract: "渲染提示词。不修改变量以外的资产。",
        subcommands: [PromptsRenderCommand.self]
    )
}

struct PromptsRenderCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "render", abstract: "按字面值替换提示词变量。不执行变量内容。")
    @OptionGroup var globals: GlobalOptions
    @Option(name: .customLong("asset-id")) var assetId: String?
    @Option(name: .customLong("content-file")) var contentFile: String?
    @Option(name: .customLong("var"), help: "name=value，可重复。") var variable: [String] = []
    @Flag(name: .customLong("raw"), help: "只把正文写到 stdout。与 --json 互斥。") var raw = false
    var values: [String: String] {
        var result = ["asset-id": assetId, "content-file": contentFile].compactMapValues { $0 }
        if raw { result["raw"] = "true" }
        if let first = variable.first { result["var"] = first }
        return result
    }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        if raw && invocation.json { throw CLIFailure.usage("--raw and --json cannot be used together") }
        let assignments = try promptAssignments(variable)
        let document: (body: String, variables: [VariableDraft])
        do {
            if assetId != nil && contentFile != nil || assetId == nil && contentFile == nil {
                throw CLIFailure.usage("prompts render needs exactly one of --asset-id or --content-file")
            }
            if let contentFile {
                let data = try BoundedUTF8File.data(at: try contentFileURL(contentFile), maximumBytes: NativeContentDocument.maximumBytes)
                let value = try JSONDecoder().decode(JSONValue.self, from: data)
                document = try ContentWorkflow.promptDocument(value)
            } else {
                let assetID = try requireIdentifier(assetId ?? "", name: "asset-id")
                let hub = try await contentHub(invocation, session: session)
                let asset = try await hub.asset(id: assetID)
                guard asset.kind.raw == "prompt" else { throw ContentWorkflowError.validation("asset is not a prompt") }
                guard let head = asset.headRevisionId?.raw else { throw ContentWorkflowError.validation("asset has no head revision") }
                let revision = try await hub.revision(assetId: assetID, revisionId: head)
                guard revision.id.raw == head, revision.assetId.raw == asset.id.raw else {
                    throw ContentWorkflowError.validation("head revision does not match the asset")
                }
                document = try ContentWorkflow.promptDocument(try ContentWorkflow.contentJSON(from: revision, asset: asset))
            }
            let rendered = try ContentWorkflow.renderPrompt(body: document.body, variables: document.variables, assignments: assignments)
            if raw { return CLIResult(code: 0, stdout: rendered, stderr: "") }
            let report = PromptRenderReport(text: rendered, characters: rendered.utf8.count)
            return try finish(invocation, value: report, text: "rendered \(report.characters) characters")
        } catch {
            throw contentFailure(error)
        }
    }
}

private struct PromptRenderReport: Encodable {
    var text: String
    var characters: Int
}

func promptAssignments(_ pairs: [String]) throws -> [String: String] {
    var assignments: [String: String] = [:]
    for pair in pairs {
        guard let index = pair.firstIndex(of: "=") else { throw CLIFailure.usage("--var must be name=value") }
        let name = String(pair[..<index])
        let value = String(pair[pair.index(after: index)...])
        guard PromptText.isVariableName(name) else { throw CLIFailure.usage("--var name is invalid") }
        if assignments[name] != nil { throw CLIFailure.usage("duplicate prompt variable \(name)") }
        assignments[name] = value
    }
    return assignments
}

struct ImportSkillCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "skill", abstract: "把本地 Skill 目录发布为资产和版本。")
    @OptionGroup var globals: GlobalOptions
    @Option(help: "Skill 目录。") var directory: String?
    @Option var slug: String?
    @Option var title: String?
    @Option var description: String?
    var values: [String: String] { ["directory": directory, "slug": slug, "title": title, "description": description].compactMapValues { $0 } }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let path = try flag(invocation, "directory")
        if path.isEmpty || path.contains("\0") { throw CLIFailure.usage("skill directory is invalid") }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let draft: SkillPackageDraft
        do { draft = try LocalSkillDirectory.read(url: directory) } catch { throw contentFailure(error) }
        let slug = try requireSlug(self.slug ?? draft.suggestedSlug)
        let title = self.title ?? slug
        if title.isEmpty { throw CLIFailure.usage("title is empty") }
        let content: JSONValue
        do { content = try ContentWorkflow.skillContent(directory: directory, slug: slug).0 } catch { throw contentFailure(error) }
        let hub = try await contentHub(invocation, session: session)
        do {
            let publication = try await ContentWorkflow.publish(
                kind: "skill",
                slug: slug,
                title: title,
                description: self.description ?? draft.description,
                tags: invocation.tags,
                favorite: invocation.favorite,
                source: nil,
                content: content,
                hub: hub,
                assetKey: invocation.idempotencyKey,
                revisionKey: invocation.idempotencyKey + ":revision"
            )
            return try finishPublication(invocation, publication)
        } catch { throw contentFailure(error) }
    }
}

struct ImportGitHubCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "github", abstract: "导入 GitHub Skill 并发布版本。这不是只链接来源。")
    @OptionGroup var globals: GlobalOptions
    @Option var url: String?
    @Option var slug: String?
    @Option var title: String?
    var values: [String: String] { ["url": url, "slug": slug, "title": title].compactMapValues { $0 } }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let raw = try flag(invocation, "url")
        let canonical: String
        do { canonical = try GitHubUpstream.canonicalURL(from: raw).get() } catch { throw contentFailure(error) }
        let runtime = try requireRuntime(invocation)
        let hasToken = await runtime.githubTokens.readToken() != nil
        let draft: SkillPackageDraft
        do { draft = try await runtime.skillImporter.importGitHub(urlString: raw) } catch { throw githubFailure(error, hasToken: hasToken) }
        let slug = try requireSlug(self.slug ?? draft.suggestedSlug)
        let issues = SkillPackageIssues.collect(files: draft.files, slug: slug)
        if !issues.isEmpty { throw CLIFailure.usage(issues.joined(separator: "\n")) }
        let content: JSONValue
        do {
            content = try SkillRevisionContent.json(from: draft)
            try NativeContentDocument.validate(content, kind: "skill")
        } catch { throw contentFailure(error) }
        let hub = try await contentHub(invocation, session: session)
        do {
            let publication = try await ContentWorkflow.publish(
                kind: "skill",
                slug: slug,
                title: self.title ?? slug,
                description: draft.description,
                tags: invocation.tags,
                favorite: invocation.favorite,
                source: AssetSourceBody(name: GitHubUpstream.sourceName, externalId: canonical),
                content: content,
                hub: hub,
                assetKey: invocation.idempotencyKey,
                revisionKey: invocation.idempotencyKey + ":revision"
            )
            return try finishPublication(invocation, publication)
        } catch { throw contentFailure(error) }
    }
}

struct GitHubCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "github",
        abstract: "链接 GitHub 来源、保存 CLI 令牌，或在本次进程内同步一次。",
        subcommands: [
            GitHubLinkCommand.self, GitHubUnlinkCommand.self, GitHubTokenSetCommand.self,
            GitHubTokenStatusCommand.self, GitHubTokenClearCommand.self, GitHubSyncCommand.self, GitHubSettingsCommand.self,
        ]
    )
}

private struct UpstreamReport: Encodable {
    var assetId: String
    var sourceName: String?
    var sourceExternalId: String?
    var revisionPublished: Bool
}

struct GitHubLinkCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "link", abstract: "只写入 GitHub 来源。不发布版本。")
    @OptionGroup var globals: GlobalOptions
    @Option(name: .customLong("asset-id")) var assetId: String?
    @Option var url: String?
    var values: [String: String] { ["asset-id": assetId, "url": url].compactMapValues { $0 } }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await updateGitHubUpstream(invocation, session: session, rawURL: try flag(invocation, "url"))
    }
}

struct GitHubUnlinkCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "unlink", abstract: "只清除 GitHub 来源。不发布版本。")
    @OptionGroup var globals: GlobalOptions
    @Option(name: .customLong("asset-id")) var assetId: String?
    var values: [String: String] { ["asset-id": assetId].compactMapValues { $0 } }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await updateGitHubUpstream(invocation, session: session, rawURL: nil)
    }
}

func updateGitHubUpstream(_ invocation: Invocation, session: URLSession, rawURL: String?) async throws -> CLIResult {
    let assetID = try requireIdentifier(try flag(invocation, "asset-id"), name: "asset-id")
    let hub = try await contentHub(invocation, session: session)
    let asset: Asset
    do {
        asset = try await GitHubSkillSyncService.setUpstream(
            assetID: assetID,
            rawURL: rawURL,
            hub: hub,
            idempotencyKey: invocation.idempotencyKey,
            writeGate: processWriteGate()
        )
    } catch { throw contentFailure(error) }
    let report = UpstreamReport(
        assetId: asset.id.raw,
        sourceName: asset.source?.name,
        sourceExternalId: asset.source?.externalId,
        revisionPublished: false
    )
    return try finish(invocation, value: report, text: "\(report.assetId)\nsource: \(report.sourceExternalId ?? "cleared")\nrevisionPublished: false")
}

struct GitHubTokenSetCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "token-set", abstract: "从 stdin 读取一行 GitHub 令牌，写入 CLI 钥匙串。")
    @OptionGroup var globals: GlobalOptions
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let runtime = try requireRuntime(invocation)
        let line = try runtime.readPasswordLine()
        do { try await runtime.githubTokens.saveToken(line) } catch { throw contentFailure(error) }
        let report = GitHubTokenReport(configured: true, namespace: CLIKeychainNamespace.github, sharesHubLoginWithApp: false, preview: nil)
        return try finish(invocation, value: report, text: "saved\nnamespace: \(report.namespace)\nsharesHubLoginWithApp: false")
    }
}

struct GitHubTokenStatusCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "token-status", abstract: "查看 CLI GitHub 令牌是否存在。不打印令牌。")
    @OptionGroup var globals: GlobalOptions
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let runtime = try requireRuntime(invocation)
        let token = await runtime.githubTokens.readToken()
        let preview = token.map { GitHubTokenMask.preview(for: $0) }
        let report = GitHubTokenReport(
            configured: token != nil,
            namespace: CLIKeychainNamespace.github,
            sharesHubLoginWithApp: CLIKeychainNamespace.sharesHubLoginWithApp,
            preview: preview
        )
        var lines = [
            "configured: \(report.configured)",
            "namespace: \(report.namespace)",
            "sharesHubLoginWithApp: \(report.sharesHubLoginWithApp)",
        ]
        if let preview { lines.append("preview: \(preview)") }
        return try finish(invocation, value: report, text: lines.joined(separator: "\n"))
    }
}

struct GitHubTokenClearCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "token-clear", abstract: "删除 CLI GitHub 令牌。")
    @OptionGroup var globals: GlobalOptions
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let runtime = try requireRuntime(invocation)
        do { try await runtime.githubTokens.deleteToken() } catch { throw contentFailure(error) }
        let report = GitHubTokenReport(configured: false, namespace: CLIKeychainNamespace.github, sharesHubLoginWithApp: false, preview: nil)
        return try finish(invocation, value: report, text: "cleared\nnamespace: \(report.namespace)")
    }
}

struct GitHubTokenReport: Encodable {
    var configured: Bool
    var namespace: String
    var sharesHubLoginWithApp: Bool
    var preview: String?
}

struct GitHubSyncCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "sync", abstract: "同步一次 GitHub Skill。进程退出后不会继续，也不安装后台服务。")
    @OptionGroup var globals: GlobalOptions
    @Option(name: .customLong("asset-id")) var assetId: String?
    @Flag(name: .customLong("all")) var all = false
    var values: [String: String] {
        var result = ["asset-id": assetId].compactMapValues { $0 }
        if all { result["all"] = "true" }
        return result
    }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        if all == (assetId != nil) { throw CLIFailure.usage("github sync needs exactly one of --asset-id or --all") }
        let runtime = try requireRuntime(invocation)
        let hub = try await contentHub(invocation, session: session)
        let hasToken = await runtime.githubTokens.readToken() != nil
        let writeGate = processWriteGate()
        let items: [GitHubSyncItem]
        do {
            if all {
                items = try await GitHubSkillSyncService.syncAll(
                    hub: hub,
                    importer: runtime.skillImporter,
                    idempotencyKey: invocation.idempotencyKey,
                    hasToken: hasToken,
                    writeGate: writeGate
                )
            } else {
                let assetID = try requireIdentifier(assetId ?? "", name: "asset-id")
                items = [await GitHubSkillSyncService.syncAsset(
                    assetID: assetID,
                    hub: hub,
                    importer: runtime.skillImporter,
                    idempotencyKey: invocation.idempotencyKey + ":revision",
                    hasToken: hasToken,
                    writeGate: writeGate
                )]
            }
        } catch { throw contentFailure(error) }
        return try finishGitHubSync(invocation, items)
    }
}

func finishGitHubSync(_ invocation: Invocation, _ items: [GitHubSyncItem]) throws -> CLIResult {
    let code = githubSyncExit(items)
    let text = items.map { "\($0.assetID)\t\($0.outcome)\t\($0.revisionID ?? "-")\t\($0.message ?? "")" }.joined(separator: "\n")
    if code == 0 { return try finish(invocation, value: items, text: text.isEmpty ? "0 assets" : text) }
    throw CLIFailure(
        exitCode: code,
        errorCode: code == 4 ? "CONFLICT" : code == 6 ? "NETWORK" : code == 8 ? "FORBIDDEN" : "VALIDATION",
        message: items.compactMap(\.message).filter { !$0.isEmpty }.joined(separator: "\n").nilIfEmpty ?? "github sync did not finish",
        details: (try? jsonValue(items)) ?? .null
    )
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

func githubSyncExit(_ items: [GitHubSyncItem]) -> Int32 {
    var code: Int32 = 0
    for item in items {
        let itemCode: Int32
        switch item.outcome {
        case "updated", "upToDate": itemCode = 0
        case "conflict": itemCode = 4
        case "canceled": itemCode = 6
        default:
            let message = item.message ?? ""
            if message.contains("rate limit") {
                itemCode = 6
            } else if message.contains("rejected the token") {
                itemCode = 8
            } else {
                itemCode = 2
            }
        }
        if itemCode > code { code = itemCode }
    }
    return code
}

struct GitHubSettingsCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "settings", abstract: "读取或保存同步开关和间隔。不安装后台服务。")
    @OptionGroup var globals: GlobalOptions
    @Option(name: .customLong("enabled"), help: "true 或 false。") var enabled: String?
    @Option(name: .customLong("interval"), help: "15、30、60 或 180 分钟。") var interval: String?
    var values: [String: String] { ["enabled": enabled, "interval": interval].compactMapValues { $0 } }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let runtime = try requireRuntime(invocation)
        let file = runtime.paths.githubSyncSettingsFile
        let current: GitHubSyncSettings
        do { current = try GitHubSyncSettingsStore.load(from: file) } catch { throw configurationFailure(error) }
        if enabled == nil && interval == nil {
            return try finish(invocation, value: current, text: "enabled: \(current.enabled)\nintervalMinutes: \(current.intervalMinutes)")
        }
        let enabledValue: Bool
        if let enabled {
            guard enabled == "true" || enabled == "false" else { throw CLIFailure.usage("--enabled must be true or false") }
            enabledValue = enabled == "true"
        } else {
            enabledValue = current.enabled
        }
        let intervalValue: Int
        if let interval {
            guard let minutes = Int(interval), GitHubSyncSchedule.allowedIntervals.contains(minutes) else {
                throw CLIFailure.usage("--interval must be 15, 30, 60, or 180")
            }
            intervalValue = minutes
        } else {
            intervalValue = current.intervalMinutes
        }
        let updated = GitHubSyncSettings(enabled: enabledValue, intervalMinutes: intervalValue)
        do { try GitHubSyncSettingsStore.save(updated, to: file) } catch { throw configurationFailure(error) }
        return try finish(invocation, value: updated, text: "enabled: \(updated.enabled)\nintervalMinutes: \(updated.intervalMinutes)")
    }
}

struct CheckoutsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "checkouts",
        abstract: "把 Skill Head 同步到本机检出目录。只在本次进程内执行。",
        subcommands: [CheckoutsSyncCommand.self, CheckoutsPathCommand.self]
    )
}

struct CheckoutsSyncCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "sync", abstract: "同步一个或全部 Skill 检出。不完整的列表不会删除已有目录。")
    @OptionGroup var globals: GlobalOptions
    @Option(name: .customLong("asset-id")) var assetId: String?
    @Flag(name: .customLong("all")) var all = false
    @Option(help: "external 只同步外部 marketplace 检出，不要求登录。") var source: String?
    var values: [String: String] {
        var result = ["asset-id": assetId, "source": source].compactMapValues { $0 }
        if all { result["all"] = "true" }
        return result
    }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        if source == "external" {
            if all || assetId != nil { throw CLIFailure.usage("checkouts sync --source external 不能同时使用 --asset-id 或 --all") }
            let context = pluginContext(invocation)
            let report = await ExternalInstallationDispatch.syncExternalCheckouts(context, writeGate: processWriteGate())
            let failed = report.items.first { $0.status == "failed" }
            let body = report.items.map { ["plugin": $0.pluginID, "external": $0.externalID, "status": $0.status, "message": $0.message ?? ""] }
            let text = body.map { "\($0["plugin"] ?? "")\t\($0["external"] ?? "")\t\($0["status"] ?? "")\t\($0["message"] ?? "")" }.joined(separator: "\n")
            if let failed {
                let failure = CLIFailure(exitCode: 5, errorCode: "EXTERNAL_WRITE_CONFLICT", message: failed.message ?? ExternalCheckoutSync.updateFailedMessage, details: try jsonValue(body))
                return renderOutcome(json: invocation.json, requestId: invocation.requestId, code: failure.exitCode, data: try jsonValue(body), failure: failure, text: text)
            }
            return try finish(invocation, value: body, text: text.isEmpty ? "0 external checkouts" : text)
        }
        if source != nil { throw CLIFailure.usage("checkouts sync --source 目前只接受 external") }
        if all == (assetId != nil) { throw CLIFailure.usage("checkouts sync needs exactly one of --asset-id or --all") }
        let runtime = try requireRuntime(invocation)
        let hub = try await contentHub(invocation, session: session)
        let account: String
        do { account = try await ContentWorkflow.accountID(hub) } catch { throw contentFailure(error) }
        let report: CheckoutSyncReport
        let writeGate = processWriteGate()
        do {
            if all {
                report = try await CheckoutSyncService.syncAll(
                    hub: hub,
                    store: runtime.skillCheckouts,
                    accountID: account,
                    serviceURL: hub.baseURL.absoluteString,
                    writeGate: writeGate
                )
            } else {
                report = try await CheckoutSyncService.syncAsset(
                    assetID: try requireIdentifier(assetId ?? "", name: "asset-id"),
                    hub: hub,
                    store: runtime.skillCheckouts,
                    accountID: account,
                    serviceURL: hub.baseURL.absoluteString,
                    writeGate: writeGate
                )
            }
        } catch { throw contentFailure(error) }
        return try finishCheckout(invocation, report)
    }
}

func finishCheckout(_ invocation: Invocation, _ report: CheckoutSyncReport) throws -> CLIResult {
    let text = report.items.map { "\($0.assetID)\t\($0.status)\t\($0.path ?? "-")\t\($0.message ?? "")" }.joined(separator: "\n")
    if checkoutExit(report) == 0 {
        return try finish(invocation, value: report, text: text.isEmpty ? "0 checkouts" : text)
    }
    let code = checkoutExit(report)
    throw CLIFailure(
        exitCode: code,
        errorCode: code == 5 ? "EXTERNAL_WRITE_CONFLICT" : code == 6 ? "NETWORK" : "VALIDATION",
        message: report.items.compactMap(\.message).filter { !$0.isEmpty }.joined(separator: "\n").nilIfEmpty ?? "checkout sync did not finish",
        details: (try? jsonValue(report)) ?? .null
    )
}

func checkoutExit(_ report: CheckoutSyncReport) -> Int32 {
    if report.succeeded { return 0 }
    var code: Int32 = 2
    for item in report.items {
        let itemCode: Int32
        switch item.status {
        case "written", "removed":
            itemCode = 0
        case "failed":
            itemCode = 6
        case "stopped":
            let message = item.message ?? ""
            if message.contains("canceled") {
                itemCode = 6
            } else if message.contains("modified") || message.contains("inline text") || message.contains("not owned") {
                itemCode = 5
            } else {
                itemCode = 2
            }
        default:
            itemCode = 2
        }
        code = max(code, itemCode)
    }
    return code == 0 ? 2 : code
}

struct CheckoutsPathCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "path", abstract: "打印当前账户某个 Skill 检出的 SKILL.md 路径。")
    @OptionGroup var globals: GlobalOptions
    @Option(name: .customLong("asset-id")) var assetId: String?
    var values: [String: String] { ["asset-id": assetId].compactMapValues { $0 } }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let assetID = try requireIdentifier(try flag(invocation, "asset-id"), name: "asset-id")
        let runtime = try requireRuntime(invocation)
        let hub = try await contentHub(invocation, session: session)
        let account: String
        do { account = try await ContentWorkflow.accountID(hub) } catch { throw contentFailure(error) }
        let store = LocalSkillCheckoutStore(home: runtime.paths.checkoutHome)
        guard let url = CheckoutSyncService.markdownPath(accountID: account, assetID: assetID, store: store) else {
            throw CLIFailure.usage("no checkout for this asset")
        }
        return try finish(invocation, value: ["path": url.path, "accountId": account], text: url.path)
    }
}
