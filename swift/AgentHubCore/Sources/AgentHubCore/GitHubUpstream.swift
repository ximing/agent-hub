import AgentHubContract
import Foundation

/// Canonical GitHub skill source stored in `Asset.source`. Linking this metadata does not publish a revision.
public enum GitHubUpstream {
    public static let sourceName = "github"

    public static func canonicalURL(for location: GitHubSkillLocation) -> String {
        "https://github.com/\(location.owner)/\(location.repo)/tree/\(location.ref)/\(location.directory)"
    }

    public static func canonicalURL(from raw: String) -> Result<String, SkillIntakeError> {
        switch GitHubSkillURLParser.parse(raw) {
        case let .success(location):
            return .success(canonicalURL(for: location))
        case let .failure(error):
            return .failure(error)
        }
    }

    public static func upstreamURL(for asset: Asset) -> String? {
        guard let source = asset.source,
              source.name.lowercased() == sourceName,
              let externalId = source.externalId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !externalId.isEmpty,
              case .success = GitHubSkillURLParser.parse(externalId)
        else { return nil }
        return externalId
    }
}

public enum GitHubSyncSchedule {
    public static let allowedIntervals = [15, 30, 60, 180]

    public static func normalizedInterval(_ raw: Int) -> Int {
        if allowedIntervals.contains(raw) { return raw }
        return allowedIntervals.min(by: { abs($0 - raw) < abs($1 - raw) }) ?? 30
    }
}

/// File and executable comparison. A match must not create another revision.
public enum GitHubSkillComparison {
    public static func matches(draft: SkillPackageDraft, existing: SkillContent) -> Bool {
        let parsed = SkillFrontmatterParser.parse(draft.file("SKILL.md")?.text ?? "")
        let fetchedDescription = (parsed.description ?? draft.description)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let existingDescription = existing.description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard fetchedDescription == existingDescription else { return false }
        let fetchedFiles = draft.files.sorted { $0.relativePath < $1.relativePath }
        let existingFiles = existing.files.sorted { $0.relativePath < $1.relativePath }
        guard fetchedFiles.count == existingFiles.count else { return false }
        for (lhs, rhs) in zip(fetchedFiles, existingFiles) {
            if lhs.relativePath != rhs.relativePath { return false }
            if lhs.executable != rhs.executable { return false }
            if lhs.byteLength != rhs.byteLength { return false }
            if HubDigest.sha256Hex(Data(lhs.text.utf8)) != rhs.digest.raw { return false }
        }
        return true
    }
}

public enum GitHubAccessFailure: Equatable, Sendable {
    case notFound(hasToken: Bool)
    case rateLimited
    case unauthorized(status: Int)
    case other(String)

    public static func classify(_ error: Error, hasToken: Bool) -> GitHubAccessFailure {
        if let github = error as? GitHubHTTPError {
            if github.status == 404 { return .notFound(hasToken: hasToken) }
            if github.status == 403, github.rateLimitRemaining == "0" { return .rateLimited }
            if github.status == 401 || github.status == 403 { return .unauthorized(status: github.status) }
        }
        return .other(error.localizedDescription)
    }

    /// CLI text. It names the token command and never includes a token or a request URL.
    public var cliMessage: String {
        switch self {
        case .notFound(let hasToken):
            if hasToken {
                return "GitHub returned 404. The repository, ref, or directory was not found."
            }
            return "GitHub returned 404. A private repository needs a token saved with github token-set. No token was sent."
        case .rateLimited:
            return "GitHub rate limit returned 403. Save a token with github token-set or retry later."
        case .unauthorized(let status):
            return "GitHub rejected the token (\(status)). The token is not printed. Check that it still has Contents read-only."
        case .other(let message):
            return message
        }
    }

    /// App maps these codes to its own copy. `cliMessage` stays English.
    public var failureCode: String? {
        switch self {
        case .notFound: "github-404"
        case .unauthorized: "github-401"
        case .rateLimited: "github-403-rate"
        case .other: nil
        }
    }
}
