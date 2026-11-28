import AgentHubContract
import AgentHubCore
import AppKit
import SwiftUI

/// Native segmented selection with its ideal, content-sized width.
struct HubSegmentedControl<Value: Hashable>: View {
    @Environment(\.hubPalette) private var palette
    var title: String
    @SwiftUI.Binding var selection: Value
    var options: [(title: String, value: Value)]

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(options, id: \.value) { option in
                Text(option.title).tag(option.value)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .buttonStyle(.automatic)
        .controlSize(.small)
        .font(HubControlMetrics.labelFont)
        .tint(palette.accent)
        .fixedSize(horizontal: true, vertical: true)
        .frame(minHeight: HubControlMetrics.height)
        .accessibilityLabel(title)
    }
}

/// Modern pill-style tab bar for workspace view switching and detail tabs.
@MainActor
struct HubPillTabs<Value: Hashable>: View {
    @Environment(\.hubPalette) private var palette
    var selection: SwiftUI.Binding<Value>
    var items: [(title: String, value: Value, badge: Int?, systemImage: String?)]

    init(
        selection: SwiftUI.Binding<Value>,
        items: [(title: String, value: Value, badge: Int?, systemImage: String?)]
    ) {
        self.selection = selection
        self.items = items
    }

    var body: some View {
        HStack(spacing: 3) {
            ForEach(items, id: \.value) { item in
                pillButton(
                    title: item.title,
                    value: item.value,
                    badge: item.badge,
                    systemImage: item.systemImage
                )
            }
        }
        .padding(3)
        .background(palette.subtleSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(palette.separator.opacity(0.8), lineWidth: 1)
        }
    }

    private func pillButton(title: String, value: Value, badge: Int?, systemImage: String?) -> some View {
        let isSelected = selection.wrappedValue == value
        return Button {
            withAnimation(.easeOut(duration: 0.15)) {
                selection.wrappedValue = value
            }
        } label: {
            HStack(spacing: 5) {
                if let icon = systemImage {
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .medium))
                }
                Text(title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                if let badge, badge > 0 {
                    Text("\(badge)")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            isSelected
                                ? palette.accent.opacity(palette.isDark ? 0.28 : 0.16)
                                : palette.separator.opacity(0.65),
                            in: Capsule()
                        )
                        .foregroundStyle(isSelected ? palette.selectionText : palette.secondaryText)
                }
            }
            .foregroundStyle(isSelected ? palette.text : palette.secondaryText)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(palette.elevatedSurface)
                        .overlay {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(palette.separator, lineWidth: 1)
                        }
                        .shadow(color: Color.black.opacity(palette.isDark ? 0.28 : 0.06), radius: 2, y: 1)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// Calm, refined filter chip used in Installed / Inventory toolbars.
@MainActor
struct HubFilterChip: View {
    @Environment(\.hubPalette) private var palette
    @State private var hovered = false
    var title: String
    var isSelected: Bool
    var dotColor: Color? = nil
    var systemImage: String? = nil
    var agentProduct: LocalAgentProduct? = nil
    var count: Int? = nil
    var action: () -> Void

    var body: some View {
        let tint = dotColor ?? palette.accent
        Button(action: action) {
            HStack(spacing: 5) {
                if let agentProduct {
                    HubAgentIcon(product: agentProduct, size: 13)
                } else if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(isSelected ? tint : palette.secondaryText)
                } else if let dotColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 5.5, height: 5.5)
                }
                Text(title)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? palette.text : palette.secondaryText)
                if let count {
                    Text("\(count)")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(isSelected ? palette.text.opacity(0.75) : palette.tertiaryText)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background {
                Capsule()
                    .fill(
                        isSelected
                            ? (palette.isDark ? palette.elevatedSurface : palette.surface)
                            : (hovered ? palette.subtleSurface.opacity(0.85) : Color.clear)
                    )
                    .shadow(
                        color: isSelected && !palette.isDark ? Color.black.opacity(0.05) : .clear,
                        radius: 2,
                        y: 1
                    )
            }
            .overlay {
                Capsule()
                    .stroke(
                        isSelected
                            ? (palette.isDark ? Color.white.opacity(0.16) : palette.controlBorder)
                            : (hovered ? palette.separator : palette.separator.opacity(0.8)),
                        lineWidth: 1
                    )
            }
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

/// Restrained icon badge: neutral tile with crisp semantic glyph (no noisy pastel blocks).
@MainActor
struct HubKindIcon: View {
    @Environment(\.hubPalette) private var palette
    var systemImage: String
    var tint: Color
    var surface: Color
    var size: CGFloat = 30

    init(kind: AssetKind, size: CGFloat = 30) {
        self.systemImage = Self.glyph(for: kind)
        self.tint = .clear
        self.surface = .clear
        self.size = size
        self.assetKind = kind
        self.localKind = nil
    }

    init(localKind: LocalAssetKind, size: CGFloat = 30) {
        self.systemImage = Self.localGlyph(for: localKind)
        self.tint = .clear
        self.surface = .clear
        self.size = size
        self.assetKind = nil
        self.localKind = localKind
    }

    init(systemImage: String, tint: Color, surface: Color, size: CGFloat = 30) {
        self.systemImage = systemImage
        self.tint = tint
        self.surface = surface
        self.size = size
        self.assetKind = nil
        self.localKind = nil
    }

    private var assetKind: AssetKind?
    private var localKind: LocalAssetKind?

    var body: some View {
        let resolvedTint = assetKind.map(palette.kindTint) ?? localKind.map(palette.localKindTint) ?? tint
        let resolvedSurface = palette.isDark
            ? resolvedTint.opacity(0.11)
            : palette.subtleSurface
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                .fill(resolvedSurface)
                .overlay {
                    RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                        .stroke(palette.separator, lineWidth: 1)
                }
            Image(systemName: systemImage)
                .font(.system(size: size * 0.44, weight: .medium))
                .foregroundStyle(resolvedTint)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    static func glyph(for kind: AssetKind) -> String {
        switch kind {
        case .command: "command"
        case .skill: "sparkles"
        case .prompt: "text.bubble"
        case .rule: "checkmark.shield"
        }
    }

    static func localGlyph(for kind: LocalAssetKind) -> String {
        switch kind {
        case .skill: "sparkles"
        case .command: "command"
        case .rule: "checkmark.shield"
        case .prompt: "text.bubble"
        }
    }
}

/// Official vendor artwork, bundled for both SwiftPM and Xcode builds.
/// TRAE IDE and TRAE CN publish the same favicon, so they share one asset.
@MainActor
struct HubAgentIcon: View {
    @Environment(\.hubPalette) private var palette
    var product: LocalAgentProduct
    var size: CGFloat = 16

    @MainActor
    static func bundledImage(for product: LocalAgentProduct) -> NSImage? {
        Bundle.module.image(forResource: artworkName(for: product))
    }

    nonisolated static func artworkName(for product: LocalAgentProduct) -> String {
        switch product {
        case .claude: "AgentClaude"
        case .codex: "AgentCodex"
        case .grok: "AgentGrok"
        case .antigravity: "AgentAntigravity"
        case .cursor: "AgentCursor"
        case .opencode: "AgentOpenCode"
        case .geminiCli: "AgentGeminiCli"
        case .githubCopilot: "AgentGitHubCopilot"
        case .openclaw: "AgentOpenClaw"
        case .trae, .traeCn: "AgentTrae"
        case .cline: "AgentCline"
        case .kimi: "AgentKimi"
        case .pi: "AgentPi"
        case .qoder: "AgentQoder"
        case .zcode: "AgentZcode"
        case .hermes: "AgentHermes"
        case .workbuddy: "AgentWorkBuddy"
        case .deepseekHarness: "AgentDeepSeekHarness"
        case .catpaw: "AgentCatPaw"
        }
    }

    var body: some View {
        // SwiftUI's named-image lookup does not resolve these loose SwiftPM
        // resources. AppKit resolves both PDF and PNG files in the module bundle.
        Image(nsImage: artwork(named: Self.artworkName(for: product)))
            .renderingMode(product == .codex || product == .grok ? .template : .original)
            .resizable()
            .scaledToFit()
            .foregroundStyle(palette.text)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    private func artwork(named assetName: String) -> NSImage {
        guard let image = Bundle.module.image(forResource: assetName) else {
            assertionFailure("Missing bundled Agent artwork: \(assetName)")
            return NSImage()
        }
        return image
    }
}

@MainActor
struct HubAgentIconTile: View {
    @Environment(\.hubPalette) private var palette
    var product: LocalAgentProduct
    var size: CGFloat = 30

    var body: some View {
        HubAgentIcon(product: product, size: size * 0.65)
            .frame(width: size, height: size)
            .background(palette.subtleSurface, in: RoundedRectangle(cornerRadius: size * 0.27))
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.27)
                    .stroke(palette.separator, lineWidth: 1)
            }
            .accessibilityHidden(true)
    }
}

/// Agent identity pill with the official brand mark on a neutral surface.
@MainActor
struct HubAgentChip: View {
    @Environment(\.hubPalette) private var palette
    var product: LocalAgentProduct
    var subtitle: String? = nil
    var compact: Bool = false

    var body: some View {
        HStack(spacing: 5) {
            HubAgentIcon(product: product, size: compact ? 12 : 13)
            Text(product.displayName)
                .font(.system(size: compact ? 10.5 : 11, weight: .medium))
                .foregroundStyle(palette.text)
            if let subtitle, !subtitle.isEmpty {
                Text("· \(subtitle)")
                    .font(.system(size: compact ? 10 : 10.5))
                    .foregroundStyle(palette.secondaryText)
            }
        }
        .padding(.horizontal, compact ? 7.5 : 8.5)
        .padding(.vertical, compact ? 2.5 : 3.5)
        .background(palette.subtleSurface, in: Capsule())
        .overlay {
            Capsule().stroke(palette.separator, lineWidth: 1)
        }
    }
}

/// Clean scope chip differentiating Global vs Project scope without noisy color blocks.
@MainActor
struct HubScopeChip: View {
    @Environment(\.hubPalette) private var palette
    var projectName: String?

    var body: some View {
        let isGlobal = projectName == nil
        HStack(spacing: 4) {
            Image(systemName: isGlobal ? "globe" : "folder")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(palette.secondaryText)
            Text(projectName ?? "全局")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
        }
        .padding(.horizontal, 7.5)
        .padding(.vertical, 2.5)
        .background(palette.subtleSurface, in: Capsule())
        .overlay {
            Capsule().stroke(palette.separator, lineWidth: 1)
        }
    }
}

/// Compact modern KPI metric card for overview headers.
@MainActor
struct HubMetricCard: View {
    @Environment(\.hubPalette) private var palette
    var title: String
    var value: String
    var subtitle: String? = nil
    var systemImage: String
    var tint: Color

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(palette.isDark ? tint.opacity(0.11) : palette.subtleSurface)
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(palette.separator, lineWidth: 1)
                    }
                Image(systemName: systemImage)
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(tint)
            }
            .frame(width: 36, height: 36)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
                Text(value)
                    .font(.system(size: 19, weight: .bold, design: .rounded))
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.tertiaryText)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(palette.separator, lineWidth: 1)
        }
    }
}

/// Sleek search input bar with clear button and optional shortcut badge.
@MainActor
struct HubSearchField: View {
    @Environment(\.hubPalette) private var palette
    var placeholder: String
    @SwiftUI.Binding var text: String
    var shortcutHint: String? = nil
    var onSubmit: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.tertiaryText)
                .accessibilityHidden(true)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(palette.text)
                .onSubmit { onSubmit?() }
            if !text.isEmpty {
                Button {
                    text = ""
                    onSubmit?()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.tertiaryText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            } else if let shortcutHint {
                Text(shortcutHint)
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(palette.tertiaryText)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(palette.subtleSurface, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .stroke(palette.separator, lineWidth: 1)
                    }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 31)
        .background(palette.field, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(palette.separator, lineWidth: 1)
        }
    }
}

/// Modern code / markdown read-only surface with header bar and one-click copy.
@MainActor
struct HubCodeSurface: View {
    @Environment(\.hubPalette) private var palette
    var filename: String
    var subtitle: String? = nil
    var text: String
    var accessibilityLabelText: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.accent)
                Text(filename)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.text)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.tertiaryText)
                        .lineLimit(1)
                }
                Spacer()
                Button {
                    pasteCopiedText(text)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.8))
                        copied = false
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10.5, weight: .medium))
                        Text(copied ? "已复制" : "复制")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(copied ? palette.success : palette.secondaryText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(palette.subtleSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("复制\(accessibilityLabelText)")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(palette.subtleSurface.opacity(0.6))

            Divider().overlay(palette.separator)

            ScrollView(.horizontal, showsIndicators: false) {
                Text(text)
                    .font(.system(size: 12.5, design: .monospaced))
                    .lineSpacing(4)
                    .foregroundStyle(palette.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .accessibilityLabel(accessibilityLabelText)
            }
        }
        .background(palette.field, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(palette.separator, lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// Unified Agent Hub brand mark matching the Obsidian AI Studio macOS app icon.
@MainActor
struct HubBrandMark: View {
    @Environment(\.hubPalette) private var palette

    /// The width and height of the square mark.
    var size: CGFloat = 36

    var body: some View {
        let radius = size * 0.24
        ZStack {
            LinearGradient(
                colors: [
                    Color(hubHex: 0x1E2342),
                    Color(hubHex: 0x13162B),
                    Color(hubHex: 0x0B0D1A),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            RadialGradient(
                colors: [
                    Color(hubHex: 0x6366F1).opacity(0.70),
                    Color(hubHex: 0x7C3AED).opacity(0.32),
                    Color.clear,
                ],
                center: UnitPoint(x: 0.5, y: 0.48),
                startRadius: size * 0.04,
                endRadius: size * 0.56
            )

            RadialGradient(
                colors: [
                    Color(hubHex: 0x38BDF8).opacity(0.24),
                    Color.clear,
                ],
                center: UnitPoint(x: 0.14, y: 0.10),
                startRadius: 0,
                endRadius: size * 0.48
            )

            HubFourWayMarkShape()
                .fill(
                    LinearGradient(
                        colors: [
                            Color.white,
                            Color(hubHex: 0xEEF2FF),
                            Color(hubHex: 0xC7D2FE),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    style: FillStyle(eoFill: true)
                )
                .frame(width: size * 0.80, height: size * 0.80)

            HubSparkle()
                .fill(
                    LinearGradient(
                        colors: [
                            Color(hubHex: 0x67E8F9),
                            Color(hubHex: 0x818CF8),
                            Color(hubHex: 0xC084FC),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: size * 0.195, height: size * 0.195)

            HubSparkle()
                .fill(Color.white.opacity(0.96))
                .frame(width: size * 0.11, height: size * 0.11)
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.32),
                            Color(hubHex: 0x818CF8).opacity(0.24),
                            Color.white.opacity(0.08),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        }
        .shadow(color: palette.accent.opacity(palette.isDark ? 0.28 : 0.18), radius: size * 0.14, y: 1)
        .accessibilityHidden(true)
    }
}

private struct HubFourWayMarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        let cx = rect.midX
        let cy = rect.midY
        let s = min(rect.width, rect.height)

        let rNode = s * 0.142
        let dCenter = s * 0.305
        let neck = s * 0.188

        func rot(_ p: CGPoint, by quadrant: Int) -> CGPoint {
            switch quadrant % 4 {
            case 0: return CGPoint(x: cx + p.x, y: cy + p.y)
            case 1: return CGPoint(x: cx - p.y, y: cy + p.x)
            case 2: return CGPoint(x: cx - p.x, y: cy - p.y)
            default: return CGPoint(x: cx + p.y, y: cy - p.x)
            }
        }

        let d = dCenter * 0.70710678
        let lc = CGPoint(x: d, y: -d)
        let entryAngle = -CGFloat.pi / 4.0 - (.pi / 2.0 + 0.18)
        let exitAngle = -CGFloat.pi / 4.0 + (.pi / 2.0 + 0.18)

        let pWaistTop = CGPoint(x: 0, y: -neck)
        let pWaistRight = CGPoint(x: neck, y: 0)
        let pEntry = CGPoint(
            x: lc.x + rNode * CGFloat(Foundation.cos(Double(entryAngle))),
            y: lc.y + rNode * CGFloat(Foundation.sin(Double(entryAngle)))
        )
        let pExit = CGPoint(
            x: lc.x + rNode * CGFloat(Foundation.cos(Double(exitAngle))),
            y: lc.y + rNode * CGFloat(Foundation.sin(Double(exitAngle)))
        )
        let tEntry = CGPoint(
            x: -CGFloat(Foundation.sin(Double(entryAngle))),
            y: CGFloat(Foundation.cos(Double(entryAngle)))
        )
        let tExit = CGPoint(
            x: -CGFloat(Foundation.sin(Double(exitAngle))),
            y: CGFloat(Foundation.cos(Double(exitAngle)))
        )

        let handleWaist = s * 0.082
        let handleCircle = s * 0.072

        var outer = Path()
        outer.move(to: rot(pWaistTop, by: 0))

        for q in 0..<4 {
            let c1 = CGPoint(x: pWaistTop.x + handleWaist, y: pWaistTop.y)
            let c2 = CGPoint(x: pEntry.x - tEntry.x * handleCircle, y: pEntry.y - tEntry.y * handleCircle)
            outer.addCurve(to: rot(pEntry, by: q), control1: rot(c1, by: q), control2: rot(c2, by: q))

            let centerQ = rot(lc, by: q)
            let angleOffset = CGFloat(q) * (.pi / 2.0)
            outer.addArc(
                center: centerQ,
                radius: rNode,
                startAngle: .radians(Double(entryAngle + angleOffset)),
                endAngle: .radians(Double(exitAngle + angleOffset)),
                clockwise: false
            )

            let c3 = CGPoint(x: pExit.x + tExit.x * handleCircle, y: pExit.y + tExit.y * handleCircle)
            let c4 = CGPoint(x: pWaistRight.x, y: pWaistRight.y - handleWaist)
            outer.addCurve(to: rot(pWaistRight, by: q), control1: rot(c3, by: q), control2: rot(c4, by: q))
        }
        outer.closeSubpath()

        let holeR = s * 0.132
        let holeCorner = s * 0.030
        var hole = Path()
        let pts = [
            CGPoint(x: cx, y: cy - holeR),
            CGPoint(x: cx + holeR, y: cy),
            CGPoint(x: cx, y: cy + holeR),
            CGPoint(x: cx - holeR, y: cy),
        ]
        for i in 0..<4 {
            let prev = pts[(i + 3) % 4]
            let curr = pts[i]
            let next = pts[(i + 1) % 4]
            let v1 = CGPoint(x: prev.x - curr.x, y: prev.y - curr.y)
            let v2 = CGPoint(x: next.x - curr.x, y: next.y - curr.y)
            let len1 = hypot(v1.x, v1.y)
            let len2 = hypot(v2.x, v2.y)
            let start = CGPoint(x: curr.x + v1.x / len1 * holeCorner, y: curr.y + v1.y / len1 * holeCorner)
            let end = CGPoint(x: curr.x + v2.x / len2 * holeCorner, y: curr.y + v2.y / len2 * holeCorner)
            if i == 0 {
                hole.move(to: start)
            } else {
                hole.addLine(to: start)
            }
            hole.addQuadCurve(to: end, control: curr)
        }
        hole.closeSubpath()
        outer.addPath(hole)
        return outer
    }
}

private struct HubSparkle: Shape {
    func path(in rect: CGRect) -> Path {
        let cx = rect.midX
        let cy = rect.midY
        let r = min(rect.width, rect.height) * 0.5
        let ctrl = r * 0.15
        var path = Path()
        path.move(to: CGPoint(x: cx, y: cy - r))
        path.addQuadCurve(to: CGPoint(x: cx + r, y: cy), control: CGPoint(x: cx + ctrl, y: cy - ctrl))
        path.addQuadCurve(to: CGPoint(x: cx, y: cy + r), control: CGPoint(x: cx + ctrl, y: cy + ctrl))
        path.addQuadCurve(to: CGPoint(x: cx - r, y: cy), control: CGPoint(x: cx - ctrl, y: cy + ctrl))
        path.addQuadCurve(to: CGPoint(x: cx, y: cy - r), control: CGPoint(x: cx - ctrl, y: cy - ctrl))
        path.closeSubpath()
        return path
    }
}

/// Semantic tones for compact status labels.
enum HubBadgeTone: Sendable {
    case neutral
    case accent
    case success
    case info
    case warning
    case error
}

/// A crisp pill status badge with subtle border and optional SF Symbol or status dot.
@MainActor
struct HubBadge: View {
    @Environment(\.hubPalette) private var palette

    var title: String
    var tone: HubBadgeTone = .neutral
    var systemImage: String? = nil
    var showsDot: Bool = true

    var body: some View {
        HStack(spacing: 4.5) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 9.5, weight: .semibold))
                    .accessibilityHidden(true)
            } else if showsDot {
                Circle()
                    .fill(foregroundColor)
                    .frame(width: 5.5, height: 5.5)
                    .accessibilityHidden(true)
            }
            Text(title)
                .lineLimit(1)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(foregroundColor)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(backgroundColor, in: Capsule())
        .overlay {
            Capsule()
                .stroke(borderColor, lineWidth: 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
    }

    private var foregroundColor: Color {
        switch tone {
        case .neutral: palette.secondaryText
        case .accent: palette.selectionText
        case .success: palette.success
        case .info: palette.info
        case .warning: palette.warning
        case .error: palette.error
        }
    }

    private var backgroundColor: Color {
        switch tone {
        case .neutral: palette.subtleSurface
        case .accent: palette.selection
        case .success: palette.successSurface
        case .info: palette.infoSurface
        case .warning: palette.warningSurface
        case .error: palette.errorSurface
        }
    }

    private var borderColor: Color {
        switch tone {
        case .neutral: palette.separator
        default: foregroundColor.opacity(palette.isDark ? 0.28 : 0.22)
        }
    }
}

/// The progress represented by one item in a delivery track.
enum HubDeliveryStepState: Sendable {
    case pending
    case current
    case completed
    case failed
}

/// A stable, value-type model for `HubDeliveryTrack`.
struct HubDeliveryStep: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var detail: String?
    var state: HubDeliveryStepState

    init(id: String, title: String, detail: String? = nil, state: HubDeliveryStepState = .pending) {
        self.id = id
        self.title = title
        self.detail = detail
        self.state = state
    }
}

/// A vertical delivery history or progress track.
@MainActor
struct HubDeliveryTrack: View {
    var steps: [HubDeliveryStep]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(steps) { step in
                HubDeliveryStepRow(
                    step: step,
                    showsConnector: step.id != steps.last?.id
                )
            }
        }
        .accessibilityElement(children: .contain)
    }
}

@MainActor
private struct HubDeliveryStepRow: View {
    @Environment(\.hubPalette) private var palette
    var step: HubDeliveryStep
    var showsConnector: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 0) {
                marker
                if showsConnector {
                    Rectangle()
                        .fill(palette.separator)
                        .frame(width: 1.5)
                        .frame(maxHeight: .infinity)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: 18)

            VStack(alignment: .leading, spacing: 3) {
                Text(step.title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(palette.text)
                if let detail = step.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.bottom, showsConnector ? 14 : 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    @ViewBuilder
    private var marker: some View {
        ZStack {
            Circle()
                .fill(markerBackground)
            Circle()
                .stroke(markerBorder, lineWidth: 1)
            switch step.state {
            case .completed:
                Image(systemName: "checkmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(palette.accentText)
            case .failed:
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(palette.accentText)
            case .current:
                Circle()
                    .fill(palette.accentText)
                    .frame(width: 5.5, height: 5.5)
            case .pending:
                Circle()
                    .fill(palette.tertiaryText)
                    .frame(width: 4.5, height: 4.5)
            }
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }

    private var markerBackground: Color {
        switch step.state {
        case .pending: palette.surface
        case .current: palette.accent
        case .completed: palette.success
        case .failed: palette.error
        }
    }

    private var markerBorder: Color {
        switch step.state {
        case .pending: palette.separator
        case .current: palette.accent
        case .completed: palette.success
        case .failed: palette.error
        }
    }

    private var accessibilityText: String {
        let stateText: String = switch step.state {
        case .pending: "等待处理"
        case .current: "当前步骤"
        case .completed: "已完成"
        case .failed: "失败"
        }
        return [stateText, step.title, step.detail]
            .compactMap { $0 }
            .joined(separator: "，")
    }
}

/// A refined empty or no-result state with framed icon and optional actions.
@MainActor
struct HubEmptyState<Actions: View>: View {
    @Environment(\.hubPalette) private var palette

    var systemImage: String
    var title: String
    var message: String
    @ViewBuilder var actions: () -> Actions

    init(
        systemImage: String = "tray",
        title: String,
        message: String,
        @ViewBuilder actions: @escaping () -> Actions
    ) {
        self.systemImage = systemImage
        self.title = title
        self.message = message
        self.actions = actions
    }

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(palette.subtleSurface)
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(palette.separator, lineWidth: 1)
                    }
                Image(systemName: systemImage)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
            }
            .frame(width: 52, height: 52)
            .accessibilityHidden(true)

            VStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.text)
                Text(message)
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.secondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 380)
            }
            actions()
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.vertical, 36)
        .accessibilityElement(children: .contain)
    }
}

extension HubEmptyState where Actions == EmptyView {
    init(systemImage: String = "tray", title: String, message: String) {
        self.init(systemImage: systemImage, title: title, message: message) {
            EmptyView()
        }
    }
}

/// Shortens home directory prefix to `~` for scannable display while preserving full path copy.
func abbreviatedHomePath(_ path: String) -> String {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    if path == home { return "~" }
    if path.hasPrefix(home + "/") {
        return "~" + path.dropFirst(home.count)
    }
    return path
}

func formattedByteCount(_ bytes: Int) -> String {
    if bytes < 1024 { return "\(bytes) B" }
    let kb = Double(bytes) / 1024.0
    if kb < 1024 { return String(format: "%.1f KB", kb) }
    return String(format: "%.2f MB", kb / 1024.0)
}

/// SwiftUI otherwise inserts a second title alongside the brand toolbar item.
struct HubCustomToolbarTitle: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.toolbar(removing: .title)
        } else {
            content
        }
    }
}
