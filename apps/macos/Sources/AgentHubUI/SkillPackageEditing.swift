import AgentHubCore
import Foundation

/// UI entry points delegate editing to Core and retain presentation diagnostics.
public enum SkillPackageEditing {
    static func frontmatter(_ markdown: String) -> SkillFrontmatter {
        SkillFrontmatterParser.parse(markdown)
    }

    public static func issues(files: [SkillPackageFile], slug: String) -> [String] {
        SkillPackageIssues.collect(files: files, slug: slug)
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

    public static func intakeMessage(_ error: Error, hasGitHubToken: Bool? = nil) -> String {
        if let ghError = error as? GitHubHTTPError {
            if ghError.status == 404 {
                if hasGitHubToken == false {
                    return "GitHub 返回 404（若是私有仓库，请在「设置 → 更新与诊断」配置只读 GitHub Token）"
                }
                if hasGitHubToken == nil {
                    return "GitHub 返回 404：仓库或目录不存在，或这是私有仓库（可在「设置 → 更新与诊断」配置只读 GitHub Token）"
                }
            } else if ghError.status == 403, ghError.rateLimitRemaining == "0" {
                return "GitHub API 请求达到速率限制（403），可在「设置 → 更新与诊断」配置只读 GitHub Token 提高配额，或稍后重试"
            } else if ghError.status == 401 || ghError.status == 403 {
                return "GitHub 鉴权失败（\(ghError.status)），请检查 Token 是否过期或具有 Contents: Read-only 权限"
            }
        }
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
