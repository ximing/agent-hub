public import AgentHubContract
import Darwin
import Foundation

public struct DiscoveryLayout: Equatable, Sendable {
    public var projectRoot: URL
    public var homeRoot: URL
    public var claudeConfigDirectory: URL?
    public var codexHome: URL?
    public var grokHome: URL?

    public init(
        projectRoot: URL,
        homeRoot: URL,
        claudeConfigDirectory: URL? = nil,
        codexHome: URL? = nil,
        grokHome: URL? = nil
    ) {
        self.projectRoot = projectRoot
        self.homeRoot = homeRoot
        self.claudeConfigDirectory = claudeConfigDirectory
        self.codexHome = codexHome
        self.grokHome = grokHome
    }

    public func claudeConfig() -> URL {
        claudeConfigDirectory ?? homeRoot.appendingPathComponent(".claude", isDirectory: true)
    }

    public func codexDirectory() -> URL {
        codexHome ?? homeRoot.appendingPathComponent(".codex", isDirectory: true)
    }

    public func grokDirectory() -> URL {
        grokHome ?? homeRoot.appendingPathComponent(".grok", isDirectory: true)
    }

    public func geminiConfig() -> URL {
        joinedURL(homeRoot, ".gemini/config")
    }

    /// Directory anchor for a logical root. Callers supply the project and home; this does not read `~`.
    public func anchorDirectory(for root: LogicalRoot) -> URL {
        switch root {
        case .claudeProjectCommands:
            return joinedURL(projectRoot, ".claude/commands")
        case .claudeUserCommands:
            return joinedURL(claudeConfig(), "commands")
        case .grokProjectCommands:
            return joinedURL(projectRoot, ".grok/commands")
        case .grokUserCommands:
            return joinedURL(grokDirectory(), "commands")
        case .claudeProjectRules:
            return joinedURL(projectRoot, ".claude/rules")
        case .claudeUserRules:
            return joinedURL(claudeConfig(), "rules")
        case .antigravityProjectRules:
            return joinedURL(projectRoot, ".agents/rules")
        case .antigravityUserRules:
            return joinedURL(geminiConfig(), "rules")
        case .agentsProjectSkills:
            return joinedURL(projectRoot, ".agents/skills")
        case .agentsUserSkills:
            return joinedURL(homeRoot, ".agents/skills")
        case .claudeProjectSkillLink, .claudeProjectSkills:
            return joinedURL(projectRoot, ".claude/skills")
        case .claudeUserSkillLink, .claudeUserSkills:
            return joinedURL(claudeConfig(), "skills")
        case .antigravityUserSkills:
            return joinedURL(geminiConfig(), "skills")
        case .antigravityUserSkillsManifest:
            return geminiConfig()
        case .codexUserPresetSlot:
            return codexDirectory()
        case .codexProjectPresetSlot:
            return joinedURL(projectRoot, ".codex")
        case .cursorUserSkills, .cursorProjectSkills, .opencodeUserSkills, .opencodeProjectSkills,
             .geminiCliUserSkills, .geminiCliProjectSkills, .githubCopilotUserSkills, .githubCopilotProjectSkills,
             .openclawUserSkills, .openclawProjectSkills, .traeUserSkills, .traeProjectSkills,
             .kimiUserSkills, .kimiProjectSkills, .piUserSkills, .piProjectSkills,
             .qoderUserSkills, .qoderProjectSkills, .traeCnUserSkills, .traeCnProjectSkills,
             .zcodeUserSkills, .zcodeProjectSkills, .hermesUserSkills, .hermesProjectSkills,
             .workbuddyUserSkills, .workbuddyProjectSkills, .deepseekHarnessUserSkills, .deepseekHarnessProjectSkills,
             .catpawUserSkills, .catpawProjectSkills:
            guard let anchored = SkillAgentCatalog.anchor(for: root, home: homeRoot, project: projectRoot) else {
                preconditionFailure("Missing skill directory for \(root.rawValue)")
            }
            return anchored
        }
    }
}

public struct DiscoveredNode: Equatable, Sendable {
    public var logicalRoot: String
    public var relativePath: String
    public var kind: String
    public var sha256: String?
    public var device: UInt64
    public var inode: UInt64
    public var linkCount: Int
    public var mode: String
    /// Stored link text. Not a canonicalized target path.
    public var linkTarget: String?

    public init(
        logicalRoot: String,
        relativePath: String,
        kind: String,
        sha256: String?,
        device: UInt64,
        inode: UInt64,
        linkCount: Int,
        mode: String,
        linkTarget: String?
    ) {
        self.logicalRoot = logicalRoot
        self.relativePath = relativePath
        self.kind = kind
        self.sha256 = sha256
        self.device = device
        self.inode = inode
        self.linkCount = linkCount
        self.mode = mode
        self.linkTarget = linkTarget
    }
}

public struct DiscoveryReport: Equatable, Sendable {
    public var nodes: [DiscoveredNode]
    public var rootIdentityDigest: String

    public init(nodes: [DiscoveredNode], rootIdentityDigest: String) {
        self.nodes = nodes
        self.rootIdentityDigest = rootIdentityDigest
    }
}

public enum RootIdentity {
    /// Directory inodes for the caller-supplied project and home. Missing anchors stay `missing`.
    public static func hex(layout: DiscoveryLayout) throws -> String {
        let entries: [(String, URL)] = [
            ("project", layout.projectRoot),
            ("home", layout.homeRoot),
            ("claudeConfig", layout.claudeConfig()),
            ("codexHome", layout.codexDirectory()),
            ("grokHome", layout.grokDirectory()),
            ("geminiConfig", layout.geminiConfig()),
        ]
        var lines: [String] = []
        for (name, url) in entries.sorted(by: { $0.0 < $1.0 }) {
            try RealAgentGuard.check(url)
            lines.append(try line(name: name, url: url))
        }
        return HubDigest.sha256Hex(Data(lines.joined(separator: "\n").utf8))
    }

    private static func line(name: String, url: URL) throws -> String {
        var info = stat()
        let rc = url.withUnsafeFileSystemRepresentation { pointer -> Int32 in
            guard let pointer else { return -1 }
            return Darwin.lstat(pointer, &info)
        }
        if rc != 0 {
            if errno == ENOENT {
                return "\(name)\tmissing"
            }
            throw DeploymentPathError.io("lstat \(name): \(String(cString: strerror(errno)))")
        }
        if posixKind(info.st_mode) == "symlink" {
            throw DeploymentPathError.symlinkRoot(name)
        }
        if posixKind(info.st_mode) != "directory" {
            throw DeploymentPathError.io("\(name) is not a directory")
        }
        var fs = statfs()
        if statfs(url.path, &fs) != 0 {
            throw DeploymentPathError.io("statfs \(name): \(String(cString: strerror(errno)))")
        }
        let device = UInt64(UInt32(bitPattern: info.st_dev))
        let inode = UInt64(info.st_ino)
        return "\(name)\t\(device)\t\(inode)\t\(fs.f_fsid.val.0)\t\(fs.f_fsid.val.1)"
    }
}

public enum SkillPaths {
    public static func packageDirectory(layout: DiscoveryLayout, userScope: Bool, slug: String) -> URL {
        let root = userScope
            ? layout.anchorDirectory(for: .agentsUserSkills)
            : layout.anchorDirectory(for: .agentsProjectSkills)
        return root.appendingPathComponent(slug, isDirectory: true)
    }

    /// Lexical relative path. Does not call realpath and does not merge the link with the package.
    public static func relativeLink(fromDirectory: URL, to target: URL) -> String {
        let from = fromDirectory.path.split(separator: "/").map(String.init)
        let toParts = target.path.split(separator: "/").map(String.init)
        var index = 0
        while index < from.count, index < toParts.count, from[index] == toParts[index] {
            index += 1
        }
        let parts = Array(repeating: "..", count: from.count - index) + toParts[index...]
        return parts.isEmpty ? "." : parts.joined(separator: "/")
    }
}

/// Reads only the directories under the supplied project and home.
public struct AgentDiscovery: Sendable {
    public var layout: DiscoveryLayout

    public init(layout: DiscoveryLayout) {
        self.layout = layout
    }

    public func discover() throws -> DiscoveryReport {
        try Task.checkCancellation()
        try RealAgentGuard.check(layout.projectRoot)
        try RealAgentGuard.check(layout.homeRoot)
        let digest = try RootIdentity.hex(layout: layout)
        var nodes: [DiscoveredNode] = []
        // Native Claude directory roots alias legacy link-entry locations. The
        // legacy scanner keeps one node per location; product inventory is separate.
        for root in LogicalRoot.allCases where root != .claudeProjectSkills && root != .claudeUserSkills {
            let anchor = layout.anchorDirectory(for: root)
            try RealAgentGuard.check(anchor)
            try walk(anchor: anchor, logicalRoot: root.rawValue, prefix: "", into: &nodes)
        }
        nodes.sort { lhs, rhs in
            if lhs.logicalRoot != rhs.logicalRoot { return lhs.logicalRoot < rhs.logicalRoot }
            return lhs.relativePath < rhs.relativePath
        }
        return DiscoveryReport(nodes: nodes, rootIdentityDigest: digest)
    }

    private func walk(anchor: URL, logicalRoot: String, prefix: String, into nodes: inout [DiscoveredNode]) throws {
        try Task.checkCancellation()
        if nodes.count > 10_000 {
            throw DeploymentPathError.io("discovery stopped after 10000 entries")
        }
        var info = stat()
        let rc = anchor.withUnsafeFileSystemRepresentation { pointer -> Int32 in
            guard let pointer else { return -1 }
            return Darwin.lstat(pointer, &info)
        }
        if rc != 0 {
            if errno == ENOENT { return }
            throw DeploymentPathError.io("lstat \(anchor.path): \(String(cString: strerror(errno)))")
        }
        let kind = posixKind(info.st_mode)
        if !prefix.isEmpty || kind != "directory" {
            if let node = try node(url: anchor, info: info, logicalRoot: logicalRoot, relativePath: prefix) {
                nodes.append(node)
            }
            if kind != "directory" {
                return
            }
        }
        if kind == "symlink" {
            return
        }
        let children = try FileManager.default.contentsOfDirectory(
            at: anchor,
            includingPropertiesForKeys: nil,
            options: [.skipsSubdirectoryDescendants]
        )
        for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = child.lastPathComponent
            if name == ".filebackend" || name == ".agenthub" || name == "deployment.lock" {
                continue
            }
            let relative = prefix.isEmpty ? name : prefix + "/" + name
            try walk(anchor: child, logicalRoot: logicalRoot, prefix: relative, into: &nodes)
        }
    }

    private func node(url: URL, info: stat, logicalRoot: String, relativePath: String) throws -> DiscoveredNode? {
        if relativePath.isEmpty { return nil }
        let kind = posixKind(info.st_mode)
        var digest: String?
        var linkTarget: String?
        if kind == "file" {
            // A fresh open starts at offset 0; the helper consumes this fd to EOF.
            let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            if fd < 0 {
                return nil
            }
            defer { _ = Darwin.close(fd) }
            digest = try HubDigest.sha256Hex(fd: fd)
        } else if kind == "symlink" {
            linkTarget = try readSymbolicLink(url)
            digest = HubDigest.sha256Hex(Data((linkTarget ?? "").utf8))
        }
        return DiscoveredNode(
            logicalRoot: logicalRoot,
            relativePath: relativePath,
            kind: kind,
            sha256: digest,
            device: UInt64(UInt32(bitPattern: info.st_dev)),
            inode: UInt64(info.st_ino),
            linkCount: Int(info.st_nlink),
            mode: permissionMode(info.st_mode),
            linkTarget: linkTarget
        )
    }
}
