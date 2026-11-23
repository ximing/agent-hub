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
        throw SkillIntakeError.transport("LocalSkillDirectory.read is not implemented")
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
        _ = urlString
        _ = source
        throw SkillIntakeError.transport("GitHubSkillImporter.importPackage is not implemented")
    }
}

public struct GitHubHTTPSRepositorySource: GitHubRepositorySource {
    public init() {}

    public func tree(owner: String, repo: String, ref: String) async throws -> [GitHubTreeEntry] {
        _ = (owner, repo, ref)
        throw SkillIntakeError.transport("GitHubHTTPSRepositorySource.tree is not implemented")
    }

    public func blobText(owner: String, repo: String, ref: String, path: String) async throws -> String {
        _ = (owner, repo, ref, path)
        throw SkillIntakeError.transport("GitHubHTTPSRepositorySource.blobText is not implemented")
    }
}

public struct LiveSkillPackageImporter: SkillPackageImporting {
    public init() {}

    public func readLocalDirectory(url: URL) throws -> SkillPackageDraft {
        try LocalSkillDirectory.read(url: url)
    }

    public func importGitHub(urlString: String) async throws -> SkillPackageDraft {
        try await GitHubSkillImporter.importPackage(
            urlString: urlString,
            source: GitHubHTTPSRepositorySource()
        )
    }
}

public enum SkillFrontmatterParser {
    public static func parse(_ markdown: String) -> SkillFrontmatter {
        SkillFrontmatter(
            name: nil,
            description: nil,
            disableModelInvocation: nil,
            body: markdown,
            issues: ["SkillFrontmatterParser.parse is not implemented"]
        )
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
        _ = (draft, relativePath, text)
        throw SkillIntakeError.transport("SkillPackageEditor.replacingFile is not implemented")
    }

    public static func addingFile(
        _ draft: SkillPackageDraft,
        relativePath: String,
        text: String,
        executable: Bool
    ) throws -> SkillPackageDraft {
        _ = (draft, relativePath, text, executable)
        throw SkillIntakeError.transport("SkillPackageEditor.addingFile is not implemented")
    }

    public static func removingFile(
        _ draft: SkillPackageDraft,
        relativePath: String
    ) throws -> SkillPackageDraft {
        _ = (draft, relativePath)
        throw SkillIntakeError.transport("SkillPackageEditor.removingFile is not implemented")
    }

    public static func settingExecutable(
        _ draft: SkillPackageDraft,
        relativePath: String,
        executable: Bool
    ) throws -> SkillPackageDraft {
        _ = (draft, relativePath, executable)
        throw SkillIntakeError.transport("SkillPackageEditor.settingExecutable is not implemented")
    }
}
