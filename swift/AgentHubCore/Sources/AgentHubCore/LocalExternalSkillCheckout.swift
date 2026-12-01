import Foundation

public enum LocalExternalSkillCheckoutError: Error, Equatable, Sendable {
    case invalidLocation
    case missingSkillMarkdown
    case occupiedDirectory
    case externalModification
    case io(String)
}

public struct LocalExternalSkillCheckoutFile: Equatable, Sendable {
    public var relativePath: String
    public var data: Data
    public var executable: Bool

    public init(relativePath: String, data: Data, executable: Bool) {
        self.relativePath = relativePath
        self.data = data
        self.executable = executable
    }
}

public struct LocalExternalSkillCheckoutRecord: Equatable, Sendable {
    public var pluginID: String
    public var externalID: String
    public var slug: String
    public var digest: String
    public var markdownURL: URL
}

/// Checkout of a marketplace Skill. The visible path stays `~/.agent-hub/external/<plugin>/<slug>` and points at the central entity.
public struct LocalExternalSkillCheckoutStore: Sendable {
    public let home: URL

    public init(home: URL) {
        self.home = home
    }

    public func markdownURL(pluginID: String, slug: String) -> URL? {
        guard let directory = skillDirectory(pluginID: pluginID, slug: slug) else { return nil }
        return directory.appendingPathComponent("SKILL.md")
    }

    public func record(pluginID: String, externalID: String) -> LocalExternalSkillCheckoutRecord? {
        guard let entry = loadIndex(pluginID: pluginID)?.skills[externalID],
              PluginManifestValidator.validID(entry.slug), entry.markdownRelativePath == "SKILL.md",
              let directory = skillDirectory(pluginID: pluginID, slug: entry.slug),
              owns(pluginID: pluginID, externalID: externalID, slug: entry.slug) else { return nil }
        let markdown = directory.appendingPathComponent("SKILL.md")
        guard safePath(markdown, allowingLinkAt: directory),
              (try? markdown.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
        if let marker = loadMarker(pluginID: pluginID, slug: entry.slug), marker.digest != entry.digest { return nil }
        return LocalExternalSkillCheckoutRecord(pluginID: pluginID, externalID: externalID, slug: entry.slug,
                                                 digest: entry.digest, markdownURL: markdown)
    }

    @discardableResult
    public func apply(pluginID: String, externalID: String, slug: String, files: [LocalExternalSkillCheckoutFile]) throws -> URL {
        guard PluginManifestValidator.validID(pluginID), Self.validExternalID(externalID), PluginManifestValidator.validID(slug),
              let pluginDirectory = pluginDirectory(pluginID: pluginID),
              let destination = skillDirectory(pluginID: pluginID, slug: slug) else {
            throw LocalExternalSkillCheckoutError.invalidLocation
        }
        let prepared = try Self.preparedFiles(files)
        guard safePath(destination, allowingLinkAt: destination),
              safePath(pluginDirectory.appendingPathComponent(".incoming")),
              safePath(pluginDirectory.appendingPathComponent(".previous")),
              safePath(pluginDirectory.appendingPathComponent("index.json")),
              safePath(pluginDirectory.appendingPathComponent("\(slug).checkout.json")) else {
            throw LocalExternalSkillCheckoutError.occupiedDirectory
        }
        if isSymbolicLink(destination) || fileExists(destination) {
            guard owns(pluginID: pluginID, externalID: externalID, slug: slug) else { throw LocalExternalSkillCheckoutError.occupiedDirectory }
        }
        let digest = ContentDigest.treeHashes(Dictionary(uniqueKeysWithValues: prepared.map {
            ($0.relativePath, ContentDigest.bytes($0.data))
        }))
        let oldIndex = loadIndex(pluginID: pluginID) ?? CheckoutIndex(skills: [:])
        let oldMarker = loadMarker(pluginID: pluginID, slug: slug)
        let previous = oldIndex.skills[externalID]
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: pluginDirectory, withIntermediateDirectories: true)
        let incoming = pluginDirectory.appendingPathComponent(".incoming", isDirectory: true)
        try fileManager.createDirectory(at: incoming, withIntermediateDirectories: true)
        let temporary = incoming.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: temporary) }
        for file in prepared {
            let url = try fileURL(root: temporary, relativePath: file.relativePath)
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.data.write(to: url, options: .atomic)
            try fileManager.setAttributes([.posixPermissions: file.executable ? 0o755 : 0o644], ofItemAtPath: url.path)
        }
        let address = externalSkillAddress(pluginID: pluginID, externalID: externalID, channel: .follow)
        let origin = CentralSkillOrigin(kind: "external", serviceURL: nil, accountID: nil, assetID: nil,
            pluginID: pluginID, externalID: externalID)
        let publication: CentralCheckoutPublication
        do {
            publication = try publishCentralCheckout(home: home, address: address, origin: origin, slug: slug, digest: digest,
                checkoutRef: "ext:\(pluginID):\(externalID)", compatDirectory: destination, temporary: temporary, ownsCompat: true)
        } catch let error as CentralCheckoutPublishError {
            switch error {
            case .occupied: throw LocalExternalSkillCheckoutError.occupiedDirectory
            case .modified: throw LocalExternalSkillCheckoutError.externalModification
            case .io(let message): throw LocalExternalSkillCheckoutError.io(message)
            }
        }
        var markerWritten = false
        do {
            try writeMarker(CheckoutMarker(externalID: externalID, digest: digest), pluginID: pluginID, slug: slug)
            markerWritten = true
            var index = oldIndex
            index.skills[externalID] = CheckoutEntry(slug: slug, digest: digest, markdownRelativePath: "SKILL.md")
            try writeIndex(index, pluginID: pluginID)
        } catch {
            try? publication.rollback()
            if let oldMarker {
                try? writeMarker(oldMarker, pluginID: pluginID, slug: slug)
            } else if markerWritten, let url = markerURL(pluginID: pluginID, slug: slug) {
                try? fileManager.removeItem(at: url)
            }
            throw LocalExternalSkillCheckoutError.io("record")
        }
        if let previous, previous.slug != slug {
            removeOwnedDirectory(pluginID: pluginID, externalID: externalID, slug: previous.slug)
        }
        return destination.appendingPathComponent("SKILL.md")
    }

    public func remove(pluginID: String, externalIDs: Set<String>) {
        guard PluginManifestValidator.validID(pluginID), var index = loadIndex(pluginID: pluginID) else { return }
        for externalID in externalIDs {
            guard let entry = index.skills[externalID] else { continue }
            removeOwnedDirectory(pluginID: pluginID, externalID: externalID, slug: entry.slug)
            let address = externalSkillAddress(pluginID: pluginID, externalID: externalID, channel: .follow)
            removeCentralCheckoutRef(home: home, address: address, checkoutRef: "ext:\(pluginID):\(externalID)")
            index.skills.removeValue(forKey: externalID)
        }
        try? writeIndex(index, pluginID: pluginID)
    }

    public func prune(pluginID: String, keeping: Set<String>) {
        guard let index = loadIndex(pluginID: pluginID) else { return }
        remove(pluginID: pluginID, externalIDs: Set(index.skills.keys).subtracting(keeping))
    }

    public func indexedExternalIDs(pluginID: String) -> Set<String> {
        guard let keys = loadIndex(pluginID: pluginID)?.skills.keys else { return [] }
        return Set(keys)
    }

    /// Plugin directories that already have a checkout index. An empty live ledger still prunes these.
    public func indexedPluginIDs() -> Set<String> {
        let root = home.appendingPathComponent(".agent-hub", isDirectory: true)
            .appendingPathComponent("external", isDirectory: true)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return [] }
        return Set(names.filter { PluginManifestValidator.validID($0) && loadIndex(pluginID: $0) != nil })
    }

    private func owns(pluginID: String, externalID: String, slug: String) -> Bool {
        if let marker = loadMarker(pluginID: pluginID, slug: slug) { return marker.externalID == externalID }
        if let entry = loadIndex(pluginID: pluginID)?.skills[externalID], entry.slug == slug { return true }
        return false
    }

    private func removeOwnedDirectory(pluginID: String, externalID: String, slug: String) {
        guard let directory = skillDirectory(pluginID: pluginID, slug: slug), safePath(directory, allowingLinkAt: directory),
              let marker = loadMarker(pluginID: pluginID, slug: slug), marker.externalID == externalID else { return }
        try? parkOwnedCheckoutNode(directory)
        if let markerURL = markerURL(pluginID: pluginID, slug: slug) { try? FileManager.default.removeItem(at: markerURL) }
    }

    private func pluginDirectory(pluginID: String) -> URL? {
        guard PluginManifestValidator.validID(pluginID) else { return nil }
        return home.appendingPathComponent(".agent-hub", isDirectory: true)
            .appendingPathComponent("external", isDirectory: true)
            .appendingPathComponent(pluginID, isDirectory: true)
    }

    private func skillDirectory(pluginID: String, slug: String) -> URL? {
        guard PluginManifestValidator.validID(slug), let pluginDirectory = pluginDirectory(pluginID: pluginID) else { return nil }
        return pluginDirectory.appendingPathComponent(slug, isDirectory: true)
    }

    private func markerURL(pluginID: String, slug: String) -> URL? {
        guard let pluginDirectory = pluginDirectory(pluginID: pluginID), PluginManifestValidator.validID(slug) else { return nil }
        return pluginDirectory.appendingPathComponent("\(slug).checkout.json")
    }

    private func indexURL(pluginID: String) -> URL? {
        pluginDirectory(pluginID: pluginID)?.appendingPathComponent("index.json")
    }

    private func loadIndex(pluginID: String) -> CheckoutIndex? {
        guard let url = indexURL(pluginID: pluginID), safePath(url), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CheckoutIndex.self, from: data)
    }

    private func loadMarker(pluginID: String, slug: String) -> CheckoutMarker? {
        guard let url = markerURL(pluginID: pluginID, slug: slug), safePath(url), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CheckoutMarker.self, from: data)
    }

    private func writeIndex(_ index: CheckoutIndex, pluginID: String) throws {
        guard let url = indexURL(pluginID: pluginID), safePath(url) else { throw LocalExternalSkillCheckoutError.invalidLocation }
        try JSONEncoder().encode(index).write(to: url, options: .atomic)
    }

    private func writeMarker(_ marker: CheckoutMarker, pluginID: String, slug: String) throws {
        guard let url = markerURL(pluginID: pluginID, slug: slug), safePath(url) else { throw LocalExternalSkillCheckoutError.invalidLocation }
        try JSONEncoder().encode(marker).write(to: url, options: .atomic)
    }

    private func fileExists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    private func safePath(_ url: URL, allowingLinkAt allowed: URL? = nil) -> Bool {
        checkoutPathIsContained(home: home, url: url, allowingLinkAt: allowed)
    }

    private func isSymbolicLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
    }

    private func fileURL(root: URL, relativePath: String) throws -> URL {
        var url = root
        for segment in relativePath.split(separator: "/") {
            url = url.appendingPathComponent(String(segment))
        }
        let rootPath = root.standardizedFileURL.path
        let filePath = url.standardizedFileURL.path
        guard filePath == rootPath || filePath.hasPrefix(rootPath + "/") else {
            throw LocalExternalSkillCheckoutError.invalidLocation
        }
        return url
    }

    private static func validExternalID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 256 && !value.contains("\0")
    }

    private static func preparedFiles(_ files: [LocalExternalSkillCheckoutFile]) throws -> [LocalExternalSkillCheckoutFile] {
        guard files.contains(where: { $0.relativePath == "SKILL.md" }) else { throw LocalExternalSkillCheckoutError.missingSkillMarkdown }
        var seen = Set<String>()
        for file in files {
            if let issue = relativeIssue(file.relativePath) { throw LocalExternalSkillCheckoutError.io(issue) }
            guard seen.insert(file.relativePath).inserted else { throw LocalExternalSkillCheckoutError.io("duplicate") }
            if file.relativePath == "SKILL.md" {
                guard !file.data.contains(0), String(data: file.data, encoding: .utf8) != nil else {
                    throw LocalExternalSkillCheckoutError.missingSkillMarkdown
                }
            }
        }
        return files
    }

    private static func relativeIssue(_ value: String) -> String? {
        if value.isEmpty || value.contains("\0") || value.contains("\\") || value.hasPrefix("/") { return "path" }
        let segments = value.split(separator: "/", omittingEmptySubsequences: false)
        for segment in segments where segment.isEmpty || segment == "." || segment == ".." { return "path" }
        return nil
    }
}

private struct CheckoutIndex: Codable {
    var skills: [String: CheckoutEntry]
}

private struct CheckoutEntry: Codable {
    var slug: String
    var digest: String
    var markdownRelativePath: String
}

private struct CheckoutMarker: Codable {
    var externalID: String
    var digest: String
}
