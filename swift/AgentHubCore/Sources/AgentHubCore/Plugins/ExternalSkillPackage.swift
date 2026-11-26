import Darwin
import Foundation

/// Represents a file inside a locally fetched external Skill package.
/// Unlike Hub-hosted UTF-8 JSON revisions, external Skill packages are installed
/// directly to native Agent directories and may contain binary assets or signatures
/// (such as `skill.sig` or images) alongside a UTF-8 `SKILL.md`.
public struct ExternalSkillPackageFile: Equatable, Sendable {
    public let relativePath: String
    public let data: Data
    public let text: String?
    public let mediaType: String
    public let executable: Bool

    public init(relativePath: String, data: Data, text: String?, mediaType: String, executable: Bool) {
        self.relativePath = relativePath
        self.data = data
        self.text = text
        self.mediaType = mediaType
        self.executable = executable
    }

    public var byteLength: Int { data.count }
    public var isBinary: Bool { text == nil }
    public var digest: String { ContentDigest.bytes(data) }
}

public struct ExternalSkillPackage: Equatable, Sendable {
    public let suggestedSlug: String
    public let description: String
    public let files: [ExternalSkillPackageFile]

    public init(suggestedSlug: String, description: String, files: [ExternalSkillPackageFile]) {
        self.suggestedSlug = suggestedSlug
        self.description = description
        self.files = files
    }

    public init(draft: SkillPackageDraft) {
        self.suggestedSlug = draft.suggestedSlug
        self.description = draft.description
        self.files = draft.files.map { file in
            ExternalSkillPackageFile(
                relativePath: file.relativePath,
                data: Data(file.text.utf8),
                text: file.text,
                mediaType: file.mediaType,
                executable: file.executable
            )
        }
    }

    public func file(_ relativePath: String) -> ExternalSkillPackageFile? {
        files.first { $0.relativePath == relativePath }
    }

    public var binaryFiles: [ExternalSkillPackageFile] {
        files.filter(\.isBinary)
    }

    public var treeDigest: String {
        ContentDigest.treeHashes(Dictionary(uniqueKeysWithValues: files.map { ($0.relativePath, $0.digest) }))
    }

    /// Projects text files into a `SkillPackageDraft` for compatibility with APIs
    /// expecting a text-only draft. Binary files are omitted from text validation.
    public var textDraft: SkillPackageDraft {
        let projected = files.compactMap { file -> SkillPackageFile? in
            guard let text = file.text else { return nil }
            return SkillPackageFile(
                relativePath: file.relativePath,
                text: text,
                mediaType: file.mediaType,
                executable: file.executable
            )
        }
        return SkillPackageDraft(suggestedSlug: suggestedSlug, description: description, files: projected)
    }
}

public enum ExternalSkillPackageReader {
    public static func read(url: URL) throws -> ExternalSkillPackage {
        let rootInfo = try lstatInfo(url)
        switch posixKind(rootInfo.st_mode) {
        case "symlink":
            let name = url.lastPathComponent
            throw SkillIntakeError.symlinkRejected(path: name.isEmpty ? "." : name)
        case "directory":
            break
        default:
            throw SkillIntakeError.transport("not a directory")
        }

        var collected: [CollectedEntry] = []
        try walk(url, prefix: "", into: &collected)
        guard collected.contains(where: { $0.relativePath == "SKILL.md" }) else {
            throw SkillIntakeError.missingSkillMarkdown
        }
        if collected.count > SkillPackageLimits.maxFiles {
            throw SkillIntakeError.tooManyFiles(count: collected.count)
        }
        let declaredTotal = collected.reduce(Int64(0)) { $0 + Int64($1.byteLength) }
        if declaredTotal > Int64(SkillPackageLimits.maxPackageBytes) {
            throw SkillIntakeError.packageTooLarge(byteLength: clampInt(declaredTotal))
        }

        var files: [ExternalSkillPackageFile] = []
        files.reserveCapacity(collected.count)
        var total = 0
        for item in collected {
            let data = try readBytes(item.url, relativePath: item.relativePath)
            if data.count > SkillPackageLimits.maxFileBytes {
                throw SkillIntakeError.fileTooLarge(path: item.relativePath, byteLength: data.count)
            }
            total += data.count
            if total > SkillPackageLimits.maxPackageBytes {
                throw SkillIntakeError.packageTooLarge(byteLength: total)
            }

            if item.relativePath == "SKILL.md" {
                guard !data.contains(0x00), let markdown = String(data: data, encoding: .utf8) else {
                    throw SkillIntakeError.notUTF8(path: "SKILL.md")
                }
                if data.contains(0x0D) {
                    throw SkillIntakeError.carriageReturn(path: "SKILL.md")
                }
                files.append(ExternalSkillPackageFile(
                    relativePath: item.relativePath,
                    data: data,
                    text: markdown,
                    mediaType: "text/markdown",
                    executable: item.executable
                ))
            } else if !data.contains(0x00), let text = String(data: data, encoding: .utf8) {
                files.append(ExternalSkillPackageFile(
                    relativePath: item.relativePath,
                    data: data,
                    text: text,
                    mediaType: inferredMediaType(item.relativePath),
                    executable: item.executable
                ))
            } else {
                files.append(ExternalSkillPackageFile(
                    relativePath: item.relativePath,
                    data: data,
                    text: nil,
                    mediaType: "application/octet-stream",
                    executable: item.executable
                ))
            }
        }

        let sorted = files.sorted { $0.relativePath < $1.relativePath }
        let markdown = sorted.first { $0.relativePath == "SKILL.md" }?.text ?? ""
        let parsed = SkillFrontmatterParser.parse(markdown)
        let description = parsed.description ?? ""
        let slug: String
        if parsed.issues.isEmpty,
           let name = parsed.name,
           PluginManifestValidator.validID(name),
           !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            slug = name
        } else {
            slug = url.lastPathComponent
        }
        return ExternalSkillPackage(suggestedSlug: slug, description: description, files: sorted)
    }

    private struct CollectedEntry {
        let relativePath: String
        let url: URL
        let byteLength: Int
        let executable: Bool
    }

    private static func walk(_ directory: URL, prefix: String, into collected: inout [CollectedEntry]) throws {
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
            let info = try lstatInfo(child)
            switch posixKind(info.st_mode) {
            case "symlink":
                throw SkillIntakeError.symlinkRejected(path: relative)
            case "directory":
                if name == ".filebackend" {
                    throw SkillIntakeError.invalidRelativePath(relative)
                }
                try walk(child, prefix: relative, into: &collected)
            case "file":
                if name == ".DS_Store" { continue }
                try validateRelativePath(relative)
                if info.st_size < 0 || info.st_size > Int64(SkillPackageLimits.maxFileBytes) {
                    let reported = info.st_size < 0 ? 0 : info.st_size
                    throw SkillIntakeError.fileTooLarge(path: relative, byteLength: clampInt(reported))
                }
                collected.append(CollectedEntry(
                    relativePath: relative,
                    url: child,
                    byteLength: clampInt(info.st_size),
                    executable: (info.st_mode & 0o111) != 0
                ))
            default:
                throw SkillIntakeError.invalidRelativePath(relative)
            }
        }
    }

    private static func validateRelativePath(_ path: String) throws {
        let scalars = path.unicodeScalars
        let first = scalars.first?.value ?? 0
        let hasDrivePrefix = ((65...90).contains(first) || (97...122).contains(first))
            && scalars.dropFirst().first?.value == 58
        if unsafeRelative(path) || hasDrivePrefix || path.split(separator: "/").contains(".")
            || path.split(separator: "/").contains(".filebackend") {
            throw SkillIntakeError.invalidRelativePath(path)
        }
    }

    private static func lstatInfo(_ url: URL) throws -> stat {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            throw SkillIntakeError.transport(String(cString: strerror(errno)))
        }
        return info
    }

    private static func readBytes(_ url: URL, relativePath: String) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ELOOP { throw SkillIntakeError.symlinkRejected(path: relativePath) }
            throw SkillIntakeError.transport(String(cString: strerror(errno)))
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else {
            throw SkillIntakeError.transport(String(cString: strerror(errno)))
        }
        guard posixKind(info.st_mode) == "file" else {
            throw SkillIntakeError.invalidRelativePath(relativePath)
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR { continue }
                throw SkillIntakeError.transport(String(cString: strerror(errno)))
            }
            if count == 0 { break }
            data.append(contentsOf: buffer[0..<count])
            if data.count > SkillPackageLimits.maxFileBytes {
                throw SkillIntakeError.fileTooLarge(path: relativePath, byteLength: data.count)
            }
        }
        return data
    }

    private static func inferredMediaType(_ relativePath: String) -> String {
        switch URL(fileURLWithPath: relativePath).pathExtension.lowercased() {
        case "md": return "text/markdown"
        case "txt": return "text/plain"
        case "sh": return "text/x-shellscript"
        case "py": return "text/x-python"
        case "js", "mjs": return "text/javascript"
        case "json": return "application/json"
        default: return "text/plain"
        }
    }

    private static func clampInt(_ value: Int64) -> Int {
        value > Int64(Int.max) ? Int.max : Int(value)
    }
}
