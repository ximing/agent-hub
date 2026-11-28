import AgentHubContract
import AgentHubCore
import AgentHubUI
import AppKit
import SwiftUI

/// Shared layout geometry constants so adjacent split columns align pixel-for-pixel.
enum HubLayout {
    static let topBarHeight: CGFloat = 48
    static let subBarHeight: CGFloat = 40
    static let trafficLightLeadingInset: CGFloat = 70
}

/// Extends a split pane or root container into the transparent hidden titlebar
/// when hosted inside the main window, while leaving QA/preview hosts untouched.
struct HubIntegratedTitlebarTopEdge: ViewModifier {
    @Environment(\.hubUsesIntegratedTitlebar) private var usesIntegratedTitlebar

    func body(content: Content) -> some View {
        if usesIntegratedTitlebar {
            content.ignoresSafeArea(.all, edges: .top)
        } else {
            content
        }
    }
}

/// Transparent background handle for integrated titlebars: dragging moves the
/// window and double-clicking respects macOS's titlebar double-click preference.
struct HubWindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}

    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
                let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
                if action == "Minimize" {
                    window.miniaturize(nil)
                } else if action != "None" {
                    window.zoom(nil)
                }
                return
            }
            window.performDrag(with: event)
        }
    }
}

private struct HubUsesIntegratedTitlebarKey: EnvironmentKey {
    static let defaultValue = false
}

private struct HubTitlebarLeadingInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    var hubUsesIntegratedTitlebar: Bool {
        get { self[HubUsesIntegratedTitlebarKey.self] }
        set { self[HubUsesIntegratedTitlebarKey.self] = newValue }
    }

    var hubTitlebarLeadingInset: CGFloat {
        get { self[HubTitlebarLeadingInsetKey.self] }
        set { self[HubTitlebarLeadingInsetKey.self] = newValue }
    }
}

/// Consistent 1px hairline divider using the semantic palette separator color.
@MainActor
struct HubDivider: View {
    @Environment(\.hubPalette) private var palette
    var opacity: Double = 1

    var body: some View {
        Rectangle()
            .fill(palette.separator.opacity(opacity))
            .frame(height: 1)
    }
}

/// Disables AppKit's default neon-blue NSTableRowView selection highlight while
/// preserving 100% native List selection, keyboard navigation, focus and VoiceOver.
struct HubClearTableSelectionHighlight: NSViewRepresentable {
    func makeNSView(context: Context) -> HelperView { HelperView() }
    func updateNSView(_ nsView: HelperView, context: Context) {
        nsView.apply()
    }

    final class HelperView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            apply()
        }

        func apply() {
            DispatchQueue.main.async { [weak self] in
                var cursor = self?.superview
                while let view = cursor {
                    if let tableView = view as? NSTableView {
                        if tableView.selectionHighlightStyle != .none {
                            tableView.selectionHighlightStyle = .none
                        }
                        tableView.backgroundColor = .clear
                        break
                    }
                    cursor = view.superview
                }
            }
        }
    }
}

enum HubAppearance: String, CaseIterable, Identifiable {
    static let storageKey = "hub.appearance"

    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// Apply the same persisted appearance to each window and its presented sheets.
struct HubAppearanceModifier: ViewModifier {
    @Environment(\.colorScheme) private var systemColorScheme
    @AppStorage(HubAppearance.storageKey) private var appearance = HubAppearance.system

    func body(content: Content) -> some View {
        let palette = HubPalette.resolve(appearance.colorScheme ?? systemColorScheme)
        content
            .modifier(HubControlTheme())
            .environment(\.hubPalette, palette)
            .background(palette.background)
            .preferredColorScheme(appearance.colorScheme)
    }
}

/// The semantic colors shared by every native Agent Hub screen.
///
/// Architectural Linear/Cursor-inspired palette: 90% calm neutral surfaces with
/// whisper-thin hairlines and a single refined indigo accent for primary actions.
struct HubPalette: Equatable {
    var background: Color
    var surface: Color
    var text: Color
    var secondaryText: Color
    var accent: Color
    var accentText: Color
    var error: Color
    var errorSurface: Color
    var warning: Color
    var separator: Color
    var field: Color
    var selection: Color = .accentColor.opacity(0.14)
    var selectionText: Color = .accentColor
    var focus: Color = .accentColor
    var success: Color = .green
    var successSurface: Color = .green.opacity(0.12)
    var info: Color = .blue
    var infoSurface: Color = .blue.opacity(0.12)
    var warningSurface: Color = .orange.opacity(0.12)
    var accentHover: Color = .accentColor
    var tertiaryText: Color = .secondary
    var subtleSurface: Color = .secondary.opacity(0.08)
    var controlBorder: Color = .secondary
    var source: Color = Color(hubHex: 0xF4F4F6)
    var elevatedSurface: Color = Color(hubHex: 0xFFFFFF)
    var accentSecondary: Color = Color(hubHex: 0x6B5CE7)
    var isDark: Bool = false

    static let light = HubPalette(
        background: Color(hubHex: 0xFAFAFB),
        surface: Color(hubHex: 0xFFFFFF),
        text: Color(hubHex: 0x131417),
        secondaryText: Color(hubHex: 0x5E626E),
        accent: Color(hubHex: 0x5558D9),
        accentText: Color(hubHex: 0xFFFFFF),
        error: Color(hubHex: 0xD12E2E),
        errorSurface: Color(hubHex: 0xFDF2F2),
        warning: Color(hubHex: 0xB45A0A),
        separator: Color.black.opacity(0.08),
        field: Color(hubHex: 0xFFFFFF),
        selection: Color(hubHex: 0xFFFFFF),
        selectionText: Color(hubHex: 0x131417),
        focus: Color(hubHex: 0x5558D9),
        success: Color(hubHex: 0x118A54),
        successSurface: Color(hubHex: 0xEDF9F2),
        info: Color(hubHex: 0x1870B8),
        infoSurface: Color(hubHex: 0xEFF6FD),
        warningSurface: Color(hubHex: 0xFEF7EB),
        accentHover: Color(hubHex: 0x4548C4),
        tertiaryText: Color(hubHex: 0x8C919E),
        subtleSurface: Color(hubHex: 0xF0F1F4),
        controlBorder: Color.black.opacity(0.14),
        source: Color(hubHex: 0xF4F4F6),
        elevatedSurface: Color(hubHex: 0xFFFFFF),
        accentSecondary: Color(hubHex: 0x6D5CE8),
        isDark: false
    )

    static let dark = HubPalette(
        background: Color(hubHex: 0x16171B),
        surface: Color(hubHex: 0x1C1E24),
        text: Color(hubHex: 0xF0F2F5),
        secondaryText: Color(hubHex: 0x9498A5),
        accent: Color(hubHex: 0x666DF2),
        accentText: Color(hubHex: 0xFFFFFF),
        error: Color(hubHex: 0xF27474),
        errorSurface: Color(hubHex: 0x2F1B1E),
        warning: Color(hubHex: 0xEAB354),
        separator: Color.white.opacity(0.085),
        field: Color(hubHex: 0x131418),
        selection: Color(hubHex: 0x232631),
        selectionText: Color(hubHex: 0xF0F2F5),
        focus: Color(hubHex: 0x7A82FF),
        success: Color(hubHex: 0x38C186),
        successSurface: Color(hubHex: 0x152B23),
        info: Color(hubHex: 0x56A8EC),
        infoSurface: Color(hubHex: 0x152534),
        warningSurface: Color(hubHex: 0x2E2415),
        accentHover: Color(hubHex: 0x7980FF),
        tertiaryText: Color(hubHex: 0x616573),
        subtleSurface: Color(hubHex: 0x22242C),
        controlBorder: Color.white.opacity(0.14),
        source: Color(hubHex: 0x111216),
        elevatedSurface: Color(hubHex: 0x22252D),
        accentSecondary: Color(hubHex: 0x7F6AF5),
        isDark: true
    )

    static func resolve(_ scheme: ColorScheme) -> HubPalette {
        scheme == .dark ? .dark : .light
    }

    // MARK: - Restrained Semantic Tints (used sparingly as small dots/glyphs)

    func kindTint(_ kind: AssetKind) -> Color {
        switch kind {
        case .skill: isDark ? Color(hubHex: 0x9B8AFB) : Color(hubHex: 0x6650D9)
        case .command: isDark ? Color(hubHex: 0x56B4EE) : Color(hubHex: 0x1B78B8)
        case .prompt: isDark ? Color(hubHex: 0xE9B454) : Color(hubHex: 0xBA7212)
        case .rule: isDark ? Color(hubHex: 0x41C28B) : Color(hubHex: 0x148556)
        }
    }

    func kindSurface(_ kind: AssetKind) -> Color {
        kindTint(kind).opacity(isDark ? 0.13 : 0.08)
    }

    func localKindTint(_ kind: LocalAssetKind) -> Color {
        switch kind {
        case .skill: kindTint(.skill)
        case .command: kindTint(.command)
        case .prompt: kindTint(.prompt)
        case .rule: kindTint(.rule)
        }
    }

    func localKindSurface(_ kind: LocalAssetKind) -> Color {
        localKindTint(kind).opacity(isDark ? 0.13 : 0.08)
    }

    func agentTint(_ product: LocalAgentProduct) -> Color {
        switch product {
        case .claude: isDark ? Color(hubHex: 0xE8956E) : Color(hubHex: 0xC25A34)
        case .codex: isDark ? Color(hubHex: 0x41C28B) : Color(hubHex: 0x148556)
        case .grok: isDark ? Color(hubHex: 0xC5CBD6) : Color(hubHex: 0x444B57)
        case .antigravity: isDark ? Color(hubHex: 0x6CA8F8) : Color(hubHex: 0x2E6FD8)
        default: Color(hubHex: 0x5C6B7A)
        }
    }

    func agentSurface(_ product: LocalAgentProduct) -> Color {
        agentTint(product).opacity(isDark ? 0.13 : 0.08)
    }

    var primaryGradient: LinearGradient {
        LinearGradient(
            colors: [accent, accentSecondary],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

extension Color {
    init(hubHex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hubHex >> 16) & 0xFF) / 255,
            green: Double((hubHex >> 8) & 0xFF) / 255,
            blue: Double(hubHex & 0xFF) / 255,
            opacity: 1
        )
    }
}

private struct HubPaletteKey: EnvironmentKey {
    static let defaultValue = HubPalette.light
}

extension EnvironmentValues {
    var hubPalette: HubPalette {
        get { self[HubPaletteKey.self] }
        set { self[HubPaletteKey.self] = newValue }
    }
}

private struct HubControlPressedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var hubControlPressed: Bool {
        get { self[HubControlPressedKey.self] }
        set { self[HubControlPressedKey.self] = newValue }
    }
}

/// Calm, architectural button row used in the source sidebar and settings nav.
@MainActor
struct HubSelectableRowStyle: ButtonStyle {
    @Environment(\.hubPalette) private var palette
    @State private var hovered = false
    var isSelected = false
    var accentTint: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        let isHighlighted = isSelected || configuration.isPressed
        return configuration.label
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(isHighlighted ? palette.text : palette.secondaryText)
            .background {
                if isHighlighted {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(palette.isDark ? palette.elevatedSurface : palette.surface)
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(palette.isDark ? Color.white.opacity(0.11) : palette.separator, lineWidth: 1)
                        }
                        .shadow(color: Color.black.opacity(palette.isDark ? 0.25 : 0.05), radius: 2, y: 1)
                } else if hovered {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(palette.isDark ? Color.white.opacity(0.045) : Color.black.opacity(0.035))
                }
            }
            .environment(\.hubControlPressed, configuration.isPressed)
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .onHover { hovered = $0 }
            .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

@MainActor
struct HubToolbarButtonStyle: ButtonStyle {
    @Environment(\.hubPalette) private var palette
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(configuration.isPressed ? palette.text : (hovered ? palette.text : palette.secondaryText))
            .padding(6)
            .background(
                configuration.isPressed
                    ? palette.subtleSurface
                    : (hovered ? palette.subtleSurface.opacity(0.75) : Color.clear),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .onHover { hovered = $0 }
    }
}

/// The visual treatment of a `HubAction`.
enum HubActionRole {
    case primary
    case secondary
    case quiet
    case destructive
}

/// A modern, tactile action button using the Hub semantic palette.
@MainActor
struct HubAction: View {
    var title: String
    var label: String
    var enabled: Bool = true
    var role: HubActionRole = .primary
    var systemImage: String? = nil
    var fillsWidth = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            labelContent
                .font(HubControlMetrics.font.weight(.medium))
        }
        .buttonStyle(HubActionButtonStyle(role: role, fillsWidth: fillsWidth))
        .disabled(!enabled)
        .frame(maxWidth: fillsWidth ? .infinity : nil)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private var labelContent: some View {
        if let systemImage {
            Label(title, systemImage: systemImage)
        } else {
            Text(title)
        }
    }
}

@MainActor
struct HubActionButtonStyle: ButtonStyle {
    @Environment(\.hubPalette) private var palette
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    var role: HubActionRole
    var fillsWidth = false

    func makeBody(configuration: Configuration) -> some View {
        let radius: CGFloat = fillsWidth ? 9 : 7
        configuration.label
            .font((fillsWidth ? Font.system(size: 13.5) : HubControlMetrics.font).weight(.medium))
            .foregroundStyle(foregroundColor(isPressed: configuration.isPressed))
            .padding(.horizontal, fillsWidth ? 14 : 11)
            .padding(.vertical, fillsWidth ? 9 : 5)
            .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: fillsWidth ? 38 : HubControlMetrics.height)
            .background {
                if role == .primary, enabled {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: configuration.isPressed || hovered
                                    ? [palette.accentHover, palette.accentSecondary]
                                    : [palette.accent, palette.accentSecondary.opacity(0.95)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .shadow(color: palette.accent.opacity(palette.isDark ? 0.28 : 0.18), radius: hovered ? 5 : 2, y: 1)
                } else {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(backgroundColor(isPressed: configuration.isPressed))
                        .shadow(
                            color: role == .secondary && enabled && !palette.isDark ? Color.black.opacity(0.03) : .clear,
                            radius: 1,
                            y: 1
                        )
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(borderColor(isPressed: configuration.isPressed), lineWidth: borderWidth)
            }
            .scaleEffect(configuration.isPressed && enabled ? 0.985 : 1)
            .animation(.easeOut(duration: 0.12), value: hovered)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
            .onHover { hovered = enabled && $0 }
            .onChange(of: enabled) { _, _ in hovered = false }
    }

    private func foregroundColor(isPressed: Bool) -> Color {
        guard enabled else { return palette.tertiaryText }
        return switch role {
        case .primary: palette.accentText
        case .secondary: palette.text
        case .quiet: hovered ? palette.accentHover : palette.accent
        case .destructive: palette.error
        }
    }

    private func backgroundColor(isPressed: Bool) -> Color {
        guard enabled else {
            return role == .quiet ? .clear : palette.subtleSurface.opacity(0.7)
        }
        return switch role {
        case .primary: palette.accent
        case .secondary: isPressed ? palette.subtleSurface : (hovered ? palette.subtleSurface.opacity(0.8) : palette.elevatedSurface)
        case .quiet: isPressed || hovered ? palette.subtleSurface.opacity(0.6) : Color.clear
        case .destructive: isPressed || hovered ? palette.errorSurface : Color.clear
        }
    }

    private func borderColor(isPressed: Bool) -> Color {
        guard enabled else { return role == .quiet ? .clear : palette.separator.opacity(0.6) }
        return switch role {
        case .primary: Color.white.opacity(palette.isDark ? 0.16 : 0.20)
        case .secondary: hovered ? palette.controlBorder : palette.separator
        case .destructive: hovered ? palette.error.opacity(0.45) : palette.separator
        case .quiet: .clear
        }
    }

    private var borderWidth: CGFloat {
        role == .quiet ? 0 : 1
    }
}

@MainActor
struct HubErrorBanner: View {
    @Environment(\.hubPalette) private var palette
    var failure: PresentedFailure

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 14))
                .foregroundStyle(palette.error)
                .padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(failure.code == "CROSS_READER_SEMANTIC_GAP" ? "调用要求尚不能满足" : failure.code == "TARGET_PATH_CONFLICT" ? "共享入口的安装设置冲突" : failure.code)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(palette.error)
                Text(failure.message)
                    .font(.callout)
                    .foregroundStyle(palette.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.errorSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(palette.error.opacity(0.25), lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("错误 \(failure.code)。\(failure.message)")
    }
}

@MainActor
struct HubSection<Content: View>: View {
    @Environment(\.hubPalette) private var palette
    var title: String
    var label: String
    var systemImage: String? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 7) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.text)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityLabel(label)
            }
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(palette.separator, lineWidth: 1)
        }
    }
}

@MainActor
struct HubField: View {
    @Environment(\.hubPalette) private var palette
    var title: String
    var text: SwiftUI.Binding<String>
    var focus: FocusState<HubFieldFocus?>.Binding
    var target: HubFieldFocus

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(palette.secondaryText)
            TextField(title, text: text)
                .textFieldStyle(HubInputStyle())
                .focused(focus, equals: target)
                .accessibilityLabel(title)
        }
    }
}

@MainActor
struct HubSecureField: View {
    @Environment(\.hubPalette) private var palette
    var title: String
    var text: SwiftUI.Binding<String>
    var focus: FocusState<HubFieldFocus?>.Binding
    var target: HubFieldFocus

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(palette.secondaryText)
            SecureField(title, text: text)
                .textFieldStyle(HubInputStyle())
                .focused(focus, equals: target)
                .accessibilityLabel(title)
        }
    }
}

enum HubFieldFocus: Hashable {
    case displayName
    case password
    case confirmPassword
    case search
    case promptTitle
    case promptSlug
    case promptSummary
    case promptBody
    case manualVariable
    case variable(String)
    case projectID
    case nativeEntry
}
