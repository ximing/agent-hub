import AgentHubCore
import SwiftUI

/// Multi-select grid of native Agent skill targets.
struct HubAgentChoiceGrid: View {
    @Environment(\.hubPalette) private var palette
    @Binding var products: Set<LocalAgentProduct>

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            ForEach(LocalAgentProduct.allCases, id: \.self) { agent in
                agentChoiceCard(agent)
            }
        }
    }

    private func agentChoiceCard(_ agent: LocalAgentProduct) -> some View {
        let selected = products.contains(agent)
        let tint = palette.agentTint(agent)
        return Button {
            if selected { products.remove(agent) } else { products.insert(agent) }
        } label: {
            HStack(spacing: 10) {
                HubAgentIconTile(product: agent, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(agent.displayName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.text)
                    Text(agentDirectoryHint(agent))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(palette.tertiaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14))
                    .foregroundStyle(selected ? tint : palette.tertiaryText)
            }
            .padding(10)
            .background(
                selected ? tint.opacity(palette.isDark ? 0.14 : 0.08) : palette.surface,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(selected ? tint.opacity(0.6) : palette.separator, lineWidth: selected ? 1.5 : 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func agentDirectoryHint(_ agent: LocalAgentProduct) -> String {
        switch agent {
        case .claude: ".claude/skills"
        case .codex: ".agents/skills"
        case .grok: ".agents/skills"
        case .antigravity: ".gemini/config"
        default: SkillAgentCatalog.directoryHint(agent)
        }
    }
}
