import AgentHubUI
import SwiftUI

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
        controlBorder: Color(hubHex: 0x8D8D93)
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
    @Environment(\.hubPalette) private var palette
    var title: String
    var label: String
    var enabled: Bool = true
    var role: HubActionRole = .primary
    var systemImage: String? = nil
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            labelContent
                .font(.body.weight(.semibold))
                .foregroundStyle(foregroundColor)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(backgroundColor, in: RoundedRectangle(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(borderColor, lineWidth: borderWidth)
                }
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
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

    private var foregroundColor: Color {
        switch role {
        case .primary: palette.accentText
        case .secondary: palette.text
        case .quiet: palette.accent
        case .destructive: palette.error
        }
    }

    private var backgroundColor: Color {
        switch role {
        case .primary: palette.accent
        case .secondary: palette.surface
        case .quiet, .destructive: .clear
        }
    }

    private var borderColor: Color {
        switch role {
        case .primary: palette.accent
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
                Text(failure.code)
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
                .textFieldStyle(.plain)
                .foregroundStyle(palette.text)
                .padding(6)
                .background(palette.field, in: RoundedRectangle(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(borderColor, lineWidth: 1)
                }
                .overlay {
                    if isFocused {
                        RoundedRectangle(cornerRadius: 7)
                            .stroke(palette.focus.opacity(0.18), lineWidth: 5)
                    }
                }
                .focused(focus, equals: target)
                .accessibilityLabel(title)
        }
    }

    private var isFocused: Bool {
        focus.wrappedValue == target
    }

    private var borderColor: Color {
        isFocused ? palette.focus : palette.controlBorder
    }
}

enum HubFieldFocus: Hashable {
    case displayName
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
