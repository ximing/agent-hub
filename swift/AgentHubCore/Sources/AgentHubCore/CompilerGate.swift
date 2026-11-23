public import AgentHubContract

/// 2026-11-22 evidence: every profile stays closed. Fixture bytes are not a deployment.
public enum CompilerGate {
    public static let productRefusal =
        "No deployable profile is open. D-16 is BLOCKED for Claude 2.1.330, Codex 0.170.0, Grok 1.0.92, and Antigravity 1.5.14. Deployment is disabled. No file is written."

    public static var deployableProfiles: [String] { [] }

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
