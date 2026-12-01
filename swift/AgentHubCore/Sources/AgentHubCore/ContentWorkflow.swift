import AgentHubContract
import Darwin
import Foundation

public protocol ContentHub: Sendable {
    func listAssets(_ query: AssetListQuery) async throws -> AssetPage
    func asset(id: String) async throws -> Asset
    func updateAsset(id: String, request: UpdateAssetRequest, idempotencyKey: String?) async throws -> Asset
    func createAsset(_ request: CreateAssetRequest, idempotencyKey: String?) async throws -> Asset
    func listRevisions(assetId: String, query: PageQuery) async throws -> RevisionPage
    func revision(assetId: String, revisionId: String) async throws -> Revision
    func createRevision(assetId: String, request: CreateRevisionRequest, idempotencyKey: String?) async throws -> Revision
    func me() async throws -> Me
}

extension HubAPIClient: ContentHub {}

public struct ContentPublication: Sendable {
    public var asset: Asset
    public var revision: Revision?
    public var assetCreated: Bool
    public var revisionPublished: Bool
    public var sourceLinked: Bool

    public init(asset: Asset, revision: Revision?, assetCreated: Bool, revisionPublished: Bool, sourceLinked: Bool) {
        self.asset = asset
        self.revision = revision
        self.assetCreated = assetCreated
        self.revisionPublished = revisionPublished
        self.sourceLinked = sourceLinked
    }
}

public struct AssetListing: Sendable {
    public var items: [Asset]
    public var complete: Bool

    public init(items: [Asset], complete: Bool) {
        self.items = items
        self.complete = complete
    }
}

public enum ContentWorkflowError: Error {
    case validation(String)
    case unsupported(String)
    case partial(assetID: String, baseRevisionID: String?, sourceLinked: Bool, cause: any Error)
    case diffTooLarge(String)
    case missingVariables([String])
    case outputRefused(String)
}

public enum ContentWorkflow {
    public static let pageCap = 50
    public static let pageLimit = 100

    public static func publish(
        kind: String,
        slug: String,
        title: String,
        description: String?,
        tags: [String],
        favorite: Bool,
        source: AssetSourceBody?,
        content: JSONValue,
        hub: any ContentHub,
        assetKey: String,
        revisionKey: String
    ) async throws -> ContentPublication {
        try NativeContentDocument.validate(content, kind: kind)
        let asset = try await hub.createAsset(
            CreateAssetRequest(
                kind: kind,
                slug: slug,
                title: title,
                description: description,
                tags: tags,
                favorite: favorite,
                source: source
            ),
            idempotencyKey: assetKey
        )
        if Task.isCancelled {
            throw ContentWorkflowError.partial(
                assetID: asset.id.raw,
                baseRevisionID: asset.headRevisionId?.raw,
                sourceLinked: source != nil,
                cause: CancellationError()
            )
        }
        do {
            let revision = try await hub.createRevision(
                assetId: asset.id.raw,
                request: CreateRevisionRequest(baseRevisionId: asset.headRevisionId?.raw, content: content),
                idempotencyKey: revisionKey
            )
            let rejected = asset.headRevisionId.map { [$0.raw] } ?? []
            try requirePublished(revision, assetID: asset.id.raw, distinctFrom: rejected)
            return ContentPublication(
                asset: asset,
                revision: revision,
                assetCreated: true,
                revisionPublished: true,
                sourceLinked: source != nil
            )
        } catch {
            throw ContentWorkflowError.partial(
                assetID: asset.id.raw,
                baseRevisionID: asset.headRevisionId?.raw,
                sourceLinked: source != nil,
                cause: error
            )
        }
    }

    /// Creates one revision. A 409 is returned to the caller. This does not read Head and try again.
    public static func createRevision(
        assetID: String,
        baseRevisionID: String?,
        content: JSONValue,
        kind: String,
        hub: any ContentHub,
        idempotencyKey: String,
        distinctFrom: [String] = []
    ) async throws -> Revision {
        let asset = try await hub.asset(id: assetID)
        guard asset.kind.raw == kind else {
            throw ContentWorkflowError.validation("content kind does not match the asset")
        }
        try NativeContentDocument.validate(content, kind: asset.kind.raw)
        let revision = try await hub.createRevision(
            assetId: assetID,
            request: CreateRevisionRequest(baseRevisionId: baseRevisionID, content: content),
            idempotencyKey: idempotencyKey
        )
        var rejected = distinctFrom
        if let baseRevisionID { rejected.append(baseRevisionID) }
        try requirePublished(revision, assetID: assetID, distinctFrom: rejected)
        return revision
    }

    public static func contentJSON(from revision: Revision, asset: Asset) throws -> JSONValue {
        guard revision.assetId.raw == asset.id.raw else {
            throw ContentWorkflowError.validation("revision does not belong to this asset")
        }
        if case .unknown(let raw) = revision.content {
            throw ContentWorkflowError.unsupported("revision content kind \(raw) is not editable")
        }
        guard revision.content.kindRaw == asset.kind.raw else {
            throw ContentWorkflowError.validation("revision kind does not match the asset")
        }
        let data = try JSONEncoder().encode(revision.content)
        return try JSONDecoder().decode(JSONValue.self, from: data)
    }

    public static func requireOwned(_ revision: Revision, assetID: String) throws {
        guard revision.assetId.raw == assetID else {
            throw ContentWorkflowError.validation("revision does not belong to this asset")
        }
    }

    /// Historical reads must be the exact revision that was requested, not another revision of the same asset.
    public static func requireRequested(_ revision: Revision, assetID: String, revisionID: String) throws {
        guard revision.id.raw == revisionID, revision.assetId.raw == assetID else {
            throw ContentWorkflowError.validation("revision does not match the requested asset and revision")
        }
    }

    /// A publish response must belong to the requested asset and must not echo the revision it was based on.
    public static func requirePublished(_ revision: Revision, assetID: String, distinctFrom rejectedIDs: [String] = []) throws {
        guard revision.assetId.raw == assetID, !revision.id.raw.isEmpty else {
            throw ContentWorkflowError.validation("published revision does not belong to this asset")
        }
        if rejectedIDs.contains(revision.id.raw) {
            throw ContentWorkflowError.validation("published revision id does not match a new revision")
        }
    }

    public static func listAllAssets(kind: String, hub: any ContentHub) async throws -> AssetListing {
        var items: [Asset] = []
        var cursor: String?
        var pages = 0
        while pages < pageCap {
            if Task.isCancelled { throw CancellationError() }
            let page = try await hub.listAssets(AssetListQuery(kind: kind, cursor: cursor, limit: pageLimit))
            items.append(contentsOf: page.items)
            cursor = page.nextCursor?.raw
            pages += 1
            if cursor == nil { return AssetListing(items: items, complete: true) }
        }
        return AssetListing(items: items, complete: false)
    }

    public static func accountID(_ hub: any ContentHub) async throws -> String {
        try await hub.me().account.id.raw
    }

    public static func diff(_ older: Revision, _ newer: Revision, assetID: String, fromID: String, toID: String) throws -> RevisionDiff {
        try requireRequested(older, assetID: assetID, revisionID: fromID)
        try requireRequested(newer, assetID: assetID, revisionID: toID)
        guard let oldBody = RevisionBody.readable(older.content) else {
            throw ContentWorkflowError.unsupported("revision \(older.id.raw) has no readable body")
        }
        guard let newBody = RevisionBody.readable(newer.content) else {
            throw ContentWorkflowError.unsupported("revision \(newer.id.raw) has no readable body")
        }
        switch BoundedTextDiff.evaluate(old: oldBody.text, new: newBody.text) {
        case .ready(let diff):
            return RevisionDiff(diff: diff, omittedFrom: oldBody.omittedFileCount, omittedTo: newBody.omittedFileCount)
        case .tooLarge(let limit):
            throw ContentWorkflowError.diffTooLarge(limitLabel(limit))
        case .canceled:
            throw CancellationError()
        }
    }

    public static func promptDocument(_ value: JSONValue) throws -> (body: String, variables: [VariableDraft]) {
        let data = try JSONEncoder().encode(value)
        let prompt: PromptContent
        do {
            prompt = try JSONDecoder().decode(PromptContent.self, from: data)
        } catch {
            throw ContentWorkflowError.validation("content file is not prompt content")
        }
        let variables = prompt.variables.map {
            VariableDraft(name: $0.name, value: "", required: $0.required, detail: $0.description)
        }
        return (prompt.body, variables)
    }

    /// Literal substitution. A missing required name throws and does not return the partial text.
    public static func renderPrompt(body: String, variables: [VariableDraft], assignments: [String: String]) throws -> String {
        let declared = Set(variables.map(\.name))
        for name in assignments.keys where !declared.contains(name) {
            throw ContentWorkflowError.validation("unknown prompt variable \(name)")
        }
        let filled = variables.map { variable in
            VariableDraft(
                name: variable.name,
                value: assignments[variable.name] ?? variable.value,
                required: variable.required,
                detail: variable.detail
            )
        }
        let rendered = PromptText.render(body: body, variables: filled)
        if !rendered.missingRequired.isEmpty {
            throw ContentWorkflowError.missingVariables(rendered.missingRequired)
        }
        return rendered.text
    }

    public static func skillContent(directory: URL, slug: String) throws -> (JSONValue, SkillPackageDraft) {
        let draft = try LocalSkillDirectory.read(url: directory)
        let issues = SkillPackageIssues.collect(files: draft.files, slug: slug)
        if !issues.isEmpty {
            throw ContentWorkflowError.validation(issues.joined(separator: "\n"))
        }
        let content = try SkillRevisionContent.json(from: draft)
        try NativeContentDocument.validate(content, kind: "skill")
        return (content, draft)
    }

    private static func limitLabel(_ limit: BoundedTextDiff.Limit) -> String {
        switch limit {
        case .inputBytes: return "diff exceeds the input byte limit"
        case .lineCount: return "diff exceeds the line limit"
        case .residualProduct: return "diff exceeds the change-size limit"
        }
    }
}

public struct RevisionDiff: Sendable {
    public var diff: TextDiff
    public var omittedFrom: Int
    public var omittedTo: Int

    public init(diff: TextDiff, omittedFrom: Int, omittedTo: Int) {
        self.diff = diff
        self.omittedFrom = omittedFrom
        self.omittedTo = omittedTo
    }
}

public enum NativeContentDocument {
    public static let maximumBytes = SkillPackageLimits.maxPackageBytes

    public static func json(from data: Data, kind: String) throws -> JSONValue {
        if data.count > maximumBytes { throw ContentWorkflowError.validation("content file is too large") }
        let value: JSONValue
        do {
            value = try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw ContentWorkflowError.validation("content file is not JSON")
        }
        try validate(value, kind: kind)
        return value
    }

    public static func validate(_ value: JSONValue, kind: String) throws {
        let data: Data
        do {
            data = try JSONEncoder().encode(value)
        } catch {
            throw ContentWorkflowError.validation("content file is not JSON")
        }
        do {
            switch kind {
            case "command":
                _ = try JSONDecoder().decode(CommandContentRequest.self, from: data)
            case "skill":
                _ = try JSONDecoder().decode(SkillContentRequest.self, from: data)
            case "prompt":
                _ = try JSONDecoder().decode(PromptContent.self, from: data)
            case "rule":
                _ = try JSONDecoder().decode(RuleContentRequest.self, from: data)
            default:
                throw ContentWorkflowError.validation("kind must be command, skill, prompt, or rule")
            }
        } catch let error as ContentWorkflowError {
            throw error
        } catch {
            throw ContentWorkflowError.validation("content does not match \(kind)")
        }
    }
}

public enum BoundedUTF8File {
    public static func data(at url: URL, maximumBytes: Int) throws -> Data {
        var info = stat()
        let listed = url.path.withCString { lstat($0, &info) }
        if listed != 0 { throw ContentWorkflowError.validation("content file is missing") }
        let kind = mode_t(info.st_mode) & S_IFMT
        if kind == S_IFLNK || kind != S_IFREG {
            throw ContentWorkflowError.validation("content file must be a regular file")
        }
        if info.st_size < 0 || info.st_size > maximumBytes {
            throw ContentWorkflowError.validation("content file is too large")
        }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 { throw ContentWorkflowError.validation("content file could not be read") }
        defer { _ = close(fd) }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count == 0 { break }
            if count < 0 { throw ContentWorkflowError.validation("content file could not be read") }
            data.append(buffer, count: count)
            if data.count > maximumBytes { throw ContentWorkflowError.validation("content file is too large") }
        }
        return data
    }
}

public enum ExplicitTextOutput {
    public static func write(_ text: String, to url: URL, overwrite: Bool) throws {
        var info = stat()
        let listed = url.path.withCString { lstat($0, &info) }
        if listed == 0 {
            let kind = mode_t(info.st_mode) & S_IFMT
            if kind == S_IFLNK || kind != S_IFREG {
                throw ContentWorkflowError.outputRefused("output is not a regular file")
            }
            if !overwrite { throw ContentWorkflowError.outputRefused("output already exists") }
        }
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(".ah-output-\(UUID().uuidString)")
        do {
            try Data(text.utf8).write(to: temporary, options: .atomic)
            if overwrite && FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            try FileManager.default.moveItem(at: temporary, to: url)
        } catch let error as ContentWorkflowError {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw ContentWorkflowError.outputRefused("output could not be written")
        }
    }
}
