import Foundation

enum ManifestEditError: Error, Equatable {
    case notObject
    case ambiguous
    case alreadyPresent
    case notFound
}

enum SkillsManifestEditor {
    /// Lexical normalization only. Symlinks are not resolved, and `~` is not expanded.
    static func normalized(_ path: String) -> String {
        let absolute = path.hasPrefix("/")
        var parts: [String] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: false) {
            if part.isEmpty || part == "." { continue }
            if part == ".." {
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            parts.append(String(part))
        }
        let joined = parts.joined(separator: "/")
        return absolute ? "/" + joined : joined
    }

    static func adding(original: Data?, packagePath: String) throws -> Data {
        var object = try object(from: original)
        var entries = try entries(in: object)
        let want = normalized(packagePath)
        let matches = entries.filter { entryPath($0) == want }
        if matches.count > 1 { throw ManifestEditError.ambiguous }
        if matches.count == 1 { throw ManifestEditError.alreadyPresent }
        entries.append(["path": packagePath])
        object["entries"] = entries
        return try encode(object)
    }

    static func removing(original: Data, packagePath: String) throws -> Data {
        var object = try object(from: original)
        var entries = try entries(in: object)
        let want = normalized(packagePath)
        let indexes = entries.indices.filter { entryPath(entries[$0]) == want }
        if indexes.count > 1 { throw ManifestEditError.ambiguous }
        guard let index = indexes.first else { throw ManifestEditError.notFound }
        entries.remove(at: index)
        object["entries"] = entries
        return try encode(object)
    }

    private static func object(from data: Data?) throws -> [String: Any] {
        guard let data, !data.isEmpty else { return ["entries": [Any]()] }
        let value = try JSONSerialization.jsonObject(with: data)
        guard var object = value as? [String: Any] else { throw ManifestEditError.notObject }
        if object["entries"] == nil {
            object["entries"] = [Any]()
        }
        return object
    }

    private static func entries(in object: [String: Any]) throws -> [[String: Any]] {
        guard let raw = object["entries"] as? [Any] else { throw ManifestEditError.notObject }
        var entries: [[String: Any]] = []
        for item in raw {
            guard let entry = item as? [String: Any] else { throw ManifestEditError.ambiguous }
            entries.append(entry)
        }
        var seen = Set<String>()
        for entry in entries {
            guard let path = entry["path"] as? String else { continue }
            let key = normalized(path)
            if !seen.insert(key).inserted && !key.isEmpty {
                throw ManifestEditError.ambiguous
            }
        }
        return entries
    }

    private static func entryPath(_ entry: [String: Any]) -> String? {
        guard let path = entry["path"] as? String else { return nil }
        return normalized(path)
    }

    private static func encode(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    }
}
