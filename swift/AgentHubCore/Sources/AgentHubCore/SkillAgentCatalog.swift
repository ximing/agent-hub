public import AgentHubContract
import Foundation

/// Skill directories added beside Claude, Codex, Grok, and Antigravity.
/// Command and rule roots stay on those four products.
public struct AdditionalSkillAgent: Sendable, Equatable {
    public let product: LocalAgentProduct
    public let displayName: String
    public let configRelative: String
    public let userRelative: String
    public let projectRelative: String
    public let userRoot: LogicalRoot
    public let projectRoot: LogicalRoot
}

public enum SkillAgentCatalog {
    public static let additional: [AdditionalSkillAgent] = [
        agent(.cursor, "Cursor", ".cursor", ".cursor/skills", ".cursor/skills", .cursorUserSkills, .cursorProjectSkills),
        agent(.opencode, "OpenCode", ".config/opencode", ".config/opencode/skills", ".opencode/skills", .opencodeUserSkills, .opencodeProjectSkills),
        agent(.geminiCli, "Gemini CLI", ".gemini", ".gemini/skills", ".gemini/skills", .geminiCliUserSkills, .geminiCliProjectSkills),
        agent(.githubCopilot, "GitHub Copilot", ".copilot", ".copilot/skills", ".copilot/skills", .githubCopilotUserSkills, .githubCopilotProjectSkills),
        agent(.openclaw, "OpenClaw", ".openclaw", ".openclaw/skills", ".openclaw/skills", .openclawUserSkills, .openclawProjectSkills),
        agent(.trae, "TRAE IDE", ".trae", ".trae/skills", ".trae/skills", .traeUserSkills, .traeProjectSkills),
        agent(.cline, "Cline", ".cline", ".agents/skills", ".agents/skills", .agentsUserSkills, .agentsProjectSkills),
        agent(.kimi, "Kimi Code CLI", ".kimi-code", ".kimi-code/skills", ".kimi-code/skills", .kimiUserSkills, .kimiProjectSkills),
        agent(.pi, "Pi", ".pi", ".pi/agent/skills", ".pi/skills", .piUserSkills, .piProjectSkills),
        agent(.qoder, "Qoder", ".qoder", ".qoder/skills", ".qoder/skills", .qoderUserSkills, .qoderProjectSkills),
        agent(.traeCn, "TRAE CN", ".trae-cn", ".trae-cn/skills", ".trae-cn/skills", .traeCnUserSkills, .traeCnProjectSkills),
        agent(.zcode, "ZCode", ".zcode", ".zcode/skills", ".zcode/skills", .zcodeUserSkills, .zcodeProjectSkills),
        agent(.hermes, "Hermes", ".hermes", ".hermes/skills", ".hermes/skills", .hermesUserSkills, .hermesProjectSkills),
        agent(.workbuddy, "WorkBuddy", ".workbuddy", ".workbuddy/skills", ".workbuddy/skills", .workbuddyUserSkills, .workbuddyProjectSkills),
        agent(.deepseekHarness, "DeepSeek Harness", ".dsh", ".dsh/skills", ".dsh/skills", .deepseekHarnessUserSkills, .deepseekHarnessProjectSkills),
        agent(.catpaw, "CatPaw", ".catpaw", ".catpaw/skills", ".catpaw/skills", .catpawUserSkills, .catpawProjectSkills),
    ]

    public static func additional(_ product: LocalAgentProduct) -> AdditionalSkillAgent? {
        additional.first { $0.product == product }
    }

    public static func displayName(for product: LocalAgentProduct) -> String? {
        additional(product)?.displayName
    }

    public static func configurationRelative(_ product: LocalAgentProduct) -> String {
        if let agent = additional(product) { return agent.configRelative }
        switch product {
        case .claude: return ".claude"
        case .codex: return ".codex"
        case .grok: return ".grok"
        case .antigravity: return ".gemini/config"
        default: return ".agents"
        }
    }

    /// Home-relative hint. Differing project directories are called out separately.
    public static func directoryHint(_ product: LocalAgentProduct) -> String {
        guard let agent = additional(product) else { return "" }
        if agent.userRelative == agent.projectRelative { return agent.userRelative }
        return "~/\(agent.userRelative) · 项目 \(agent.projectRelative)"
    }

    /// Nil for the shared `.agents/skills` roots, so Cline does not take that profile key.
    public static func anchor(for root: LogicalRoot, home: URL, project: URL) -> URL? {
        for agent in additional {
            if agent.userRoot == .agentsUserSkills || agent.projectRoot == .agentsProjectSkills { continue }
            if root == agent.userRoot { return joinedURL(home, agent.userRelative) }
            if root == agent.projectRoot { return joinedURL(project, agent.projectRelative) }
        }
        return nil
    }

    public static func profileKey(for root: LogicalRoot) -> String? {
        for agent in additional {
            if agent.userRoot == .agentsUserSkills || agent.projectRoot == .agentsProjectSkills { continue }
            if root == agent.userRoot || root == agent.projectRoot {
                return "\(agent.product.rawValue):skill"
            }
        }
        return nil
    }

    private static func agent(
        _ product: LocalAgentProduct,
        _ displayName: String,
        _ configRelative: String,
        _ userRelative: String,
        _ projectRelative: String,
        _ userRoot: LogicalRoot,
        _ projectRoot: LogicalRoot
    ) -> AdditionalSkillAgent {
        AdditionalSkillAgent(product: product, displayName: displayName, configRelative: configRelative,
            userRelative: userRelative, projectRelative: projectRelative, userRoot: userRoot, projectRoot: projectRoot)
    }
}
