import AgentHubCore
import Foundation

/// Calls the frozen skill-package API. Function bodies that still throw
/// "not implemented" fall back here so the editor can edit, preview, and save.
enum SkillPackageEditing {
    static func frontmatter(_ markdown: String) -> SkillFrontmatter {
        let parsed = SkillFrontmatterParser.parse(markdown)
        if parsed.issues.contains(where: { $0.contains("SkillFrontmatterParser.parse is not implemented") }) {
            return parseFrontmatter(markdown)
        }
        return parsed
    }

    static func issues(files: [SkillPackageFile], slug: String) -> [String] {
        guard let skill = files.first(where: { $0.relativePath == "SKILL.md" }) else {
            return [text(SkillIntakeError.missingSkillMarkdown)]
        }
        let parsed = frontmatter(skill.text)
        var result = parsed.issues
        if let name = parsed.name, name != slug {
            append(text(SkillIntakeError.nameMismatch(frontmatter: name, slug: slug)), to: &result)
        } else if parsed.name == nil, parsed.issues.isEmpty {
            append(text(SkillIntakeError.frontmatterInvalid("缺少 name")), to: &result)
        }
        let description = parsed.description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if description.isEmpty {
            append(text(SkillIntakeError.emptyDescription), to: &result)
        }
        return result
    }

    static func replace(
        _ draft: SkillPackageDraft,
        relativePath: String,
        text: String
    ) throws -> SkillPackageDraft {
        do {
            return try SkillPackageEditor.replacingFile(draft, relativePath: relativePath, text: text)
        } catch {
            guard isUnimplemented(error) else { throw error }
            return try replaceFallback(draft, relativePath: relativePath, text: text)
        }
    }

    static func add(
        _ draft: SkillPackageDraft,
        relativePath: String,
        text: String,
        executable: Bool
    ) throws -> SkillPackageDraft {
        do {
            return try SkillPackageEditor.addingFile(
                draft,
                relativePath: relativePath,
                text: text,
                executable: executable
            )
        } catch {
            guard isUnimplemented(error) else { throw error }
            return try addFallback(draft, relativePath: relativePath, text: text, executable: executable)
        }
    }

    static func remove(_ draft: SkillPackageDraft, relativePath: String) throws -> SkillPackageDraft {
        do {
            return try SkillPackageEditor.removingFile(draft, relativePath: relativePath)
        } catch {
            guard isUnimplemented(error) else { throw error }
            return try removeFallback(draft, relativePath: relativePath)
        }
    }

    static func setExecutable(
        _ draft: SkillPackageDraft,
        relativePath: String,
        executable: Bool
    ) throws -> SkillPackageDraft {
        do {
            return try SkillPackageEditor.settingExecutable(
                draft,
                relativePath: relativePath,
                executable: executable
            )
        } catch {
            guard isUnimplemented(error) else { throw error }
            return try executableFallback(draft, relativePath: relativePath, executable: executable)
        }
    }

    static func mediaType(for relativePath: String) -> String {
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

    static func intakeMessage(_ error: Error) -> String {
        if let localized = error as? LocalizedError, let description = localized.errorDescription, !description.isEmpty {
            return description
        }
        return error.localizedDescription
    }

    private static func replaceFallback(
        _ draft: SkillPackageDraft,
        relativePath: String,
        text: String
    ) throws -> SkillPackageDraft {
        guard let index = draft.files.firstIndex(where: { $0.relativePath == relativePath }) else {
            throw SkillIntakeError.invalidRelativePath(relativePath)
        }
        var updated = draft
        updated.files[index].text = text
        try enforce(updated.files)
        return updated
    }

    private static func addFallback(
        _ draft: SkillPackageDraft,
        relativePath: String,
        text: String,
        executable: Bool
    ) throws -> SkillPackageDraft {
        if let error = validatePath(relativePath) { throw error }
        if draft.files.contains(where: { $0.relativePath == relativePath }) {
            throw SkillIntakeError.invalidRelativePath(relativePath)
        }
        var updated = draft
        updated.files.append(
            SkillPackageFile(
                relativePath: relativePath,
                text: text,
                mediaType: mediaType(for: relativePath),
                executable: executable
            )
        )
        try enforce(updated.files)
        return updated
    }

    private static func removeFallback(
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
        try enforce(updated.files)
        return updated
    }

    private static func executableFallback(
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

    private static func validatePath(_ path: String) -> SkillIntakeError? {
        if path.isEmpty || path.contains("\0") || path.contains("\\") || path.hasPrefix("/") {
            return .invalidRelativePath(path)
        }
        let scalars = path.unicodeScalars
        if let first = scalars.first,
           (65...90).contains(first.value) || (97...122).contains(first.value),
           scalars.dropFirst().first?.value == 58 {
            return .invalidRelativePath(path)
        }
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        for segment in segments where segment.isEmpty || segment == "." || segment == ".." {
            return .invalidRelativePath(path)
        }
        return nil
    }

    private static func enforce(_ files: [SkillPackageFile]) throws {
        if files.count > SkillPackageLimits.maxFiles {
            throw SkillIntakeError.tooManyFiles(count: files.count)
        }
        var total = 0
        for file in files {
            if file.text.contains("\0") {
                throw SkillIntakeError.notUTF8(path: file.relativePath)
            }
            if file.text.contains("\r") {
                throw SkillIntakeError.carriageReturn(path: file.relativePath)
            }
            if file.byteLength > SkillPackageLimits.maxFileBytes {
                throw SkillIntakeError.fileTooLarge(path: file.relativePath, byteLength: file.byteLength)
            }
            total += file.byteLength
        }
        if total > SkillPackageLimits.maxPackageBytes {
            throw SkillIntakeError.packageTooLarge(byteLength: total)
        }
    }

    private static func isUnimplemented(_ error: Error) -> Bool {
        guard let intake = error as? SkillIntakeError, case let .transport(message) = intake else { return false }
        return message.contains("not implemented")
    }

    private static func text(_ error: SkillIntakeError) -> String {
        error.errorDescription ?? String(describing: error)
    }

    private static func append(_ message: String, to issues: inout [String]) {
        if !message.isEmpty, !issues.contains(message) {
            issues.append(message)
        }
    }
}

extension SkillPackageEditing {
    private enum FrontValue {
        case string(String)
        case bool(Bool)
        case list([String])
    }

    /// Subset used when the core parser is still the frozen stub: single-line scalars,
    /// booleans, lists, and `>`, `>-`, `|`, `|-` block scalars.
    private static func parseFrontmatter(_ markdown: String) -> SkillFrontmatter {
        if markdown.contains("\r") || markdown.contains("\0") {
            return SkillFrontmatter(
                name: nil,
                description: nil,
                disableModelInvocation: nil,
                body: markdown,
                issues: [text(SkillIntakeError.frontmatterInvalid("含有 CR 或 NUL"))]
            )
        }
        guard markdown.hasPrefix("---\n") else {
            return failure("YAML frontmatter must open with ---", body: markdown)
        }
        let rest = String(markdown.dropFirst(4))
        let head: String
        let body: String
        if let range = rest.range(of: "\n---\n") {
            head = String(rest[..<range.lowerBound])
            body = String(rest[range.upperBound...])
        } else if rest.hasSuffix("\n---") {
            head = String(rest.dropLast(4))
            body = ""
        } else if rest == "---" {
            head = ""
            body = ""
        } else {
            return failure("YAML frontmatter is not closed", body: markdown)
        }

        let lines = head.isEmpty ? [] : head.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var values: [String: FrontValue] = [:]
        var issues: [String] = []
        var index = 0
        while index < lines.count {
            let line = lines[index]
            if line.isEmpty || line.allSatisfy({ $0 == " " }) {
                issues.append(text(SkillIntakeError.frontmatterInvalid("YAML frontmatter line is not a key")))
                break
            }
            if line.hasPrefix(" ") || line.hasPrefix("\t") || line.contains("\t") {
                issues.append(text(SkillIntakeError.frontmatterInvalid("YAML frontmatter line is not a key")))
                break
            }
            guard let colon = line.firstIndex(of: ":"),
                  line[..<colon].wholeMatch(of: /^[A-Za-z][A-Za-z0-9_-]*$/) != nil
            else {
                issues.append(text(SkillIntakeError.frontmatterInvalid("YAML key is not accepted")))
                break
            }
            let key = String(line[..<colon])
            if values[key] != nil {
                issues.append(text(SkillIntakeError.frontmatterInvalid("YAML frontmatter repeats a key")))
                break
            }
            let valueToken = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if valueToken == ">" || valueToken == ">-" || valueToken == "|" || valueToken == "|-" {
                let consumed = consumeBlock(lines, start: index + 1)
                if let error = consumed.error {
                    issues.append(text(SkillIntakeError.frontmatterInvalid(error)))
                    break
                }
                let strip = valueToken.hasSuffix("-")
                let rendered = valueToken.hasPrefix("|")
                    ? literalLines(consumed.content, strip: strip)
                    : foldLines(consumed.content, strip: strip)
                values[key] = .string(rendered)
                index = consumed.next
                continue
            }
            if valueToken.isEmpty {
                index += 1
                var items: [String] = []
                var listFailed = false
                while index < lines.count, lines[index].hasPrefix("  - ") {
                    let item = String(lines[index].dropFirst(4))
                    switch parseScalar(item) {
                    case let .value(.string(value)):
                        items.append(value)
                    default:
                        listFailed = true
                    }
                    index += 1
                }
                if listFailed {
                    issues.append(text(SkillIntakeError.frontmatterInvalid("YAML list items must be strings")))
                    break
                }
                values[key] = .list(items)
                continue
            }
            switch parseScalar(valueToken) {
            case let .value(value):
                values[key] = value
            case let .error(message):
                issues.append(text(SkillIntakeError.frontmatterInvalid(message)))
            }
            index += 1
        }

        return fields(from: values, body: body, issues: issues)
    }

    private static func fields(
        from values: [String: FrontValue],
        body: String,
        issues: [String]
    ) -> SkillFrontmatter {
        var parsedIssues = issues
        let name = stringField("name", in: values, issues: &parsedIssues)
        let description = stringField("description", in: values, issues: &parsedIssues)
        let disable = boolField("disable-model-invocation", in: values, issues: &parsedIssues)
        return SkillFrontmatter(
            name: name,
            description: description,
            disableModelInvocation: disable,
            body: body,
            issues: parsedIssues
        )
    }

    private static func stringField(
        _ key: String,
        in values: [String: FrontValue],
        issues: inout [String]
    ) -> String? {
        guard let value = values[key] else { return nil }
        guard case let .string(text) = value else {
            issues.append(text(SkillIntakeError.frontmatterInvalid("\(key) 必须是字符串")))
            return nil
        }
        return text
    }

    private static func boolField(
        _ key: String,
        in values: [String: FrontValue],
        issues: inout [String]
    ) -> Bool? {
        guard let value = values[key] else { return nil }
        guard case let .bool(flag) = value else {
            issues.append(text(SkillIntakeError.frontmatterInvalid("\(key) 必须是布尔值")))
            return nil
        }
        return flag
    }

    private static func failure(_ message: String, body: String) -> SkillFrontmatter {
        SkillFrontmatter(
            name: nil,
            description: nil,
            disableModelInvocation: nil,
            body: body,
            issues: [text(SkillIntakeError.frontmatterInvalid(message))]
        )
    }

    private static func consumeBlock(
        _ lines: [String],
        start: Int
    ) -> (content: [String], next: Int, error: String?) {
        var index = start
        var content: [String] = []
        var blockIndent: Int?
        while index < lines.count {
            let line = lines[index]
            if line.contains("\t") {
                return (content, index, "YAML frontmatter contains a tab")
            }
            if line.isEmpty || line.allSatisfy({ $0 == " " }) {
                content.append("")
                index += 1
                continue
            }
            let indent = line.prefix(while: { $0 == " " }).count
            if indent == 0 {
                break
            }
            if blockIndent == nil {
                blockIndent = indent
            }
            if indent < blockIndent! {
                break
            }
            content.append(String(line.dropFirst(blockIndent!)))
            index += 1
        }
        return (content, index, nil)
    }

    private static func foldLines(_ lines: [String], strip: Bool) -> String {
        var result = ""
        var words: [String] = []
        func flush() {
            guard !words.isEmpty else { return }
            let joined = words.joined(separator: " ")
            if result.isEmpty {
                result = joined
            } else if result.hasSuffix("\n") {
                result += joined
            } else {
                result += " " + joined
            }
            words.removeAll()
        }
        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                flush()
                if !result.isEmpty {
                    result += "\n"
                }
            } else {
                words.append(line.trimmingCharacters(in: .whitespaces))
            }
        }
        flush()
        return chomp(result, strip: strip)
    }

    private static func literalLines(_ lines: [String], strip: Bool) -> String {
        chomp(lines.joined(separator: "\n"), strip: strip)
    }

    private static func chomp(_ text: String, strip: Bool) -> String {
        if strip {
            var value = text
            while value.hasSuffix("\n") { value.removeLast() }
            return value
        }
        if text.isEmpty || text.hasSuffix("\n") { return text }
        return text + "\n"
    }

    private enum ScalarParse {
        case value(FrontValue)
        case error(String)
    }

    private enum QuoteParse {
        case text(String)
        case error(String)
    }

    private static func parseScalar(_ raw: String) -> ScalarParse {
        if raw == "true" { return .value(.bool(true)) }
        if raw == "false" { return .value(.bool(false)) }
        if raw == "null" || raw == "~" || raw == "yes" || raw == "no" || raw == "on" || raw == "off" {
            return .error("YAML scalar is not a legal boolean or string")
        }
        if raw.hasPrefix("\"") {
            switch parseDouble(raw) {
            case let .text(text): return .value(.string(text))
            case let .error(message): return .error(message)
            }
        }
        if raw.hasPrefix("'") {
            switch parseSingle(raw) {
            case let .text(text): return .value(.string(text))
            case let .error(message): return .error(message)
            }
        }
        if raw.range(of: #"^[A-Za-z0-9][A-Za-z0-9 ._+/-]*$"#, options: .regularExpression) != nil {
            return .value(.string(raw))
        }
        return .error("YAML plain scalar is rejected")
    }

    private static func parseDouble(_ raw: String) -> QuoteParse {
        guard raw.count >= 2, raw.hasPrefix("\""), raw.hasSuffix("\"") else {
            return .error("YAML double-quoted string is not closed")
        }
        var out = ""
        var escaping = false
        for char in raw.dropFirst().dropLast() {
            if escaping {
                switch char {
                case "\\": out.append("\\")
                case "\"": out.append("\"")
                case "n": out.append("\n")
                case "t": out.append("\t")
                case "r": out.append("\r")
                default: return .error("YAML double-quoted escape is rejected")
                }
                escaping = false
                continue
            }
            if char == "\\" {
                escaping = true
                continue
            }
            if char == "\"" {
                return .error("YAML double-quoted string has a bare quote")
            }
            if char.unicodeScalars.contains(where: { $0.value < 0x20 }) {
                return .error("YAML double-quoted string has a control character")
            }
            out.append(char)
        }
        if escaping { return .error("YAML double-quoted string is truncated") }
        return .text(out)
    }

    private static func parseSingle(_ raw: String) -> QuoteParse {
        guard raw.count >= 2, raw.hasPrefix("'"), raw.hasSuffix("'") else {
            return .error("YAML single-quoted string is not closed")
        }
        var out = ""
        var pendingQuote = false
        for char in raw.dropFirst().dropLast() {
            if pendingQuote {
                guard char == "'" else { return .error("YAML single-quoted string is not closed") }
                out.append("'")
                pendingQuote = false
                continue
            }
            if char == "'" {
                pendingQuote = true
                continue
            }
            out.append(char)
        }
        if pendingQuote { return .error("YAML single-quoted string is not closed") }
        return .text(out)
    }
}
