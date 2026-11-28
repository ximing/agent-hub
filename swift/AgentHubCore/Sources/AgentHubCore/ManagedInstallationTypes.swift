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
                projectDirectory: URL? = nil, configurationRoot: URL? = nil) throws {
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
                rootURL = joinedURL(home, agent.userRelative)
                logicalRoot = agent.userRoot.rawValue
                manifestURL = nil
            } else {
                switch product {
                case .claude: rootURL = joinedURL(config, "skills"); logicalRoot = "claudeUserSkills"; manifestURL = nil
                case .codex, .grok: rootURL = joinedURL(home, ".agents/skills"); logicalRoot = "agentsUserSkills"; manifestURL = nil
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
    public init(identity: ManagedInstallationIdentity, assetID: String, assetName: String, slug: String,
                bindingID: String? = nil, revisionID: String, automaticUpdates: Bool = true,
                authorization: ManagedInstallationAuthorization, payload: ValidatedArtifactPayload,
                plan: DeploymentPlan, begin: BeginAdmission, existingInstallationID: String? = nil,
                access: LocalInstallationAccess? = nil) {
        self.identity = identity; self.assetID = assetID; self.assetName = assetName; self.slug = slug
        self.bindingID = bindingID; self.revisionID = revisionID; self.automaticUpdates = automaticUpdates
        self.authorization = authorization; self.payload = payload; self.plan = plan; self.begin = begin
        self.existingInstallationID = existingInstallationID; self.access = access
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
    public let revisionID: String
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
    public let outputDigest: String
    public let fileHashes: [String: String]
    public let filesystemIdentity: FileIdentity
    public let fileIdentities: [String: FileIdentity]
    public let updatedAt: Date
    public let planID: String
    public let operationID: String
    public let attemptID: String
    public let ownerSetDigest: String
    public let targetGroupID: String
    public var receiptPending: Bool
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
    }
}

public enum ManagedInstallationStatus: String, Codable, Sendable { case intact, modified, missing, unreadable }

public enum ManagedInstallationError: Error, Equatable, Sendable, LocalizedError {
    case invalidAuthorization, invalidIdentity, invalidSlug, invalidPlan, expiredPlan, unsupportedPayload
    case unownedTarget, ownershipMismatch, modifiedTarget, missingTarget, busy, corruptState, recoveryRequired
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
        case .io(let operation): "安装文件操作失败（\(operation)）。"
        }
    }
}
