import Foundation
import AgentHubContract

/// Read-only checkout of an account Skill head under `~/.agent-hub`.
/// The visible path stays `~/.agent-hub/skills/<accountID>/<slug>`. Its bytes live in the central entity.
public enum LocalSkillCheckoutError: Error, Equatable, Sendable {
    case invalidLocation
    case missingSkillMarkdown
    case missingInlineText(String)
    case occupiedDirectory
    case externalModification
    case io(String)
}

public struct LocalSkillCheckoutFile: Equatable, Sendable {
    public var relativePath: String
    public var text: String?
    public var executable: Bool

    public init(relativePath: String, text: String?, executable: Bool) {
        self.relativePath = relativePath
        self.text = text
        self.executable = executable
    }
}

public struct LocalSkillCheckoutRecord: Equatable, Sendable {
    public var assetID: String
    public var slug: String
    public var revisionID: String
    public var markdownURL: URL
}

/// Writes Skill packages beneath `home/.agent-hub/skills/<accountID>/<slug>`, as a symlink to the central entity.
public struct LocalSkillCheckoutStore: Sendable {
    public let home: URL

    public init(home: URL) {
        self.home = home
    }

    public func markdownURL(accountID: String, slug: String) -> URL? {
        guard let directory = skillDirectory(accountID: accountID, slug: slug) else { return nil }
        return directory.appendingPathComponent("SKILL.md")
    }

    public func record(accountID: String, assetID: String) -> LocalSkillCheckoutRecord? {
        guard Id.isValid(assetID), let entry = loadIndex(accountID: accountID)?.assets[assetID],
              Id.isValid(entry.revisionID), Self.relativeIssue(entry.markdownRelativePath) == nil,
              let directory = skillDirectory(accountID: accountID, slug: entry.slug),
              owns(accountID: accountID, assetID: assetID, slug: entry.slug) else { return nil }
        let markdown = skillMarkdownURL(directory: directory, relativePath: entry.markdownRelativePath)
        guard safePath(markdown, allowingLinkAt: directory),
              (try? markdown.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
        if let marker = loadMarker(accountID: accountID, slug: entry.slug), marker.revisionID != entry.revisionID { return nil }
        return LocalSkillCheckoutRecord(assetID: assetID, slug: entry.slug, revisionID: entry.revisionID, markdownURL: markdown)
    }

    @discardableResult
    public func apply(
        accountID: String,
        assetID: String,
        slug: String,
        revisionID: String,
        files: [LocalSkillCheckoutFile],
        serviceURL: String? = nil
    ) throws -> URL {
        guard Id.isValid(accountID), Id.isValid(assetID), Id.isValid(revisionID), Self.isSlug(slug),
              let accountDirectory = accountDirectory(accountID: accountID),
              let destination = skillDirectory(accountID: accountID, slug: slug) else {
            throw LocalSkillCheckoutError.invalidLocation
        }
        let prepared = try Self.preparedFiles(files)
        let markdownRelative = try Self.markdownRelativePath(prepared)
        guard safePath(destination, allowingLinkAt: destination),
              safePath(accountDirectory.appendingPathComponent(".incoming")),
              safePath(accountDirectory.appendingPathComponent(".previous")),
              safePath(accountDirectory.appendingPathComponent("index.json")),
              safePath(accountDirectory.appendingPathComponent("\(slug).checkout.json")) else {
            throw LocalSkillCheckoutError.occupiedDirectory
        }
        if isSymbolicLink(destination) || fileExists(destination) {
            guard owns(accountID: accountID, assetID: assetID, slug: slug) else { throw LocalSkillCheckoutError.occupiedDirectory }
        }
        let oldIndex = loadIndex(accountID: accountID) ?? CheckoutIndex(assets: [:])
        let service = LocalInstallationStore.normalizeServiceURL(
            serviceURL ?? oldIndex.serviceURL ?? ManagedInstallationIdentity.localOnly.serviceURL)
        let oldMarker = loadMarker(accountID: accountID, slug: slug)
        let previous = oldIndex.assets[assetID]
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: accountDirectory, withIntermediateDirectories: true)
        let incoming = accountDirectory.appendingPathComponent(".incoming", isDirectory: true)
        try fileManager.createDirectory(at: incoming, withIntermediateDirectories: true)
        let temporary = incoming.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: temporary) }
        var hashed: [String: Data] = [:]
        for file in prepared {
            let url = try fileURL(root: temporary, relativePath: file.relativePath)
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard let text = file.text else { throw LocalSkillCheckoutError.missingInlineText(file.relativePath) }
            let data = Data(text.utf8)
            try data.write(to: url, options: .atomic)
            try fileManager.setAttributes([.posixPermissions: file.executable ? 0o755 : 0o644], ofItemAtPath: url.path)
            hashed[file.relativePath] = data
        }
        let digest = ContentDigest.tree(hashed)
        let address = hubSkillAddress(serviceURL: service, accountID: accountID, assetID: assetID, channel: .follow)
        let origin = CentralSkillOrigin(kind: "hub", serviceURL: service, accountID: accountID, assetID: assetID,
            pluginID: nil, externalID: nil)
        let publication: CentralCheckoutPublication
        do {
            publication = try publishCentralCheckout(home: home, address: address, origin: origin, slug: slug, digest: digest,
                checkoutRef: checkoutRef(accountID: accountID, assetID: assetID), compatDirectory: destination,
                temporary: temporary, ownsCompat: true)
        } catch let error as CentralCheckoutPublishError {
            throw Self.checkoutError(error)
        }
        var markerWritten = false
        do {
            try writeMarker(CheckoutMarker(assetID: assetID, revisionID: revisionID), accountID: accountID, slug: slug)
            markerWritten = true
            var index = oldIndex
            index.serviceURL = service
            index.assets[assetID] = CheckoutEntry(slug: slug, revisionID: revisionID, markdownRelativePath: markdownRelative)
            try writeIndex(index, accountID: accountID)
        } catch {
            try? publication.rollback()
            if let oldMarker {
                try? writeMarker(oldMarker, accountID: accountID, slug: slug)
            } else if markerWritten, let url = markerURL(accountID: accountID, slug: slug) {
                try? fileManager.removeItem(at: url)
            }
            throw LocalSkillCheckoutError.io("record")
        }
        if let previous, previous.slug != slug {
            removeOwnedDirectory(accountID: accountID, assetID: assetID, slug: previous.slug)
        }
        return skillMarkdownURL(directory: destination, relativePath: markdownRelative)
    }

    public func remove(accountID: String, assetIDs: Set<String>) {
        guard Id.isValid(accountID), var index = loadIndex(accountID: accountID) else { return }
        for assetID in assetIDs {
            guard let entry = index.assets[assetID] else { continue }
            removeOwnedDirectory(accountID: accountID, assetID: assetID, slug: entry.slug)
            let service = index.serviceURL ?? ManagedInstallationIdentity.localOnly.serviceURL
            let address = hubSkillAddress(serviceURL: service, accountID: accountID, assetID: assetID, channel: .follow)
            removeCentralCheckoutRef(home: home, address: address, checkoutRef: checkoutRef(accountID: accountID, assetID: assetID))
            index.assets.removeValue(forKey: assetID)
        }
        try? writeIndex(index, accountID: accountID)
    }

    public func prune(accountID: String, keeping: Set<String>) {
        guard let index = loadIndex(accountID: accountID) else { return }
        remove(accountID: accountID, assetIDs: Set(index.assets.keys).subtracting(keeping))
    }

    private func owns(accountID: String, assetID: String, slug: String) -> Bool {
        if let marker = loadMarker(accountID: accountID, slug: slug) { return marker.assetID == assetID }
        if let entry = loadIndex(accountID: accountID)?.assets[assetID], entry.slug == slug { return true }
        return false
    }

    private func removeOwnedDirectory(accountID: String, assetID: String, slug: String) {
        guard let directory = skillDirectory(accountID: accountID, slug: slug),
              safePath(directory, allowingLinkAt: directory),
              let marker = loadMarker(accountID: accountID, slug: slug), marker.assetID == assetID else { return }
        try? parkOwnedCheckoutNode(directory)
        if let markerURL = markerURL(accountID: accountID, slug: slug) {
            try? FileManager.default.removeItem(at: markerURL)
        }
    }

    private func checkoutRef(accountID: String, assetID: String) -> String {
        "hub:\(accountID):\(assetID)"
    }

    private func accountDirectory(accountID: String) -> URL? {
        guard Id.isValid(accountID) else { return nil }
        return home.appendingPathComponent(".agent-hub", isDirectory: true)
            .appendingPathComponent("skills", isDirectory: true)
            .appendingPathComponent(accountID, isDirectory: true)
    }

    private func skillDirectory(accountID: String, slug: String) -> URL? {
        guard Self.isSlug(slug), let accountDirectory = accountDirectory(accountID: accountID) else { return nil }
        return accountDirectory.appendingPathComponent(slug, isDirectory: true)
    }

    private func markerURL(accountID: String, slug: String) -> URL? {
        guard let accountDirectory = accountDirectory(accountID: accountID), Self.isSlug(slug) else { return nil }
        return accountDirectory.appendingPathComponent("\(slug).checkout.json")
    }

    private func indexURL(accountID: String) -> URL? {
        accountDirectory(accountID: accountID)?.appendingPathComponent("index.json")
    }

    private func loadIndex(accountID: String) -> CheckoutIndex? {
        guard let url = indexURL(accountID: accountID), safePath(url), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CheckoutIndex.self, from: data)
    }

    private func loadMarker(accountID: String, slug: String) -> CheckoutMarker? {
        guard let url = markerURL(accountID: accountID, slug: slug), safePath(url), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CheckoutMarker.self, from: data)
    }

    private func writeIndex(_ index: CheckoutIndex, accountID: String) throws {
        guard let url = indexURL(accountID: accountID), safePath(url) else { throw LocalSkillCheckoutError.invalidLocation }
        try JSONEncoder().encode(index).write(to: url, options: .atomic)
    }

    private func writeMarker(_ marker: CheckoutMarker, accountID: String, slug: String) throws {
        guard let url = markerURL(accountID: accountID, slug: slug), safePath(url) else { throw LocalSkillCheckoutError.invalidLocation }
        try JSONEncoder().encode(marker).write(to: url, options: .atomic)
    }

    private func fileExists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    /// Reject links beneath home. The owned skill directory may be a symlink to one central entity.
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
            throw LocalSkillCheckoutError.invalidLocation
        }
        return url
    }

    private func skillMarkdownURL(directory: URL, relativePath: String) -> URL {
        relativePath.split(separator: "/").reduce(directory) { $0.appendingPathComponent(String($1)) }
    }

    private static func checkoutError(_ error: CentralCheckoutPublishError) -> LocalSkillCheckoutError {
        switch error {
        case .occupied: return .occupiedDirectory
        case .modified: return .externalModification
        case .io(let message): return .io(message)
        }
    }

    private static func isSlug(_ value: String) -> Bool {
        value.range(of: #"^[a-z0-9]+(?:-[a-z0-9]+)*$"#, options: .regularExpression) != nil
    }

    private static func markdownRelativePath(_ files: [LocalSkillCheckoutFile]) throws -> String {
        if files.contains(where: { $0.relativePath == "SKILL.md" && $0.text != nil }) { return "SKILL.md" }
        guard let nested = files.first(where: { $0.relativePath.hasSuffix("/SKILL.md") && $0.text != nil }) else {
            throw LocalSkillCheckoutError.missingSkillMarkdown
        }
        return nested.relativePath
    }

    private static func preparedFiles(_ files: [LocalSkillCheckoutFile]) throws -> [LocalSkillCheckoutFile] {
        guard !files.isEmpty else { throw LocalSkillCheckoutError.missingSkillMarkdown }
        var seen = Set<String>()
        for file in files {
            if let issue = relativeIssue(file.relativePath) { throw LocalSkillCheckoutError.io(issue) }
            guard seen.insert(file.relativePath).inserted else { throw LocalSkillCheckoutError.io("duplicate") }
            if file.text == nil { throw LocalSkillCheckoutError.missingInlineText(file.relativePath) }
        }
        return files
    }

    private static func relativeIssue(_ value: String) -> String? {
        if value.isEmpty || value.contains("\0") || value.contains("\\") || value.hasPrefix("/") { return "path" }
        let segments = value.split(separator: "/", omittingEmptySubsequences: false)
        for segment in segments {
            if segment.isEmpty || segment == "." || segment == ".." { return "path" }
        }
        return nil
    }
}

private struct CheckoutIndex: Codable {
    var serviceURL: String? = nil
    var assets: [String: CheckoutEntry]
}

private struct CheckoutEntry: Codable {
    var slug: String
    var revisionID: String
    var markdownRelativePath: String
}

private struct CheckoutMarker: Codable {
    var assetID: String
    var revisionID: String
}
