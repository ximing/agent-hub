import Darwin
import Foundation

/// Frozen intake model for a skill directory. Implementations may fill function
/// bodies, but the public names and cases stay stable.
public enum SkillPackageLimits {
    public static let maxFiles = 200
    public static let maxFileBytes = 1_048_576
    public static let maxPackageBytes = 8_388_608
}

public enum SkillIntakeError: Error, Equatable, Sendable {
    case missingSkillMarkdown
    case skillMarkdownNotAtPackageRoot
    case invalidRelativePath(String)
    case notUTF8(path: String)
    case symlinkRejected(path: String)
    case carriageReturn(path: String)
    case emptyPackage
    case fileTooLarge(path: String, byteLength: Int)
    case packageTooLarge(byteLength: Int)
    case tooManyFiles(count: Int)
    case invalidGitHubURL(String)
    case gitHubPathMissing
    case unsupportedGitRef(String)
    case frontmatterInvalid(String)
    case nameMismatch(frontmatter: String, slug: String)
    case emptyDescription
    case cannotRemoveSkillMarkdown
    case transport(String)
}

extension SkillIntakeError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .missingSkillMarkdown:
            return "所选目录不是技能根：根上没有 SKILL.md。"
        case .skillMarkdownNotAtPackageRoot:
            return "只有技能根上的 SKILL.md 有效，嵌套文件不能充当技能根。"
        case .invalidRelativePath(let path):
            return "相对路径不合法：\(path)"
        case .notUTF8(let path):
            return "文件不是 UTF-8 文本：\(path)"
        case .symlinkRejected(let path):
            return "拒绝符号链接：\(path)"
        case .carriageReturn(let path):
            return "文件含有 CR，Skill 包只接受 LF：\(path)"
        case .emptyPackage:
            return "技能包里没有文件。"
        case .fileTooLarge(let path, let byteLength):
            return "文件超过 1 MiB：\(path)（\(byteLength) 字节）"
        case .packageTooLarge(let byteLength):
            return "技能包超过 8 MiB（\(byteLength) 字节）。"
        case .tooManyFiles(let count):
            return "技能包超过 200 个文件（\(count)）。"
        case .invalidGitHubURL(let raw):
            return "不是可导入的 GitHub 技能链接：\(raw)"
        case .gitHubPathMissing:
            return "GitHub 链接里没有技能目录。"
        case .unsupportedGitRef(let ref):
            return "这次只接受不含斜杠的 Git ref：\(ref)"
        case .frontmatterInvalid(let message):
            return "SKILL.md frontmatter 不合法：\(message)"
        case .nameMismatch(let frontmatter, let slug):
            return "SKILL.md 的 name（\(frontmatter)）必须等于 slug（\(slug)）。"
        case .emptyDescription:
            return "SKILL.md 的 description 不能为空。"
        case .cannotRemoveSkillMarkdown:
            return "不能删除根上的 SKILL.md。"
        case .transport(let message):
            return message
        }
    }
}

public struct SkillPackageFile: Equatable, Sendable {
    public var relativePath: String
    public var text: String
    public var mediaType: String
    public var executable: Bool

    public init(relativePath: String, text: String, mediaType: String, executable: Bool) {
        self.relativePath = relativePath
        self.text = text
        self.mediaType = mediaType
        self.executable = executable
    }

    public var byteLength: Int { text.utf8.count }
}

public struct SkillPackageDraft: Equatable, Sendable {
    public var suggestedSlug: String
    public var description: String
    public var files: [SkillPackageFile]

    public init(suggestedSlug: String, description: String, files: [SkillPackageFile]) {
        self.suggestedSlug = suggestedSlug
        self.description = description
        self.files = files
    }

    public func file(_ relativePath: String) -> SkillPackageFile? {
        files.first { $0.relativePath == relativePath }
    }
}

public struct GitHubSkillLocation: Equatable, Sendable {
    public var owner: String
    public var repo: String
    public var ref: String
    public var directory: String

    public init(owner: String, repo: String, ref: String, directory: String) {
        self.owner = owner
        self.repo = repo
        self.ref = ref
        self.directory = directory
    }
}

public struct GitHubTreeEntry: Equatable, Sendable {
    public var path: String
    public var mode: String
    public var type: String

    public init(path: String, mode: String, type: String) {
        self.path = path
        self.mode = mode
        self.type = type
    }
}

public protocol GitHubRepositorySource: Sendable {
    func tree(owner: String, repo: String, ref: String) async throws -> [GitHubTreeEntry]
    func blobText(owner: String, repo: String, ref: String, path: String) async throws -> String
}

public protocol SkillPackageImporting: Sendable {
    func readLocalDirectory(url: URL) throws -> SkillPackageDraft
    func importGitHub(urlString: String) async throws -> SkillPackageDraft
}

public struct SkillFrontmatter: Equatable, Sendable {
    public var name: String?
    public var description: String?
    public var disableModelInvocation: Bool?
    public var body: String
    public var issues: [String]

    public init(
        name: String?,
        description: String?,
        disableModelInvocation: Bool?,
        body: String,
        issues: [String]
    ) {
        self.name = name
        self.description = description
        self.disableModelInvocation = disableModelInvocation
        self.body = body
        self.issues = issues
    }
}

public enum LocalSkillDirectory {
    public static func read(url: URL) throws -> SkillPackageDraft {
        let rootInfo = try skillLstat(url)
        switch posixKind(rootInfo.st_mode) {
        case "symlink":
            let name = url.lastPathComponent
            throw SkillIntakeError.symlinkRejected(path: name.isEmpty ? "." : name)
        case "directory":
            break
        default:
            throw SkillIntakeError.transport("not a directory")
        }
        let collected = try collectSkillFiles(root: url)
        guard collected.contains(where: { $0.relativePath == "SKILL.md" }) else {
            throw SkillIntakeError.missingSkillMarkdown
        }
        if collected.count > SkillPackageLimits.maxFiles {
            throw SkillIntakeError.tooManyFiles(count: collected.count)
        }
        let declaredTotal = collected.reduce(Int64(0)) { $0 + Int64($1.byteLength) }
        if declaredTotal > Int64(SkillPackageLimits.maxPackageBytes) {
            throw SkillIntakeError.packageTooLarge(byteLength: skillIntLength(declaredTotal))
        }
        var files: [SkillPackageFile] = []
        files.reserveCapacity(collected.count)
        var total = 0
        for item in collected {
            let data = try readSkillBytes(item.url, relativePath: item.relativePath)
            if data.count > SkillPackageLimits.maxFileBytes {
                throw SkillIntakeError.fileTooLarge(path: item.relativePath, byteLength: data.count)
            }
            guard let text = String(data: data, encoding: .utf8) else {
                throw SkillIntakeError.notUTF8(path: item.relativePath)
            }
            if data.contains(0x0D) {
                throw SkillIntakeError.carriageReturn(path: item.relativePath)
            }
            total += data.count
            if total > SkillPackageLimits.maxPackageBytes {
                throw SkillIntakeError.packageTooLarge(byteLength: total)
            }
            files.append(SkillPackageFile(
                relativePath: item.relativePath,
                text: text,
                mediaType: skillMediaType(item.relativePath),
                executable: item.executable
            ))
        }
        return makeSkillDraft(directoryName: url.lastPathComponent, files: files)
    }
}

public enum GitHubSkillURLParser {
    public static func parse(_ raw: String) -> Result<GitHubSkillLocation, SkillIntakeError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = components.host?.lowercased(),
              host == "github.com" || host == "www.github.com"
        else {
            return .failure(.invalidGitHubURL(trimmed))
        }
        let parts = components.path.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        guard parts.count >= 4, parts[2] == "blob" || parts[2] == "tree" else {
            return .failure(.invalidGitHubURL(trimmed))
        }
        let owner = parts[0]
        let repo = parts[1].hasSuffix(".git") ? String(parts[1].dropLast(4)) : parts[1]
        let ref = parts[3]
        guard !ref.contains("/") else { return .failure(.unsupportedGitRef(ref)) }
        var pathParts = Array(parts.dropFirst(4))
        if pathParts.last == "SKILL.md" {
            pathParts.removeLast()
        }
        guard !pathParts.isEmpty else { return .failure(.gitHubPathMissing) }
        return .success(GitHubSkillLocation(
            owner: owner,
            repo: repo,
            ref: ref,
            directory: pathParts.joined(separator: "/")
        ))
    }
}

public enum GitHubSkillImporter {
    public static func importPackage(
        urlString: String,
        source: any GitHubRepositorySource
    ) async throws -> SkillPackageDraft {
        let location = try GitHubSkillURLParser.parse(urlString).get()
        let entries = try await source.tree(owner: location.owner, repo: location.repo, ref: location.ref)
        let selected = try selectGitHubBlobs(entries, directory: location.directory)
        guard selected.contains(where: { $0.relativePath == "SKILL.md" }) else {
            throw SkillIntakeError.missingSkillMarkdown
        }
        if selected.count > SkillPackageLimits.maxFiles {
            throw SkillIntakeError.tooManyFiles(count: selected.count)
        }
        var files: [SkillPackageFile] = []
        files.reserveCapacity(selected.count)
        var total = 0
        for item in selected {
            let text = try await source.blobText(
                owner: location.owner,
                repo: location.repo,
                ref: location.ref,
                path: item.repoPath
            )
            let byteLength = text.utf8.count
            if byteLength > SkillPackageLimits.maxFileBytes {
                throw SkillIntakeError.fileTooLarge(path: item.relativePath, byteLength: byteLength)
            }
            if text.unicodeScalars.contains(where: { $0.value == 0x0D }) {
                throw SkillIntakeError.carriageReturn(path: item.relativePath)
            }
            total += byteLength
            if total > SkillPackageLimits.maxPackageBytes {
                throw SkillIntakeError.packageTooLarge(byteLength: total)
            }
            files.append(SkillPackageFile(
                relativePath: item.relativePath,
                text: text,
                mediaType: skillMediaType(item.relativePath),
                executable: item.executable
            ))
        }
        return makeSkillDraft(directoryName: skillDirectoryName(location.directory), files: files)
    }
}

public struct GitHubHTTPSRepositorySource: GitHubRepositorySource {
    private let apiTransport: any BoundedHTTPTransport
    private let rawTransport: any BoundedHTTPTransport
    private let bearerToken: String?

    public init(
        apiTransport: (any BoundedHTTPTransport)? = nil,
        rawTransport: (any BoundedHTTPTransport)? = nil,
        bearerToken: String? = nil
    ) {
        let normalizedToken = bearerToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeToken = (normalizedToken?.isEmpty == false) ? normalizedToken : nil
        self.bearerToken = activeToken
        self.apiTransport = apiTransport ?? NetworkSessionFactory.makeBoundedTransport(
            purpose: activeToken == nil ? .gitHubAPI : .gitHubAuthenticatedAPI
        )
        self.rawTransport = rawTransport ?? NetworkSessionFactory.makeBoundedTransport(purpose: .gitHubRaw)
    }

    public func tree(owner: String, repo: String, ref: String) async throws -> [GitHubTreeEntry] {
        let url = try githubURL(
            host: "api.github.com",
            segments: ["repos", owner, repo, "git", "trees", ref],
            queryItems: [URLQueryItem(name: "recursive", value: "1")]
        )
        let result = try await apiTransport.read(
            githubRequest(url, accept: "application/vnd.github+json", bearerToken: bearerToken),
            budget: .gitHubTree
        )
        let (data, http) = (result.data, result.response)
        guard http.statusCode == 200 else {
            throw githubStatusError(kind: "tree", response: http, data: data)
        }
        let decoded: GitHubTreeResponse
        do {
            decoded = try JSONDecoder().decode(GitHubTreeResponse.self, from: data)
        } catch {
            throw SkillIntakeError.transport("GitHub tree response was not a tree")
        }
        if decoded.truncated == true {
            throw SkillIntakeError.transport("GitHub tree is truncated")
        }
        return decoded.tree.map { GitHubTreeEntry(path: $0.path, mode: $0.mode, type: $0.type) }
    }

    public func blobText(owner: String, repo: String, ref: String, path: String) async throws -> String {
        let result: BoundedHTTPResponse
        if let bearerToken {
            let segments = ["repos", owner, repo, "contents"] + path.split(separator: "/").map(String.init)
            let url = try githubURL(
                host: "api.github.com",
                segments: segments,
                queryItems: [URLQueryItem(name: "ref", value: ref)]
            )
            result = try await apiTransport.read(
                githubRequest(url, accept: "application/vnd.github.raw+json", bearerToken: bearerToken),
                budget: .gitHubBlob
            )
        } else {
            let segments = [owner, repo, ref] + path.split(separator: "/").map(String.init)
            let url = try githubURL(host: "raw.githubusercontent.com", segments: segments, queryItems: [])
            result = try await rawTransport.read(
                githubRequest(url, accept: "*/*", bearerToken: nil),
                budget: .gitHubBlob
            )
        }
        let (data, http) = (result.data, result.response)
        guard http.statusCode == 200 else {
            throw githubStatusError(kind: "blob", response: http, data: data)
        }
        if data.count > SkillPackageLimits.maxFileBytes {
            throw SkillIntakeError.fileTooLarge(path: path, byteLength: data.count)
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw SkillIntakeError.notUTF8(path: path)
        }
        return text
    }
}

public struct LiveSkillPackageImporter: SkillPackageImporting {
    private let tokenProvider: @Sendable () async -> String?

    public init(tokenProvider: @escaping @Sendable () async -> String? = { nil }) {
        self.tokenProvider = tokenProvider
    }

    public func readLocalDirectory(url: URL) throws -> SkillPackageDraft {
        try LocalSkillDirectory.read(url: url)
    }

    public func importGitHub(urlString: String) async throws -> SkillPackageDraft {
        let token = await tokenProvider()
        return try await GitHubSkillImporter.importPackage(
            urlString: urlString,
            source: GitHubHTTPSRepositorySource(bearerToken: token)
        )
    }
}

public enum SkillFrontmatterParser {
    public static func parse(_ markdown: String) -> SkillFrontmatter {
        let split = splitSkillFrontmatter(markdown)
        if markdown.unicodeScalars.contains(where: { $0.value == 0x0D || $0.value == 0 }) {
            return SkillFrontmatter(
                name: nil,
                description: nil,
                disableModelInvocation: nil,
                body: split?.body ?? markdown,
                issues: ["YAML frontmatter contains CR or NUL"]
            )
        }
        guard markdown.hasPrefix("---\n") else {
            return SkillFrontmatter(
                name: nil,
                description: nil,
                disableModelInvocation: nil,
                body: markdown,
                issues: ["YAML frontmatter must open with ---"]
            )
        }
        guard let split else {
            return SkillFrontmatter(
                name: nil,
                description: nil,
                disableModelInvocation: nil,
                body: markdown,
                issues: ["YAML frontmatter is not closed"]
            )
        }
        let parsed = parseFrontmatterHead(split.head)
        return SkillFrontmatter(
            name: parsed.name,
            description: parsed.description,
            disableModelInvocation: parsed.disableModelInvocation,
            body: split.body,
            issues: parsed.issues
        )
    }
}

/// Structural checks shared by editing and draft preview. Frontmatter remains
/// separately parseable so an unfinished SKILL.md can be kept and repaired.
public enum SkillPackageValidation {
    /// Diagnostics are ordered: root, count, files in draft order, total bytes.
    public static func validateDraft(_ draft: SkillPackageDraft) -> [SkillIntakeError] {
        guard !draft.files.isEmpty else { return [.emptyPackage] }
        var issues: [SkillIntakeError] = []
        if draft.file("SKILL.md") == nil {
            issues.append(.missingSkillMarkdown)
        }
        if draft.files.count > SkillPackageLimits.maxFiles {
            issues.append(.tooManyFiles(count: draft.files.count))
        }
        var seen = Set<String>()
        var total: Int64 = 0
        for file in draft.files {
            do {
                try validateSkillRelativePath(file.relativePath)
            } catch {
                issues.append(.invalidRelativePath(file.relativePath))
            }
            if !seen.insert(file.relativePath).inserted {
                issues.append(.invalidRelativePath(file.relativePath))
            }
            if file.text.unicodeScalars.contains(where: { $0.value == 0 }) {
                issues.append(.notUTF8(path: file.relativePath))
            }
            if file.text.unicodeScalars.contains(where: { $0.value == 0x0D }) {
                issues.append(.carriageReturn(path: file.relativePath))
            }
            let byteLength = file.byteLength
            if byteLength > SkillPackageLimits.maxFileBytes {
                issues.append(.fileTooLarge(path: file.relativePath, byteLength: byteLength))
            }
            total += Int64(byteLength)
        }
        if total > Int64(SkillPackageLimits.maxPackageBytes) {
            issues.append(.packageTooLarge(byteLength: skillIntLength(total)))
        }
        return issues
    }
}

public enum SkillPackageEditor {
    public static func manualDraft(slug: String, description: String) -> SkillPackageDraft {
        let safeSlug = slug.isEmpty ? "new-skill" : slug
        let safeDescription = description.isEmpty ? "Agent Hub Skill" : description
        let text = manualTemplate(slug: safeSlug, description: safeDescription)
        return SkillPackageDraft(
            suggestedSlug: safeSlug,
            description: safeDescription,
            files: [
                SkillPackageFile(
                    relativePath: "SKILL.md",
                    text: text,
                    mediaType: "text/markdown",
                    executable: false
                ),
            ]
        )
    }

    public static func manualTemplate(slug: String, description: String) -> String {
        let singleLine = description
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        let quoted = singleLine
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "---\nname: \(slug)\ndescription: \"\(quoted)\"\n---\n\nDescribe when and how to use this Skill.\n"
    }

    public static func replacingFile(
        _ draft: SkillPackageDraft,
        relativePath: String,
        text: String
    ) throws -> SkillPackageDraft {
        try validateSkillRelativePath(relativePath)
        guard let index = draft.files.firstIndex(where: { $0.relativePath == relativePath }) else {
            throw SkillIntakeError.invalidRelativePath(relativePath)
        }
        var updated = draft
        updated.files[index].text = text
        return try validated(updated)
    }

    public static func addingFile(
        _ draft: SkillPackageDraft,
        relativePath: String,
        text: String,
        executable: Bool
    ) throws -> SkillPackageDraft {
        try validateSkillRelativePath(relativePath)
        if draft.files.contains(where: { $0.relativePath == relativePath }) {
            throw SkillIntakeError.invalidRelativePath(relativePath)
        }
        var updated = draft
        updated.files.append(SkillPackageFile(
            relativePath: relativePath,
            text: text,
            mediaType: skillMediaType(relativePath),
            executable: executable
        ))
        updated.files.sort { $0.relativePath < $1.relativePath }
        return try validated(updated)
    }

    public static func removingFile(
        _ draft: SkillPackageDraft,
        relativePath: String
    ) throws -> SkillPackageDraft {
        if relativePath == "SKILL.md" {
            throw SkillIntakeError.cannotRemoveSkillMarkdown
        }
        guard draft.files.contains(where: { $0.relativePath == relativePath }) else {
            throw SkillIntakeError.invalidRelativePath(relativePath)
        }
        var updated = draft
        updated.files.removeAll { $0.relativePath == relativePath }
        // Allow an old invalid draft to be repaired one removal at a time.
        return updated
    }

    public static func settingExecutable(
        _ draft: SkillPackageDraft,
        relativePath: String,
        executable: Bool
    ) throws -> SkillPackageDraft {
        guard let index = draft.files.firstIndex(where: { $0.relativePath == relativePath }) else {
            throw SkillIntakeError.invalidRelativePath(relativePath)
        }
        var updated = draft
        updated.files[index].executable = executable
        return updated
    }

    private static func validated(_ draft: SkillPackageDraft) throws -> SkillPackageDraft {
        if let error = SkillPackageValidation.validateDraft(draft).first {
            throw error
        }
        return draft
    }
}

private struct SkillCollectedFile {
    var relativePath: String
    var url: URL
    var byteLength: Int
    var executable: Bool
}

private struct GitHubSkillBlob {
    var relativePath: String
    var repoPath: String
    var executable: Bool
}

private struct GitHubTreeResponse: Decodable {
    var tree: [GitHubTreeNode]
    var truncated: Bool?
}

private struct GitHubTreeNode: Decodable {
    var path: String
    var mode: String
    var type: String
}

private struct ParsedSkillHead {
    var name: String?
    var description: String?
    var disableModelInvocation: Bool?
    var issues: [String]
}

private enum SkillYAMLScalar {
    case string(String)
    case bool(Bool)
}

private enum SkillParse<Value> {
    case success(Value)
    case failure(String)
}

private struct SkillBlockStyle {
    var folded: Bool
    var strip: Bool
}

private struct SkillBlockParse {
    var value: String?
    var next: Int
    var issue: String?
}

private func makeSkillDraft(directoryName: String, files: [SkillPackageFile]) -> SkillPackageDraft {
    let sorted = files.sorted { $0.relativePath < $1.relativePath }
    guard let skill = sorted.first(where: { $0.relativePath == "SKILL.md" }) else {
        return SkillPackageDraft(suggestedSlug: directoryName, description: "", files: sorted)
    }
    let parsed = SkillFrontmatterParser.parse(skill.text)
    let description = parsed.description ?? ""
    if parsed.issues.isEmpty,
       let name = parsed.name,
       isSkillSlug(name),
       !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return SkillPackageDraft(suggestedSlug: name, description: description, files: sorted)
    }
    return SkillPackageDraft(suggestedSlug: directoryName, description: "", files: sorted)
}

private func isSkillSlug(_ value: String) -> Bool {
    var sawCharacter = false
    var pendingHyphen = false
    for scalar in value.unicodeScalars {
        if scalar == "-" {
            if !sawCharacter || pendingHyphen { return false }
            pendingHyphen = true
            continue
        }
        let code = scalar.value
        let isDigit = code >= 48 && code <= 57
        let isLower = code >= 97 && code <= 122
        if !isDigit && !isLower { return false }
        sawCharacter = true
        pendingHyphen = false
    }
    return sawCharacter && !pendingHyphen
}

private func skillDirectoryName(_ directory: String) -> String {
    directory.split(separator: "/").last.map(String.init) ?? directory
}

private func skillMediaType(_ relativePath: String) -> String {
    switch URL(fileURLWithPath: relativePath).pathExtension.lowercased() {
    case "md":
        return "text/markdown"
    case "txt":
        return "text/plain"
    case "sh":
        return "text/x-shellscript"
    case "py":
        return "text/x-python"
    case "js", "mjs":
        return "text/javascript"
    case "json":
        return "application/json"
    default:
        return "text/plain"
    }
}

private func skillIntLength(_ value: Int64) -> Int {
    value > Int64(Int.max) ? Int.max : Int(value)
}

private func validateSkillRelativePath(_ path: String) throws {
    let scalars = path.unicodeScalars
    let first = scalars.first?.value ?? 0
    let hasDrivePrefix = ((65...90).contains(first) || (97...122).contains(first))
        && scalars.dropFirst().first?.value == 58
    if unsafeRelative(path) || hasDrivePrefix || path.split(separator: "/").contains(".") {
        throw SkillIntakeError.invalidRelativePath(path)
    }
}

private func collectSkillFiles(root: URL) throws -> [SkillCollectedFile] {
    var collected: [SkillCollectedFile] = []
    try walkSkillDirectory(root, prefix: "", into: &collected)
    return collected
}

private func walkSkillDirectory(_ directory: URL, prefix: String, into collected: inout [SkillCollectedFile]) throws {
    let children: [URL]
    do {
        children = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: []
        )
    } catch {
        throw SkillIntakeError.transport(error.localizedDescription)
    }
    for child in children {
        let name = child.lastPathComponent
        if name.isEmpty || name == "." || name == ".." { continue }
        let relative = prefix.isEmpty ? name : "\(prefix)/\(name)"
        let info = try skillLstat(child)
        switch posixKind(info.st_mode) {
        case "symlink":
            throw SkillIntakeError.symlinkRejected(path: relative)
        case "directory":
            try walkSkillDirectory(child, prefix: relative, into: &collected)
        case "file":
            if name == ".DS_Store" { continue }
            try validateSkillRelativePath(relative)
            if info.st_size < 0 || info.st_size > Int64(SkillPackageLimits.maxFileBytes) {
                let reported = info.st_size < 0 ? 0 : info.st_size
                throw SkillIntakeError.fileTooLarge(path: relative, byteLength: skillIntLength(reported))
            }
            collected.append(SkillCollectedFile(
                relativePath: relative,
                url: child,
                byteLength: Int(info.st_size),
                executable: (info.st_mode & 0o111) != 0
            ))
        default:
            throw SkillIntakeError.transport("unsupported file: \(relative)")
        }
    }
}

private func skillLstat(_ url: URL) throws -> stat {
    var info = stat()
    let rc = url.withUnsafeFileSystemRepresentation { pointer -> Int32 in
        guard let pointer else { return -1 }
        return Darwin.lstat(pointer, &info)
    }
    if rc != 0 {
        throw SkillIntakeError.transport("lstat failed: \(String(cString: strerror(errno)))")
    }
    return info
}

private func readSkillBytes(_ url: URL, relativePath: String) throws -> Data {
    let fd = url.withUnsafeFileSystemRepresentation { pointer -> Int32 in
        guard let pointer else { return -1 }
        return Darwin.open(pointer, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    }
    if fd < 0 {
        if errno == ELOOP {
            throw SkillIntakeError.symlinkRejected(path: relativePath)
        }
        throw SkillIntakeError.transport("open \(relativePath): \(String(cString: strerror(errno)))")
    }
    defer { _ = Darwin.close(fd) }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
        let count = buffer.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return -1 }
            return Darwin.read(fd, base, raw.count)
        }
        if count < 0 {
            if errno == EINTR { continue }
            throw SkillIntakeError.transport("read \(relativePath): \(String(cString: strerror(errno)))")
        }
        if count == 0 { break }
        if data.count + count > SkillPackageLimits.maxFileBytes {
            throw SkillIntakeError.fileTooLarge(path: relativePath, byteLength: data.count + count)
        }
        data.append(buffer, count: count)
    }
    return data
}

private func selectGitHubBlobs(_ entries: [GitHubTreeEntry], directory: String) throws -> [GitHubSkillBlob] {
    let prefix = directory.hasSuffix("/") ? directory : directory + "/"
    var selected: [GitHubSkillBlob] = []
    var seen = Set<String>()
    for entry in entries {
        guard entry.path.hasPrefix(prefix) else { continue }
        let relative = String(entry.path.dropFirst(prefix.count))
        if relative.isEmpty { continue }
        if entry.mode == "120000" {
            throw SkillIntakeError.symlinkRejected(path: relative)
        }
        if entry.type == "tree" || entry.mode == "040000" {
            continue
        }
        if entry.type != "blob" {
            throw SkillIntakeError.transport("unsupported git type \(entry.type) at \(relative)")
        }
        let executable: Bool
        switch entry.mode {
        case "100644":
            executable = false
        case "100755":
            executable = true
        default:
            throw SkillIntakeError.transport("unsupported git mode \(entry.mode) at \(relative)")
        }
        try validateSkillRelativePath(relative)
        if relative == ".DS_Store" || relative.hasSuffix("/.DS_Store") {
            continue
        }
        if !seen.insert(relative).inserted {
            throw SkillIntakeError.invalidRelativePath(relative)
        }
        selected.append(GitHubSkillBlob(relativePath: relative, repoPath: entry.path, executable: executable))
    }
    return selected.sorted { $0.relativePath < $1.relativePath }
}

private func githubURL(host: String, segments: [String], queryItems: [URLQueryItem]) throws -> URL {
    var components = URLComponents()
    components.scheme = "https"
    components.host = host
    components.path = "/" + segments.joined(separator: "/")
    if !queryItems.isEmpty {
        components.queryItems = queryItems
    }
    guard let url = components.url else {
        throw SkillIntakeError.transport("invalid GitHub URL")
    }
    return url
}

private func githubRequest(_ url: URL, accept: String, bearerToken: String?) -> URLRequest {
    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    request.setValue("AgentHub", forHTTPHeaderField: "User-Agent")
    request.setValue(accept, forHTTPHeaderField: "Accept")
    if let bearerToken, !bearerToken.isEmpty {
        request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
    }
    return request
}

private func githubStatusError(kind: String, response: HTTPURLResponse, data: Data) -> GitHubHTTPError {
    var message = "GitHub \(kind) request failed with status \(response.statusCode)"
    if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       let apiMessage = object["message"] as? String {
        let trimmed = apiMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let limited = trimmed.count > 300 ? String(trimmed.prefix(300)) : trimmed
            message += ": \(limited)"
        }
    }
    return GitHubHTTPError(
        status: response.statusCode, message: message,
        retryAfter: response.value(forHTTPHeaderField: "Retry-After"),
        rateLimitRemaining: response.value(forHTTPHeaderField: "X-RateLimit-Remaining"),
        rateLimitReset: response.value(forHTTPHeaderField: "X-RateLimit-Reset")
    )
}

private func splitSkillFrontmatter(_ markdown: String) -> (head: String, body: String)? {
    guard markdown.hasPrefix("---\n") else { return nil }
    let rest = String(markdown.dropFirst(4))
    if let range = rest.range(of: "\n---\n") {
        return (String(rest[..<range.lowerBound]), String(rest[range.upperBound...]))
    }
    if rest.hasSuffix("\n---") {
        return (String(rest.dropLast(4)), "")
    }
    return nil
}

private func parseFrontmatterHead(_ head: String) -> ParsedSkillHead {
    let lines = head.isEmpty ? [] : head.components(separatedBy: "\n")
    var name: String?
    var description: String?
    var disable: Bool?
    var issues: [String] = []
    var seen = Set<String>()
    var index = 0
    while index < lines.count {
        let line = lines[index]
        if line.contains("\t") {
            issues.append("YAML frontmatter contains a tab")
            index += 1
            continue
        }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed.hasPrefix("#") {
            index += 1
            continue
        }
        if line.hasPrefix("  - ") {
            issues.append("YAML list item has no key")
            index += 1
            continue
        }
        if line.hasPrefix(" ") || line.hasPrefix("-") {
            issues.append("YAML frontmatter line is not a key")
            index += 1
            continue
        }
        guard let keyLine = parseKeyLine(line) else {
            issues.append("YAML key is not accepted")
            index += 1
            continue
        }
        let duplicate = seen.contains(keyLine.key)
        if duplicate {
            issues.append("YAML frontmatter repeats a key")
        } else {
            seen.insert(keyLine.key)
        }
        let isCoreKey = ["name", "description", "disable-model-invocation"].contains(keyLine.key)
        if keyLine.raw == nil || !isCoreKey {
            index += 1
            if isCoreKey {
                var failed = false
                while index < lines.count, lines[index].hasPrefix("  - ") {
                    switch parseScalar(String(lines[index].dropFirst(4))) {
                    case .success(.string):
                        break
                    case .success(.bool):
                        issues.append("YAML list items must be strings")
                        failed = true
                    case .failure(let message):
                        issues.append(message)
                        failed = true
                    }
                    index += 1
                    if failed { break }
                }
                while index < lines.count, lines[index].hasPrefix(" ") {
                    index += 1
                }
                if !duplicate {
                    assignNonScalarKey(keyLine.key, issues: &issues)
                }
            } else {
                // This extracts installation fields, rather than decoding every YAML value.
                // Preserve opaque extensions such as `tag: [PR, CI]`, inline metadata maps,
                // and indented maps/lists without applying scalar rules to their contents.
                while index < lines.count {
                    let nested = lines[index]
                    if nested.contains("\t") {
                        issues.append("YAML frontmatter contains a tab")
                        index += 1
                        break
                    }
                    let nestedTrimmed = nested.trimmingCharacters(in: .whitespaces)
                    if nestedTrimmed.isEmpty || nestedTrimmed.hasPrefix("#") {
                        index += 1
                        continue
                    }
                    if nested.hasPrefix(" ") || nested.hasPrefix("- ") {
                        index += 1
                        continue
                    }
                    break
                }
            }
            continue
        }
        let raw = keyLine.raw ?? ""
        if let style = blockStyle(of: raw) {
            let block = readBlock(lines: lines, start: index + 1, style: style)
            if let issue = block.issue {
                issues.append(issue)
            }
            if !duplicate, let value = block.value {
                assignScalar(
                    key: keyLine.key,
                    scalar: .string(value),
                    name: &name,
                    description: &description,
                    disable: &disable,
                    issues: &issues
                )
            }
            index = block.next
            continue
        }
        var scalarRaw = raw
        if keyLine.key == "description", !raw.hasPrefix("\""), !raw.hasPrefix("'") {
            while index + 1 < lines.count, lines[index + 1].hasPrefix(" ") {
                let continuation = lines[index + 1].trimmingCharacters(in: .whitespaces)
                if continuation.contains("\t") {
                    issues.append("YAML frontmatter contains a tab")
                    index += 1
                    break
                }
                guard case .success(.string) = parseScalar(continuation) else { break }
                scalarRaw += " " + continuation
                index += 1
            }
        }
        switch parseScalar(scalarRaw) {
        case .success(let scalar):
            if !duplicate {
                assignScalar(
                    key: keyLine.key,
                    scalar: scalar,
                    name: &name,
                    description: &description,
                    disable: &disable,
                    issues: &issues
                )
            }
        case .failure(let message):
            issues.append(message)
        }
        index += 1
    }
    return ParsedSkillHead(
        name: name,
        description: description,
        disableModelInvocation: disable,
        issues: issues
    )
}

private func assignNonScalarKey(_ key: String, issues: inout [String]) {
    switch key {
    case "name", "description":
        issues.append("YAML scalar is not a string")
    case "disable-model-invocation":
        issues.append("SKILL.md disable-model-invocation must be a YAML boolean when present")
    default:
        break
    }
}

private func assignScalar(
    key: String,
    scalar: SkillYAMLScalar,
    name: inout String?,
    description: inout String?,
    disable: inout Bool?,
    issues: inout [String]
) {
    switch (key, scalar) {
    case ("name", .string(let value)):
        name = value
    case ("description", .string(let value)):
        description = value
        if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issues.append("description is empty")
        }
    case ("disable-model-invocation", .bool(let value)):
        disable = value
    case ("name", .bool), ("description", .bool):
        issues.append("YAML scalar is not a string")
    case ("disable-model-invocation", .string):
        issues.append("SKILL.md disable-model-invocation must be a YAML boolean when present")
    default:
        break
    }
}

private func parseKeyLine(_ line: String) -> (key: String, raw: String?)? {
    guard let colon = line.firstIndex(of: ":") else { return nil }
    let key = String(line[..<colon])
    guard isYAMLKey(key) else { return nil }
    let afterColon = line.index(after: colon)
    if afterColon == line.endIndex {
        return (key, nil)
    }
    guard line[afterColon] == " " else { return nil }
    return (key, String(line[line.index(after: afterColon)...]))
}

private func isYAMLKey(_ key: String) -> Bool {
    guard let first = key.unicodeScalars.first, isASCIILetter(first) else { return false }
    for scalar in key.unicodeScalars.dropFirst() {
        if isASCIILetter(scalar) || isASCIIDigit(scalar) || scalar == "_" || scalar == "-" {
            continue
        }
        return false
    }
    return true
}

private func isASCIILetter(_ scalar: Unicode.Scalar) -> Bool {
    (scalar.value >= 65 && scalar.value <= 90) || (scalar.value >= 97 && scalar.value <= 122)
}

private func isASCIIDigit(_ scalar: Unicode.Scalar) -> Bool {
    scalar.value >= 48 && scalar.value <= 57
}

private func blockStyle(of raw: String) -> SkillBlockStyle? {
    switch raw.trimmingCharacters(in: .whitespaces) {
    case ">":
        return SkillBlockStyle(folded: true, strip: false)
    case ">-":
        return SkillBlockStyle(folded: true, strip: true)
    case "|":
        return SkillBlockStyle(folded: false, strip: false)
    case "|-":
        return SkillBlockStyle(folded: false, strip: true)
    default:
        return nil
    }
}

private func readBlock(lines: [String], start: Int, style: SkillBlockStyle) -> SkillBlockParse {
    var index = start
    var collected: [String] = []
    while index < lines.count {
        let line = lines[index]
        if line.contains("\t") {
            return SkillBlockParse(value: nil, next: index + 1, issue: "YAML frontmatter contains a tab")
        }
        if !line.isEmpty && !line.hasPrefix(" ") {
            break
        }
        collected.append(line)
        index += 1
    }
    let rendered = renderBlock(collected, folded: style.folded, strip: style.strip)
    return SkillBlockParse(value: rendered.value, next: index, issue: rendered.issue)
}

private func renderBlock(_ lines: [String], folded: Bool, strip: Bool) -> (value: String?, issue: String?) {
    var base: Int?
    var stripped: [String] = []
    for line in lines {
        if line.allSatisfy({ $0 == " " }) {
            stripped.append("")
            continue
        }
        let indent = line.prefix(while: { $0 == " " }).count
        if indent <= 0 {
            return (nil, "YAML block scalar is not indented deeply enough")
        }
        if let base, indent < base {
            return (nil, "YAML block scalar is not indented deeply enough")
        }
        if base == nil {
            base = indent
        }
        stripped.append(String(line.dropFirst(base ?? indent)))
    }
    guard base != nil else {
        return ("", nil)
    }
    let text = folded ? foldScalar(stripped, strip: strip) : literalScalar(stripped, strip: strip)
    return (text, nil)
}

private func chompScalar(_ text: String, strip: Bool) -> String {
    var trimmed = text
    while trimmed.hasSuffix("\n") {
        trimmed.removeLast()
    }
    if strip || trimmed.isEmpty {
        return trimmed
    }
    return trimmed + "\n"
}

private func foldScalar(_ lines: [String], strip: Bool) -> String {
    var parts: [String] = []
    var buffer: [String] = []
    func flush() {
        if buffer.isEmpty { return }
        parts.append(buffer.joined(separator: " "))
        buffer.removeAll(keepingCapacity: true)
    }
    for line in lines {
        if line.isEmpty {
            flush()
            parts.append("\n")
        } else {
            buffer.append(line)
        }
    }
    flush()
    return chompScalar(parts.joined(), strip: strip)
}

private func literalScalar(_ lines: [String], strip: Bool) -> String {
    if lines.isEmpty { return "" }
    return chompScalar(lines.joined(separator: "\n") + "\n", strip: strip)
}

private func parseScalar(_ raw: String) -> SkillParse<SkillYAMLScalar> {
    if raw == "true" { return .success(.bool(true)) }
    if raw == "false" { return .success(.bool(false)) }
    if raw == "null" || raw == "~" || raw == "yes" || raw == "no" || raw == "on" || raw == "off" {
        return .failure("YAML scalar is not a legal boolean or string")
    }
    if raw.hasPrefix("\"") {
        switch parseDoubleQuoted(raw) {
        case .success(let value):
            return .success(.string(value))
        case .failure(let message):
            return .failure(message)
        }
    }
    if raw.hasPrefix("'") {
        switch parseSingleQuoted(raw) {
        case .success(let value):
            return .success(.string(value))
        case .failure(let message):
            return .failure(message)
        }
    }
    if let first = raw.first, "[]{}&*!|>%@".contains(first) {
        return .failure("YAML flow or tagged scalar is rejected")
    }
    // Leading "-", "?", ":", "," and "#" are YAML structure, not description text.
    // Other punctuation, including 「【」, is an ordinary plain-scalar character.
    if let first = raw.first, "-?:,#".contains(first) {
        return .failure("YAML plain scalar is rejected")
    }
    if raw.range(of: #":(?:[ \t]|\z)|[ \t]#"#, options: .regularExpression) != nil {
        return .failure("YAML plain scalar contains a mapping or comment indicator")
    }
    // Keep in sync with compiler/src/yaml.ts: Unicode text without controls or
    // line separators. Inside a plain scalar, punctuation is ordinary text
    // except for a mapping separator (`: `) or a comment (` #`).
    if raw.range(of: #"\A[\p{L}\p{M}\p{N}\p{P}\p{S} ]+\z"#, options: .regularExpression) == nil {
        return .failure("YAML plain scalar is rejected")
    }
    return .success(.string(raw))
}

private func parseDoubleQuoted(_ raw: String) -> SkillParse<String> {
    guard raw.count >= 2, raw.hasSuffix("\"") else {
        return .failure("YAML double-quoted string is not closed")
    }
    let chars = Array(raw)
    var out = ""
    var index = 1
    let end = chars.count - 1
    while index < end {
        let char = chars[index]
        if char == "\\" {
            let next = index + 1
            if next >= end {
                return .failure("YAML double-quoted escape is rejected")
            }
            switch chars[next] {
            case "\\":
                out.append("\\")
            case "\"":
                out.append("\"")
            case "n":
                out.append("\n")
            case "t":
                out.append("\t")
            case "r":
                out.append("\r")
            default:
                return .failure("YAML double-quoted escape is rejected")
            }
            index += 2
            continue
        }
        if char == "\"" {
            return .failure("YAML double-quoted string has a bare quote")
        }
        if char.unicodeScalars.contains(where: { $0.value < 0x20 }) {
            return .failure("YAML double-quoted string has a control character")
        }
        out.append(char)
        index += 1
    }
    return .success(out)
}

private func parseSingleQuoted(_ raw: String) -> SkillParse<String> {
    guard raw.count >= 2, raw.hasSuffix("'") else {
        return .failure("YAML single-quoted string is not closed")
    }
    let chars = Array(raw)
    var out = ""
    var index = 1
    let end = chars.count - 1
    while index < end {
        let char = chars[index]
        if char == "'" {
            if index + 1 >= end || chars[index + 1] != "'" {
                return .failure("YAML single-quoted string is not closed")
            }
            out.append("'")
            index += 2
            continue
        }
        out.append(char)
        index += 1
    }
    return .success(out)
}
