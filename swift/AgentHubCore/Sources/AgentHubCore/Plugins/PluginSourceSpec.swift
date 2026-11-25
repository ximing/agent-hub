import Foundation

public enum PluginSourceSpec: Codable, Equatable, Sendable {
    case git(url: String, path: String?, ref: String?)
    case archive(url: URL, sha256: String?)
    case manifest(url: URL)
    case localDirectory(url: URL, developmentLink: Bool)

    public static func parse(_ input: String, developmentLink: Bool = false) throws -> PluginSourceSpec {
        guard !input.isEmpty, !input.contains("\0"), !input.contains("\n"), !input.contains("\r"), !input.hasPrefix("-") else { throw invalid() }
        if input.hasPrefix("/") || input.hasPrefix("~/") {
            let path = (input as NSString).expandingTildeInPath
            return .localDirectory(url: URL(fileURLWithPath: path), developmentLink: developmentLink)
        }
        var pieces = input.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        guard let base = pieces.first.map(String.init) else { throw invalid() }
        var path: String?, ref: String?, digest: String?
        if pieces.count == 2 {
            let fragment = String(pieces.removeLast())
            var seen = Set<String>()
            for item in fragment.split(separator: "&", omittingEmptySubsequences: false) {
                let pair = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard pair.count == 2, let value = String(pair[1]).removingPercentEncoding, seen.insert(String(pair[0])).inserted else { throw invalid() }
                switch pair[0] { case "path": path = value; case "ref": ref = value; case "sha256": digest = value; default: throw invalid() }
            }
        }
        if let path, !PluginManifestValidator.validRelative(path) || path.hasPrefix("-") { throw invalid() }
        if let ref, ref.isEmpty || ref.hasPrefix("-") || ref.contains("\0") || ref.contains("\n") || ref.contains("\r") || ref.contains(":") || ref.contains("..") || ref.contains("@{") || ref.contains("\\") { throw invalid() }
        if let digest, digest.range(of: "^[a-f0-9]{64}$", options: .regularExpression) == nil { throw invalid() }
        if base.range(of: "^git@[A-Za-z0-9.-]+:[A-Za-z0-9_./-]+$", options: .regularExpression) != nil {
            guard !base.hasPrefix("git@-"), digest == nil, let remote = base.split(separator: ":", maxSplits: 1).last, PluginManifestValidator.validRelative(String(remote)) else { throw invalid() }
            return .git(url: base, path: path, ref: ref)
        }
        guard var url = URLComponents(string: base), ["https", "ssh"].contains(url.scheme),
              let host = url.host, !host.isEmpty, !host.hasPrefix("-"), !host.contains(where: { $0.isWhitespace }),
              url.password == nil, url.query == nil, url.user?.hasPrefix("-") != true,
              url.user == nil || url.user!.range(of: "^[A-Za-z0-9][A-Za-z0-9._-]*$", options: .regularExpression) != nil,
              url.scheme != "https" || url.user == nil,
              !url.path.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }), !url.path.contains("\\"),
              !url.path.split(separator: "/").contains("..") else { throw invalid() }
        let lower = url.path.lowercased()
        if url.scheme == "https", lower.hasSuffix("/provider.json") {
            guard path == nil, ref == nil, digest == nil, let result = url.url else { throw invalid() }
            return .manifest(url: result)
        }
        if url.scheme == "https", [".tar.gz", ".tgz", ".zip"].contains(where: { lower.hasSuffix($0) }) {
            guard path == nil, ref == nil, let result = url.url else { throw invalid() }
            return .archive(url: result, sha256: digest)
        }
        guard digest == nil else { throw invalid() }
        var segments = url.path.split(separator: "/").map(String.init)
        let tree: Int?
        if host.lowercased() == "github.com", segments.count >= 4, segments[2] == "tree" { tree = 2 }
        else if let dash = segments.firstIndex(of: "-"), segments.count > dash + 2, segments[dash + 1] == "tree" { tree = dash + 1 }
        else { tree = nil }
        if let tree {
            guard ref == nil, path == nil else { throw invalid() }
            ref = segments[tree + 1]
            let remainder = segments.dropFirst(tree + 2).joined(separator: "/")
            path = remainder.isEmpty ? nil : remainder
            segments = Array(segments.prefix(tree == 2 && host.lowercased() == "github.com" ? tree : tree - 1))
            url.path = "/" + segments.joined(separator: "/") + (segments.last?.hasSuffix(".git") == true ? "" : ".git")
        }
        guard let result = url.url, !url.path.isEmpty,
              ref == nil || (!ref!.hasPrefix("-") && !ref!.contains("..")),
              path == nil || PluginManifestValidator.validRelative(path!) else { throw invalid() }
        return .git(url: result.absoluteString, path: path, ref: ref)
    }

    /// Validate decoded or programmatically constructed sources as strictly as text input.
    public func validated() throws -> PluginSourceSpec {
        switch self {
        case .localDirectory(let url, let link):
            guard url.isFileURL, url.path.hasPrefix("/"), url.path != "/", !url.path.contains("\0") else { throw Self.invalid() }
            return .localDirectory(url: url, developmentLink: link)
        case .git(let url, let path, let ref):
            var text = url
            var items: [String] = []
            if let path { items.append("path=" + Self.escape(path)) }
            if let ref { items.append("ref=" + Self.escape(ref)) }
            if !items.isEmpty { text += "#" + items.joined(separator: "&") }
            let parsed = try Self.parse(text)
            guard parsed == self else { throw Self.invalid() }; return parsed
        case .archive(let url, let digest):
            let parsed = try Self.parse(url.absoluteString + (digest.map { "#sha256=" + $0 } ?? ""))
            guard parsed == self else { throw Self.invalid() }; return parsed
        case .manifest(let url):
            let parsed = try Self.parse(url.absoluteString)
            guard parsed == self else { throw Self.invalid() }; return parsed
        }
    }
    private static func escape(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
    private static func invalid() -> PluginError { pluginFailure("INVALID_SOURCE", "Use an HTTPS archive or manifest, an HTTPS/SSH Git repository, or a local directory.") }
}
