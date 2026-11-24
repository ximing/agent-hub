import AgentHubCore
import Foundation

/// UI entry points delegate editing to Core and retain presentation diagnostics.
public enum SkillPackageEditing {
    static func frontmatter(_ markdown: String) -> SkillFrontmatter {
        SkillFrontmatterParser.parse(markdown)
    }

    public static func issues(files: [SkillPackageFile], slug: String) -> [String] {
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
        let draft = SkillPackageDraft(suggestedSlug: slug, description: description, files: files)
        for error in SkillPackageValidation.validateDraft(draft) {
            append(text(error), to: &result)
        }
        return result
    }

    static func replace(
        _ draft: SkillPackageDraft,
        relativePath: String,
        text: String
    ) throws -> SkillPackageDraft {
        try SkillPackageEditor.replacingFile(draft, relativePath: relativePath, text: text)
    }

    static func add(
        _ draft: SkillPackageDraft,
        relativePath: String,
        text: String,
        executable: Bool
    ) throws -> SkillPackageDraft {
        try SkillPackageEditor.addingFile(
            draft,
            relativePath: relativePath,
            text: text,
            executable: executable
        )
    }

    static func remove(_ draft: SkillPackageDraft, relativePath: String) throws -> SkillPackageDraft {
        try SkillPackageEditor.removingFile(draft, relativePath: relativePath)
    }

    static func setExecutable(
        _ draft: SkillPackageDraft,
        relativePath: String,
        executable: Bool
    ) throws -> SkillPackageDraft {
        try SkillPackageEditor.settingExecutable(
            draft,
            relativePath: relativePath,
            executable: executable
        )
    }

    public static func intakeMessage(_ error: Error) -> String {
        if let localized = error as? LocalizedError, let description = localized.errorDescription, !description.isEmpty {
            return description
        }
        return error.localizedDescription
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
