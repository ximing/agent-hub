import AgentHubUI
import SwiftUI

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
            .foregroundStyle(palette.text)
            .preferredColorScheme(appearance.colorScheme)
    }
}

/// The semantic colors shared by every native Agent Hub screen.
///
/// Prefer these roles over hard-coded colors so light and dark appearances stay
/// coordinated. New roles have defaults to preserve the original memberwise API.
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
    var source: Color = Color(hubHex: 0xEDEDF0)

    static let light = HubPalette(
        background: Color(hubHex: 0xF6F6F8),
        surface: Color(hubHex: 0xFFFFFF),
        text: Color(hubHex: 0x1D1D1F),
        secondaryText: Color(hubHex: 0x646469),
        accent: Color(hubHex: 0x347E65),
        accentText: Color(hubHex: 0xFFFFFF),
        error: Color(hubHex: 0xBD302C),
        errorSurface: Color(hubHex: 0xFFEBE9),
        warning: Color(hubHex: 0x935100),
        separator: Color(hubHex: 0xD9D9DE),
        field: Color(hubHex: 0xFFFFFF),
        selection: Color(hubHex: 0xDDEBE4),
        selectionText: Color(hubHex: 0x2F735B),
        focus: Color(hubHex: 0x347E65),
        success: Color(hubHex: 0x1E7835),
        successSurface: Color(hubHex: 0xE7F5E9),
        info: Color(hubHex: 0x3B6F88),
        infoSurface: Color(hubHex: 0xE8F0F3),
        warningSurface: Color(hubHex: 0xFFF2D9),
        accentHover: Color(hubHex: 0x2A6B54),
        tertiaryText: Color(hubHex: 0x8E8E93),
        subtleSurface: Color(hubHex: 0xE8E8EC),
        controlBorder: Color(hubHex: 0x8E8E93)
    )

    static let dark = HubPalette(
        background: Color(hubHex: 0x242426),
        surface: Color(hubHex: 0x1E1E20),
        text: Color(hubHex: 0xF5F5F7),
        secondaryText: Color(hubHex: 0xAEAEB4),
        accent: Color(hubHex: 0x70B596),
        accentText: Color(hubHex: 0x102D23),
        error: Color(hubHex: 0xFF8178),
        errorSurface: Color(hubHex: 0x442726),
        warning: Color(hubHex: 0xF0B75B),
        separator: Color(hubHex: 0x454549),
        field: Color(hubHex: 0x2D2D30),
        selection: Color(hubHex: 0x293E34),
        selectionText: Color(hubHex: 0x91CBAE),
        focus: Color(hubHex: 0x70B596),
        success: Color(hubHex: 0x63C174),
        successSurface: Color(hubHex: 0x203A27),
        info: Color(hubHex: 0x8DB7C8),
        infoSurface: Color(hubHex: 0x26373E),
        warningSurface: Color(hubHex: 0x41341F),
        accentHover: Color(hubHex: 0x86C5A8),
        tertiaryText: Color(hubHex: 0x8D8D93),
        subtleSurface: Color(hubHex: 0x36363A),
        controlBorder: Color(hubHex: 0x8D8D93),
        source: Color(hubHex: 0x29292C)
    )

    static func resolve(_ scheme: ColorScheme) -> HubPalette {
        scheme == .dark ? .dark : .light
    }
}

private extension Color {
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

/// Button-based navigation in the source column and other non-List surfaces.
/// Asset-context row selection is rendered and managed by native List instead.
@MainActor
struct HubSelectableRowStyle: ButtonStyle {
    @Environment(\.hubPalette) private var palette
    var isSelected = false

    func makeBody(configuration: Configuration) -> some View {
        let isHighlighted = isSelected || configuration.isPressed
        return configuration.label
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(isHighlighted ? palette.selectionText : palette.text)
            .background(
                isHighlighted ? palette.selection : Color.clear,
                in: RoundedRectangle(cornerRadius: 7)
            )
            .environment(\.hubControlPressed, configuration.isPressed)
            .contentShape(Rectangle())
            .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

@MainActor
struct HubToolbarButtonStyle: ButtonStyle {
    @Environment(\.hubPalette) private var palette

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(configuration.isPressed ? palette.selectionText : palette.secondaryText)
            .padding(5)
            .background(
                configuration.isPressed ? palette.selection : Color.clear,
                in: RoundedRectangle(cornerRadius: 6)
            )
            .contentShape(Rectangle())
    }
}

/// The visual treatment of a `HubAction`.
enum HubActionRole {
    case primary
    case secondary
    case quiet
    case destructive
}

/// A compact, flat action button using the Hub semantic palette.
///
/// The original title, accessibility label, enabled state, and action interface
/// remains valid. Use `role` and `systemImage` for secondary or icon actions.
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
        configuration.label
            .font((fillsWidth ? Font.system(size: 14) : HubControlMetrics.font).weight(.medium))
            .foregroundStyle(foregroundColor(isPressed: configuration.isPressed))
            .padding(.horizontal, 11)
            .padding(.vertical, fillsWidth ? 8 : 5)
            .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: fillsWidth ? 40 : HubControlMetrics.height)
            .background(
                backgroundColor(isPressed: configuration.isPressed),
                in: RoundedRectangle(cornerRadius: 6)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(borderColor(isPressed: configuration.isPressed), lineWidth: borderWidth)
            }
            .onHover { hovered = enabled && $0 }
            .onChange(of: enabled) { _, _ in hovered = false }
    }

    private func foregroundColor(isPressed: Bool) -> Color {
        // Disabled controls need their own color pair. Fading a dark label and
        // its green fill together destroys contrast in the dark appearance.
        guard enabled else { return palette.secondaryText }
        return switch role {
        case .primary: palette.accentText
        case .secondary: isPressed ? palette.selectionText : palette.text
        case .quiet: isPressed ? palette.selectionText : palette.accent
        case .destructive: palette.error
        }
    }

    private func backgroundColor(isPressed: Bool) -> Color {
        guard enabled else {
            return role == .quiet ? .clear : palette.subtleSurface
        }
        return switch role {
        case .primary: isPressed || hovered ? palette.accentHover : palette.accent
        case .secondary: isPressed ? palette.selection : (hovered ? palette.subtleSurface : palette.surface)
        case .quiet: isPressed ? palette.selection : Color.clear
        case .destructive: isPressed ? palette.errorSurface : Color.clear
        }
    }

    private func borderColor(isPressed: Bool) -> Color {
        guard enabled else { return role == .quiet ? .clear : palette.separator }
        return switch role {
        case .primary: isPressed || hovered ? palette.accentHover : palette.accent
        case .secondary, .destructive: palette.separator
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
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(palette.error)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(failure.code == "CROSS_READER_SEMANTIC_GAP" ? "调用要求尚不能满足" : failure.code == "TARGET_PATH_CONFLICT" ? "共享入口的安装设置冲突" : failure.code)
                    .font(.headline)
                    .foregroundStyle(palette.error)
                Text(failure.message)
                    .foregroundStyle(palette.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.errorSurface, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("错误 \(failure.code)。\(failure.message)")
    }
}

@MainActor
struct HubSection<Content: View>: View {
    @Environment(\.hubPalette) private var palette
    var title: String
    var label: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(palette.text)
                .accessibilityAddTraits(.isHeader)
                .accessibilityLabel(label)
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(palette.separator))
    }
}

@MainActor
struct HubField: View {
    @Environment(\.hubPalette) private var palette
    var title: String
    var text: Binding<String>
    var focus: FocusState<HubFieldFocus?>.Binding
    var target: HubFieldFocus

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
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
    var text: Binding<String>
    var focus: FocusState<HubFieldFocus?>.Binding
    var target: HubFieldFocus

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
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
