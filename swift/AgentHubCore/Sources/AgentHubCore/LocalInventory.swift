import Foundation

/// Local discovery identities never contain a server asset or binding identity.
public enum LocalAgentProduct: String, Codable, CaseIterable, Sendable {
    case claude, codex, grok, antigravity
    case cursor, opencode
    case geminiCli = "gemini_cli"
    case githubCopilot = "github_copilot"
    case openclaw, trae, cline, kimi, pi, qoder
    case traeCn = "trae_cn"
    case zcode, hermes, workbuddy
    case deepseekHarness = "deepseek_harness"
    case catpaw

    public var displayName: String {
        if let name = SkillAgentCatalog.displayName(for: self) { return name }
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .grok: return "Grok"
        case .antigravity: return "Antigravity"
        default: return rawValue
        }
    }
}

public struct LocalAgentProfile: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var product: LocalAgentProduct
    public var label: String
    public var configurationRoot: URL
    public var version: String?

    public init(id: String? = nil, product: LocalAgentProduct, label: String? = nil, configurationRoot: URL, version: String? = nil) {
        self.id = id ?? inventoryID("profile", product.rawValue, configurationRoot.path)
        self.product = product
        self.label = label ?? product.displayName
        self.configurationRoot = configurationRoot.standardizedFileURL
        self.version = version
    }
}

public struct InventoryProject: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var directory: URL
    public init(id: String? = nil, name: String? = nil, directory: URL) {
        self.id = id ?? inventoryID("project", directory.path)
        self.name = name ?? directory.lastPathComponent
        self.directory = directory.standardizedFileURL
    }
}

public struct InventoryScope: Codable, Equatable, Hashable, Sendable {
    public var projectID: String?
    public var label: String
    public init(projectID: String? = nil, label: String) {
        self.projectID = projectID
        self.label = label
    }
    public static let global = InventoryScope(label: "全局")
}

public enum InventoryFormat: String, Codable, CaseIterable, Sendable {
    case skills, commands, rules, codexPresets, antigravityManifest, grokConfiguration
}

public struct InventoryRoot: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var profileID: String
    public var scope: InventoryScope
    /// Asset directory, or the exact configuration file for a manifest/preset adapter.
    public var directory: URL
    public var format: InventoryFormat
    public var ruleEvidence: String
    /// Means this version's discovery rule is known; never means this installation was executed.
    public var readerVerified: Bool
    public init(id: String? = nil, profileID: String, scope: InventoryScope = .global, directory: URL, format: InventoryFormat, ruleEvidence: String = "读取规则尚未确认", readerVerified: Bool = false) {
        self.id = id ?? inventoryID("root", profileID, scope.projectID ?? "global", directory.path, format.rawValue)
        self.profileID = profileID
        self.scope = scope
        self.directory = directory.standardizedFileURL
        self.format = format
        self.ruleEvidence = ruleEvidence
        self.readerVerified = readerVerified
    }
}

/// This catalog describes input locations only. It is deliberately independent of writable LogicalRoot.
public enum InventoryCatalog {
    /// Old manifests lack profile/project identity. Ambiguous roots are deliberately omitted.
    public static func managementSource(manifestURL: URL, roots: [InventoryRoot], profiles: [LocalAgentProfile]) -> InventoryManagementSource {
        var candidates: [String: [URL]] = [:]
        for root in roots {
            guard let profile = profiles.first(where: { $0.id == root.profileID }) else { continue }
            let global = root.scope.projectID == nil
            let logical: String?
            let location: URL
            switch root.format {
            case .skills:
                if profile.product == .claude {
                    logical = global ? "claudeUserSkillLink" : "claudeProjectSkillLink"
                } else if root.directory.lastPathComponent == "skills" && root.directory.deletingLastPathComponent().lastPathComponent == ".agents" {
                    logical = global ? "agentsUserSkills" : "agentsProjectSkills"
                } else { logical = nil }
                location = root.directory
            case .commands:
                if profile.product == .claude { logical = global ? "claudeUserCommands" : "claudeProjectCommands" }
                else if profile.product == .grok && (global ? root.directory.deletingLastPathComponent() == profile.configurationRoot : root.directory.deletingLastPathComponent().lastPathComponent == ".grok") {
                    logical = global ? "grokUserCommands" : "grokProjectCommands"
                } else { logical = nil }
                location = root.directory
            case .rules:
                if profile.product == .claude { logical = global ? "claudeUserRules" : "claudeProjectRules" }
                else if profile.product == .antigravity { logical = global ? "antigravityUserRules" : "antigravityProjectRules" }
                else { logical = nil }
                location = root.directory
            case .codexPresets:
                logical = global ? "codexUserPresetSlot" : "codexProjectPresetSlot"
                location = root.directory.deletingLastPathComponent()
            case .antigravityManifest:
                // This logical root is a manifest slot, not a package path. The old
                // record alone cannot identify entries[].path, so do not invent one.
                logical = nil
                location = root.directory.deletingLastPathComponent()
            case .grokConfiguration: logical = nil; location = root.directory
            }
            if let logical { candidates[logical, default: []].append(location) }
        }
        var locations: [String: URL] = [:]
        for (logical, values) in candidates {
            // Compare byte identities, not normalized Swift String equality.
            if Set(values.map { inventoryID($0.path) }).count == 1 { locations[logical] = values.first }
        }
        return InventoryManagementSource(manifestURL: manifestURL, locations: locations)
    }

    public static func standard(home: URL, projects: [InventoryProject] = []) -> (profiles: [LocalAgentProfile], roots: [InventoryRoot]) {
        let profiles = LocalAgentProduct.allCases.map { product in
            LocalAgentProfile(product: product, configurationRoot: joinedURL(home, SkillAgentCatalog.configurationRelative(product)))
        }
        return (profiles, profiles.flatMap { roots(profile: $0, projects: projects, home: home) })
    }

    public static func roots(profile: LocalAgentProfile, projects: [InventoryProject] = [], home: URL) -> [InventoryRoot] {
        let verifiedVersions: [LocalAgentProduct: String] = [.claude: "2.1.331", .codex: "0.171.0", .grok: "1.0.92", .antigravity: "1.5.16"]
        var result: [InventoryRoot] = []
        func append(_ directory: URL, _ format: InventoryFormat, _ scope: InventoryScope, _ evidence: String, verified: Bool = false) {
            result.append(InventoryRoot(profileID: profile.id, scope: scope, directory: directory, format: format,
                ruleEvidence: evidence + (profile.version == nil ? "；本机版本未知" : "；版本 \(profile.version!)"),
                readerVerified: verified && profile.version == verifiedVersions[profile.product]))
        }
        let config = profile.configurationRoot
        switch profile.product {
        case .claude:
            append(joinedURL(config, "skills"), .skills, .global, "Claude 原生 skills 入口；仓库 D-16", verified: true)
            append(joinedURL(config, "commands"), .commands, .global, "Claude 原生 commands Markdown；运行可用性未验证")
            append(joinedURL(config, "rules"), .rules, .global, "Claude 原生 rules Markdown；条件与优先级未验证")
        case .codex:
            append(joinedURL(home, ".agents/skills"), .skills, .global, "Codex 共享 .agents/skills；仓库 D-16", verified: true)
            append(joinedURL(config, "skills"), .skills, .global, "Codex 配置目录 skills；版本读取规则待确认")
            // These are native templates, never reclassified as skills or commands.
            append(joinedURL(config, "config.toml"), .codexPresets, .global, "Codex tui.presets 原生配置槽；读取规则未验证")
        case .grok:
            append(joinedURL(home, ".agents/skills"), .skills, .global, "Grok 共享 .agents/skills；仓库 D-16", verified: true)
            append(joinedURL(config, "skills"), .skills, .global, "Grok 原生 skills；仓库固定源码", verified: true)
            append(joinedURL(config, "commands"), .commands, .global, "Grok 原生 commands Markdown；运行可用性未验证")
            append(joinedURL(home, ".agents/commands"), .commands, .global, "Grok 共享原生 commands；仓库固定源码")
            append(joinedURL(config, "config.toml"), .grokConfiguration, .global, "Grok skills.paths/ignore/disabled 与 compat 声明；环境与远端覆盖未知")
            for vendor in [".claude", ".cursor"] {
                append(joinedURL(home, vendor + "/skills"), .skills, .global, "Grok 兼容来源 \(vendor)；compat 开关及环境覆盖待确认")
                append(joinedURL(home, vendor + "/commands"), .commands, .global, "Grok 兼容 commands 来源 \(vendor)；compat 开关及环境覆盖待确认")
            }
        case .antigravity:
            // ~/.agents/skills is NOT an implicit Antigravity global source. A manifest
            // must provide its reading edge; merely sharing a package grants no reader.
            append(joinedURL(config, "skills"), .skills, .global, "Antigravity 原生 skills 目录")
            append(joinedURL(config, "skills.json"), .antigravityManifest, .global, "Antigravity skills.json entries[].path；仓库 D-16")
            append(joinedURL(config, "rules"), .rules, .global, "Antigravity 原生 rules Markdown；触发与优先级待确认")
        default:
            if let agent = SkillAgentCatalog.additional(profile.product) {
                append(joinedURL(home, agent.userRelative), .skills, .global, "\(agent.displayName) skills 目录；客户端进程未运行")
            }
        }
        for project in projects {
            let scope = InventoryScope(projectID: project.id, label: project.name)
            switch profile.product {
            case .claude:
                append(joinedURL(project.directory, ".claude/skills"), .skills, scope, "Claude 项目 skills 入口；仓库 D-16", verified: true)
                append(joinedURL(project.directory, ".claude/commands"), .commands, scope, "Claude 项目 commands Markdown")
                append(joinedURL(project.directory, ".claude/rules"), .rules, scope, "Claude 项目 rules Markdown；条件与优先级未验证")
            case .codex:
                append(joinedURL(project.directory, ".agents/skills"), .skills, scope, "Codex 项目共享 skills；仓库 D-16", verified: true)
                append(joinedURL(project.directory, ".codex/config.toml"), .codexPresets, scope, "Codex 项目 tui.presets 配置槽；读取规则未验证")
            case .grok:
                append(joinedURL(project.directory, ".agents/skills"), .skills, scope, "Grok 项目共享 skills；仓库 D-16", verified: true)
                append(joinedURL(project.directory, ".grok/skills"), .skills, scope, "Grok 项目原生 skills；信任与优先级未确认")
                append(joinedURL(project.directory, ".grok/commands"), .commands, scope, "Grok 项目 commands Markdown")
                append(joinedURL(project.directory, ".agents/commands"), .commands, scope, "Grok 项目共享 commands Markdown")
                for vendor in [".claude", ".cursor"] {
                    append(joinedURL(project.directory, vendor + "/skills"), .skills, scope, "Grok 项目兼容来源 \(vendor)；compat 与项目信任待确认")
                    append(joinedURL(project.directory, vendor + "/commands"), .commands, scope, "Grok 项目兼容 commands \(vendor)；compat 与项目信任待确认")
                }
            case .antigravity:
                append(joinedURL(project.directory, ".agents/skills"), .skills, scope, "Antigravity 项目共享 skills；仓库 D-16", verified: true)
                append(joinedURL(project.directory, ".agents/rules"), .rules, scope, "Antigravity 项目 rules Markdown；触发与优先级未验证")
            default:
                if let agent = SkillAgentCatalog.additional(profile.product) {
                    append(joinedURL(project.directory, agent.projectRelative), .skills, scope, "\(agent.displayName) 项目 skills 目录；客户端进程未运行")
                }
            }
        }
        return result
    }
}

public enum LocalAssetKind: String, Codable, CaseIterable, Sendable { case skill, command, rule, prompt }
public enum InstalledAssetState: String, Codable, Sendable { case present, metadataInvalid, stale }
public enum AssetVisibility: String, Codable, Sendable { case discoverable, disabled, shadowed, unresolved, unknown }
public enum InventoryCoverage: String, Codable, Sendable { case complete, partial, denied, canceled, limitReached }
public enum InventoryScanPhase: String, Sendable { case started, finished }

/// Privacy-safe progress for one generation; callbacks contain neither paths nor content.
public struct InventoryScanProgress: Equatable, Sendable {
    public let generation: UInt64
    public let rootID: String
    public let phase: InventoryScanPhase
    public let completed: Int
    public let total: Int
    public let coverage: InventoryCoverage?
}
public enum InventoryIssueKind: String, Codable, Sendable {
    case unauthorized, missing, permissionDenied, brokenLink, linkCycle, metadataInvalid, changedDuringScan, limitReached, canceled, unsupportedNode, io
}

public struct InventoryIssue: Identifiable, Equatable, Sendable {
    public let id: String
    public let rootID: String
    public let entryURL: URL
    public let kind: InventoryIssueKind
    public let message: String
    public let makesIncomplete: Bool
    public init(rootID: String, entryURL: URL, kind: InventoryIssueKind, message: String, makesIncomplete: Bool = true) {
        id = inventoryID(rootID, entryURL.path, kind.rawValue)
        self.rootID = rootID; self.entryURL = entryURL; self.kind = kind
        self.message = message; self.makesIncomplete = makesIncomplete
    }
}

public struct LocalAsset: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var kind: LocalAssetKind
    public var summary: String
    public var instanceIDs: [String]
}

public struct InstalledAssetInstance: Identifiable, Equatable, Sendable {
    public var id: String
    public var assetID: String
    public var entityURL: URL
    public var slot: String?
    public var rootIDs: [String]
    public var source: String
    public var state: InstalledAssetState
    /// Device/inode at this scan, never a permanent ownership key.
    public var physicalIdentity: String
    public var metadataIssues: [String]
    /// Relative names only; scripts and references remain contents of this one package.
    public var packageFiles: [String] = []
    public var packageFilesComplete: Bool = false
    public var runtimeVerified: Bool = false
}

public struct AssetExposure: Identifiable, Equatable, Sendable {
    public var id: String
    public var profileID: String
    public var instanceID: String?
    public var rootID: String
    public var scope: InventoryScope
    public var entryURL: URL
    public var resolvedURL: URL?
    public var linkTarget: String?
    public var visibility: AssetVisibility
    public var ruleEvidence: String
    public var slot: String?
    /// lstat identity of the entry (separate from its resolved physical entity).
    public var entryPhysicalIdentity: String? = nil
    public var stale: Bool = false
}

public struct RootScanResult: Identifiable, Equatable, Sendable {
    public var id: String { rootID }
    public var rootID: String
    public var scanGeneration: UInt64
    public var startedAt: Date
    public var finishedAt: Date
    public var coverage: InventoryCoverage
    public var observedInstanceIDs: [String]
    public var issues: [InventoryIssue]
}

/// A precise, explicitly authorized historical manifest. The old schema cannot prove
/// an account, cloud asset, binding, or current content ownership.
public struct InventoryManagementSource: Sendable {
    public let manifestURL: URL
    public let locations: [String: URL]
    public init(manifestURL: URL, locations: [String: URL]) {
        self.manifestURL = manifestURL; self.locations = locations
    }
}

public enum InventoryHistoryState: String, Sendable { case unverified, missing, unconfirmed }
public struct InventoryManagementRecord: Identifiable, Equatable, Sendable {
    public let id: String
    public let entryURL: URL
    public let instanceID: String?
    public let state: InventoryHistoryState
    public let message: String
}

public struct LocalInventorySnapshot: Equatable, Sendable {
    public var generation: UInt64
    public var createdAt: Date
    public var profiles: [LocalAgentProfile]
    public var roots: [RootScanResult]
    public var assets: [LocalAsset]
    public var instances: [InstalledAssetInstance]
    public var exposures: [AssetExposure]
    public var managementRecords: [InventoryManagementRecord]
    public var issues: [InventoryIssue] { roots.flatMap(\.issues) }
    public var confirmedInstanceCount: Int { instances.filter { $0.state != .stale }.count }
    public var staleInstanceCount: Int { instances.filter { $0.state == .stale }.count }
    public var isComplete: Bool { roots.allSatisfy { $0.coverage == .complete } }

    public init(generation: UInt64 = 0, createdAt: Date = Date(), profiles: [LocalAgentProfile] = [], roots: [RootScanResult] = [], assets: [LocalAsset] = [], instances: [InstalledAssetInstance] = [], exposures: [AssetExposure] = [], managementRecords: [InventoryManagementRecord] = []) {
        self.generation = generation; self.createdAt = createdAt; self.profiles = profiles; self.roots = roots
        self.assets = assets; self.instances = instances; self.exposures = exposures
        self.managementRecords = managementRecords
    }
    public func instances(for assetID: String) -> [InstalledAssetInstance] { instances.filter { $0.assetID == assetID } }
    public func exposures(for instanceID: String) -> [AssetExposure] { exposures.filter { $0.instanceID == instanceID } }
    /// nil selects all contexts. A project includes inherited global entries without asserting precedence.
    public func exposures(profileID: String, projectID: String? = nil) -> [AssetExposure] {
        exposures.filter { $0.profileID == profileID && (projectID == nil || $0.scope.projectID == nil || $0.scope.projectID == projectID) }
    }
    public func confirmedCount(profileID: String, projectID: String? = nil, discoverableOnly: Bool = false) -> Int {
        let present = Set(instances.filter { $0.state != .stale }.map(\.id))
        return Set(exposures(profileID: profileID, projectID: projectID).filter {
            !$0.stale && (!discoverableOnly || $0.visibility == .discoverable)
        }.compactMap(\.instanceID)).intersection(present).count
    }
}

func inventoryID(_ components: String...) -> String {
    // Length prefixes preserve byte-sensitive paths (including NFC/NFD) and avoid separator collisions.
    let bytes = components.reduce(into: Data()) { data, value in
        let raw = Data(value.utf8)
        data.append(Data("\(raw.count):".utf8)); data.append(raw)
    }
    return HubDigest.sha256Hex(bytes)
}
