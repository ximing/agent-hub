import Foundation

/// Skill draft checks shared by the editor and the CLI. Presentation strings come from `SkillIntakeError`.
public enum SkillPackageIssues {
    public static func collect(files: [SkillPackageFile], slug: String) -> [String] {
        guard let skill = files.first(where: { $0.relativePath == "SKILL.md" }) else {
            return [text(SkillIntakeError.missingSkillMarkdown)]
        }
        let parsed = SkillFrontmatterParser.parse(skill.text)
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

    private static func text(_ error: SkillIntakeError) -> String {
        error.errorDescription ?? String(describing: error)
    }

    private static func append(_ message: String, to issues: inout [String]) {
        if !message.isEmpty, !issues.contains(message) {
            issues.append(message)
        }
    }
}
