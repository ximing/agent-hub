import AgentHubContract
import FileBackend
import Foundation

public struct ManagedInstallationIdentity: Codable, Equatable, Sendable {
    public static let localOnly = ManagedInstallationIdentity(serviceURL: "https://local.agenthub.invalid",
        accountID: "00000000-0000-4000-8000-000000000001", deviceID: "00000000-0000-4000-8000-000000000002")
    public let serviceURL: String
    public let accountID: String
    public let deviceID: String
    public init(serviceURL: String, accountID: String, deviceID: String) {
        self.serviceURL = LocalInstallationStore.normalizeServiceURL(serviceURL)
        self.accountID = accountID; self.deviceID = deviceID
    }
}

public enum ManagedInstallationOrigin: Codable, Equatable, Sendable {
    /// Explicitly adopted, verified Hub checkout; never claims a server deployment receipt.
    case hubCheckout
    case hubRevision(assetID: String, revisionID: String, bindingID: String?, planID: String,
                     operationID: String, attemptID: String, ownerSetDigest: String, targetGroupID: String)
    case externalPlugin(pluginID: String, externalID: String, externalName: String, hubAssetID: String?,
                        upstreamVersion: String?, contentDigest: String)
}

/// A local target selection, not a server-supplied path or an inventory read grant.
public struct ManagedInstallationAuthorization: Equatable, Sendable {
    public let home: URL
    public let product: LocalAgentProduct
    public let projectDirectory: URL?
    public let configurationRoot: URL
    public let rootURL: URL
    public let logicalRoot: String
    public let scope: InventoryScope
    public let manifestURL: URL?

    public init(home: URL = URL(fileURLWithPath: NSHomeDirectory()), product: LocalAgentProduct,
                projectDirectory: URL? = nil, configurationRoot: URL? = nil,
                useNativeGlobalDirectory: Bool = false) throws {
        guard home.isFileURL, home.path.hasPrefix("/"), home.path != "/", !home.path.contains("\0"),
              projectDirectory == nil || (projectDirectory!.isFileURL && projectDirectory!.path != "/" && !projectDirectory!.path.contains("\0")
                && managedCanonicalURL(projectDirectory!).path != managedCanonicalURL(home).path),
              configurationRoot == nil || (configurationRoot!.isFileURL && configurationRoot!.path != "/" && !configurationRoot!.path.contains("\0")) else {
            throw ManagedInstallationError.invalidAuthorization
        }
        self.home = home.standardizedFileURL; self.product = product
        self.projectDirectory = projectDirectory?.standardizedFileURL
        let config = configurationRoot ?? joinedURL(home, SkillAgentCatalog.configurationRelative(product))
        self.configurationRoot = config.standardizedFileURL
        if let projectDirectory {
            let project = InventoryProject(directory: projectDirectory)
            scope = InventoryScope(projectID: project.id, label: project.name)
            manifestURL = nil
            if let agent = SkillAgentCatalog.additional(product) {
                rootURL = joinedURL(projectDirectory, agent.projectRelative)
                logicalRoot = agent.projectRoot.rawValue
            } else if product == .claude {
                rootURL = joinedURL(projectDirectory, ".claude/skills"); logicalRoot = "claudeProjectSkills"
            } else if product == .codex || product == .grok || product == .antigravity {
                rootURL = joinedURL(projectDirectory, ".agents/skills"); logicalRoot = "agentsProjectSkills"
            } else {
                throw ManagedInstallationError.invalidAuthorization
            }
        } else {
            scope = .global
            if let agent = SkillAgentCatalog.additional(product) {
                rootURL = useNativeGlobalDirectory ? joinedURL(config, "skills") : joinedURL(home, agent.userRelative)
                logicalRoot = agent.userRoot.rawValue
                manifestURL = nil
            } else {
                switch product {
                case .claude: rootURL = joinedURL(config, "skills"); logicalRoot = "claudeUserSkills"; manifestURL = nil
                case .codex, .grok: rootURL = useNativeGlobalDirectory ? joinedURL(config, "skills") : joinedURL(home, ".agents/skills"); logicalRoot = "agentsUserSkills"; manifestURL = nil
                case .antigravity:
                    rootURL = joinedURL(config, "skills"); logicalRoot = "antigravityUserSkills"
                    manifestURL = joinedURL(config, "skills.json")
                default:
                    throw ManagedInstallationError.invalidAuthorization
                }
            }
        }
    }
}

/// Background updates and ordinary installs use `preserveUnmanaged`.
/// `replaceSelectedDirectory` overwrites one selected real skill directory, including a directory
/// with no ledger record or one whose bytes no longer match the ledger. It does not follow a symlink,
/// does not touch any other name, and is never implied by automatic updates.
public enum ManagedSkillReplacePolicy: Equatable, Sendable {
    case preserveUnmanaged
    case replaceSelectedDirectory
}

public struct ManagedInstallationPreflight: Sendable {
    public let logicalRoot: String
    public let relativePath: String
    public let expectedState: ExpectedExistingStateBody
    public let rootIdentityDigest: String
    public let recoveredInstallationID: String?
}

public struct ManagedInstallationRequest: Sendable {
    public let identity: ManagedInstallationIdentity
    public let assetID: String
    public let assetName: String
    public let slug: String
    public let bindingID: String?
    public let revisionID: String
    public let automaticUpdates: Bool
    public let authorization: ManagedInstallationAuthorization
    public let payload: ValidatedArtifactPayload
    public let plan: DeploymentPlan
    public let begin: BeginAdmission
    public let existingInstallationID: String?
    public let access: LocalInstallationAccess?
    public let replacePolicy: ManagedSkillReplacePolicy
    public init(identity: ManagedInstallationIdentity, assetID: String, assetName: String, slug: String,
                bindingID: String? = nil, revisionID: String, automaticUpdates: Bool = true,
                authorization: ManagedInstallationAuthorization, payload: ValidatedArtifactPayload,
                plan: DeploymentPlan, begin: BeginAdmission, existingInstallationID: String? = nil,
                access: LocalInstallationAccess? = nil, replacePolicy: ManagedSkillReplacePolicy = .preserveUnmanaged) {
        self.identity = identity; self.assetID = assetID; self.assetName = assetName; self.slug = slug
        self.bindingID = bindingID; self.revisionID = revisionID; self.automaticUpdates = automaticUpdates
        self.authorization = authorization; self.payload = payload; self.plan = plan; self.begin = begin
        self.existingInstallationID = existingInstallationID; self.access = access; self.replacePolicy = replacePolicy
    }
}

/// Only persisted after native files, optional manifest and their post-write identity checks succeed.
public struct ManagedInstallationRecord: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let identity: ManagedInstallationIdentity
    public let assetID: String
    public let assetName: String
    public let slug: String
    public let bindingID: String?
    public var revisionID: String
    public var automaticUpdates: Bool
    public let product: LocalAgentProduct
    public let scope: InventoryScope
    public let homeDirectory: URL
    public let projectDirectory: URL?
    public let configurationRoot: URL
    public let rootURL: URL
    public let entityURL: URL
    public var installedURL: URL { entityURL }
    public let logicalRoot: String
    public var outputDigest: String
    public var fileHashes: [String: String]
    public var filesystemIdentity: FileIdentity
    public var fileIdentities: [String: FileIdentity]
    public var updatedAt: Date
    public let planID: String
    public let operationID: String
    public let attemptID: String
    public let ownerSetDigest: String
    public let targetGroupID: String
    public var receiptPending: Bool
    /// Stable central directory name under `~/.agent-hub/skills`. Absent on schema 1–2 records until migration.
    public var centralEntityKey: String? = nil
    public var centralEntityURL: URL? = nil
    public var entryIdentity: FileIdentity? = nil
    public var linkTarget: String? = nil
    /// `follow` or `pin:<revision-or-digest>`. One directory belongs to one channel.
    public var contentChannel: String? = nil
    public var migrationSourceID: String? = nil
    // Optional on disk only for lossless schema-1 decoding. All schema-2 writes
    // persist an explicit origin while retaining every legacy field.
    var persistedOrigin: ManagedInstallationOrigin? = nil
    var manifestReferenceOwned: Bool? = nil
    public var origin: ManagedInstallationOrigin {
        get { persistedOrigin ?? .hubRevision(assetID: assetID, revisionID: revisionID, bindingID: bindingID,
            planID: planID, operationID: operationID, attemptID: attemptID, ownerSetDigest: ownerSetDigest, targetGroupID: targetGroupID) }
        set { persistedOrigin = newValue }
    }
    enum CodingKeys: String, CodingKey {
        case id, identity, assetID, assetName, slug, bindingID, revisionID, automaticUpdates, product, scope
        case homeDirectory, projectDirectory, configurationRoot, rootURL, entityURL, logicalRoot, outputDigest
        case fileHashes, filesystemIdentity, fileIdentities, updatedAt, planID, operationID, attemptID
        case ownerSetDigest, targetGroupID, receiptPending, persistedOrigin = "origin", manifestReferenceOwned
        case centralEntityKey, centralEntityURL, entryIdentity, linkTarget, contentChannel, migrationSourceID
    }
}

public enum ManagedInstallationStatus: String, Codable, Sendable { case intact, modified, missing, unreadable }

public enum ManagedInstallationError: Error, Equatable, Sendable, LocalizedError {
    case invalidAuthorization, invalidIdentity, invalidSlug, invalidPlan, expiredPlan, unsupportedPayload
    case unownedTarget, ownershipMismatch, modifiedTarget, missingTarget, busy, corruptState, recoveryRequired
    case versionConflict
    case io(String)
    public var errorDescription: String? {
        switch self {
        case .invalidAuthorization: "安装位置授权无效。"
        case .invalidIdentity: "安装账户或此 Mac 身份无效。"
        case .invalidSlug: "技能目录名无效。"
        case .invalidPlan: "安装计划与本机目标或已验证内容不符。"
        case .expiredPlan: "安装计划已过期，请重试。"
        case .unsupportedPayload: "目前仅支持已验证的原生 Skill 文件包。"
        case .unownedTarget: "目标已存在且不属于本次安装，未接管或覆盖。"
        case .ownershipMismatch: "安装记录不属于当前服务、账户、Mac 或目标。"
        case .modifiedTarget: "本机文件已被修改，未覆盖；恢复资料已保留。"
        case .missingTarget: "已安装文件缺失，未自动重建。"
        case .busy: "其他安装操作正在进行，请稍后重试。"
        case .corruptState: "安装记录损坏，未修改用户文件。"
        case .recoveryRequired: "安装被中断，已保留日志和恢复资料；请重试恢复。"
        case .versionConflict: "同一技能的固定版本与自动更新不能共用一个实体，未改动已固定的安装。"
        case .io(let operation): "安装文件操作失败（\(operation)）。"
        }
    }
}
