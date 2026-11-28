public import AgentHubContract
import Foundation

/// Runtime-verified skill profiles, plus skill directories adopted without running the client.
/// Commands, prompts, and rules stay closed.
public enum CompilerGate {
    public static let skillProfiles: [String] = [
        "claude:skill", "grok:skill", "codex:skill", "antigravity:skill",
    ] + SkillAgentCatalog.additional.map { "\($0.product.rawValue):skill" }

    public static let productRefusal =
        "Skill profiles are open. Command, prompt, and rule profiles stay closed. No file is written."

    /// Official product list. Shared skill bytes are allowed only when every skill profile in this list is open.
    public static var deployableProfiles: [String] { skillProfiles }

    static let sharedSkillKey = "shared:skill"

    private final class TestingProfileStore: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String]?

        func current() -> [String]? {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }

        func replace(_ value: [String]?) {
            lock.lock()
            defer { lock.unlock() }
            storage = value
        }
    }

    private static let testingProfileStore = TestingProfileStore()

    /// Nil selects `deployableProfiles`. Tests that set this must clear it back to nil.
    static var testingProfiles: [String]? {
        get { testingProfileStore.current() }
        set { testingProfileStore.replace(newValue) }
    }

    /// True only when the open list is non-empty and every operation maps to one of its keys.
    public static func allows(plan: DeploymentPlan) -> Bool {
        let open = testingProfiles ?? deployableProfiles
        if open.isEmpty || plan.operations.isEmpty { return false }
        let accepted = Set(open)
        let sharedOpen = skillProfiles.allSatisfy { accepted.contains($0) }
        for operation in plan.operations {
            guard let key = profileKey(for: operation.logicalPath.root) else { return false }
            if key == sharedSkillKey {
                if !sharedOpen { return false }
                continue
            }
            if !accepted.contains(key) { return false }
        }
        return true
    }

    static func profileKey(for root: PreservedValue<LogicalRoot>) -> String? {
        guard case let .known(known) = root else { return nil }
        switch known {
        case .claudeProjectCommands, .claudeUserCommands:
            return "claude:command"
        case .grokProjectCommands, .grokUserCommands:
            return "grok:command"
        case .claudeProjectRules, .claudeUserRules:
            return "claude:rule"
        case .antigravityProjectRules, .antigravityUserRules:
            return "antigravity:rule"
        case .claudeProjectSkillLink, .claudeUserSkillLink, .claudeProjectSkills, .claudeUserSkills:
            return "claude:skill"
        case .antigravityUserSkillsManifest, .antigravityUserSkills:
            return "antigravity:skill"
        case .codexUserPresetSlot, .codexProjectPresetSlot:
            return "codex:command"
        case .agentsProjectSkills, .agentsUserSkills:
            return sharedSkillKey
        case .cursorUserSkills, .cursorProjectSkills, .opencodeUserSkills, .opencodeProjectSkills,
             .geminiCliUserSkills, .geminiCliProjectSkills, .githubCopilotUserSkills, .githubCopilotProjectSkills,
             .openclawUserSkills, .openclawProjectSkills, .traeUserSkills, .traeProjectSkills,
             .kimiUserSkills, .kimiProjectSkills, .piUserSkills, .piProjectSkills,
             .qoderUserSkills, .qoderProjectSkills, .traeCnUserSkills, .traeCnProjectSkills,
             .zcodeUserSkills, .zcodeProjectSkills, .hermesUserSkills, .hermesProjectSkills,
             .workbuddyUserSkills, .workbuddyProjectSkills, .deepseekHarnessUserSkills, .deepseekHarnessProjectSkills,
             .catpawUserSkills, .catpawProjectSkills:
            return SkillAgentCatalog.profileKey(for: known)
        }
    }

    public static func notes(for plan: DeploymentPlan) -> [String] {
        var lines: [String] = []
        let roots = plan.operations.map(\.logicalPath.root)
        if roots.contains(where: isCommandRoot) {
            lines.append("Command does not generate SKILL.md.")
        }
        if roots.contains(where: isRuleRoot) {
            lines.append("Rule does not generate AGENTS.md, CLAUDE.md, or GEMINI.md.")
        }
        return lines
    }

    static func isCommandRoot(_ root: PreservedValue<LogicalRoot>) -> Bool {
        switch root {
        case .known(.claudeProjectCommands), .known(.claudeUserCommands), .known(.grokProjectCommands), .known(.grokUserCommands):
            return true
        default:
            return false
        }
    }

    static func isRuleRoot(_ root: PreservedValue<LogicalRoot>) -> Bool {
        switch root {
        case .known(.claudeProjectRules), .known(.claudeUserRules), .known(.antigravityProjectRules), .known(.antigravityUserRules):
            return true
        default:
            return false
        }
    }
}
