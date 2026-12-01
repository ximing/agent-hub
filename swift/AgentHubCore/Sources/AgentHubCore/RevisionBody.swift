import AgentHubContract
import Foundation

/// Readable revision text shared by history diff and the CLI. Unknown content and a skill with no
/// text files stay unreadable. An empty string is not used as a stand-in for those cases.
public struct RevisionReadableBody: Equatable, Sendable {
    public var text: String
    public var omittedFileCount: Int
    public var kind: String

    public init(text: String, omittedFileCount: Int, kind: String) {
        self.text = text
        self.omittedFileCount = omittedFileCount
        self.kind = kind
    }
}

public enum RevisionBody {
    public static func readable(_ content: AssetContent) -> RevisionReadableBody? {
        switch content {
        case .prompt(let content):
            return RevisionReadableBody(text: content.body, omittedFileCount: 0, kind: "prompt")
        case .command(let content):
            return RevisionReadableBody(text: content.body, omittedFileCount: 0, kind: "command")
        case .rule(let content):
            return RevisionReadableBody(text: content.body, omittedFileCount: 0, kind: "rule")
        case .skill(let content):
            let textual = content.files.compactMap { file -> (path: String, text: String)? in
                guard let text = file.text else { return nil }
                return (file.relativePath, text)
            }.sorted { $0.path < $1.path }
            guard !textual.isEmpty else { return nil }
            let text = textual.map { "### \($0.path)\n\($0.text)" }.joined(separator: "\n\n")
            return RevisionReadableBody(
                text: text,
                omittedFileCount: content.files.count - textual.count,
                kind: "skill"
            )
        case .unknown:
            return nil
        }
    }

    public static func kindLabel(_ content: AssetContent) -> String {
        switch content {
        case .unknown(let raw): return raw
        default: return content.kindRaw
        }
    }
}
