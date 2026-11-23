import AgentHubUI
import SwiftUI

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

    static let light = HubPalette(
        background: Color(red: 0.96, green: 0.96, blue: 0.95),
        surface: Color(red: 1, green: 1, blue: 0.99),
        text: Color(red: 0.08, green: 0.09, blue: 0.11),
        secondaryText: Color(red: 0.22, green: 0.25, blue: 0.30),
        accent: Color(red: 0.05, green: 0.28, blue: 0.58),
        accentText: Color(red: 0.98, green: 0.98, blue: 1),
        error: Color(red: 0.55, green: 0.05, blue: 0.05),
        errorSurface: Color(red: 1, green: 0.93, blue: 0.91),
        warning: Color(red: 0.40, green: 0.24, blue: 0),
        separator: Color(red: 0.75, green: 0.76, blue: 0.78),
        field: Color.white
    )

    static let dark = HubPalette(
        background: Color(red: 0.11, green: 0.12, blue: 0.14),
        surface: Color(red: 0.16, green: 0.17, blue: 0.20),
        text: Color(red: 0.95, green: 0.96, blue: 0.97),
        secondaryText: Color(red: 0.78, green: 0.81, blue: 0.86),
        accent: Color(red: 0.35, green: 0.62, blue: 0.95),
        accentText: Color(red: 0.05, green: 0.10, blue: 0.16),
        error: Color(red: 1, green: 0.72, blue: 0.66),
        errorSurface: Color(red: 0.32, green: 0.12, blue: 0.10),
        warning: Color(red: 1, green: 0.84, blue: 0.50),
        separator: Color(red: 0.35, green: 0.38, blue: 0.42),
        field: Color(red: 0.13, green: 0.14, blue: 0.17)
    )

    static func resolve(_ scheme: ColorScheme) -> HubPalette {
        scheme == .dark ? .dark : .light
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

struct HubAction: View {
    @Environment(\.hubPalette) private var palette
    var title: String
    var label: String
    var enabled: Bool = true
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.body.weight(.semibold))
                .foregroundStyle(enabled ? palette.accentText : palette.secondaryText)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(enabled ? palette.accent : palette.separator, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}

struct HubErrorBanner: View {
    @Environment(\.hubPalette) private var palette
    var failure: PresentedFailure

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(failure.code)
                .font(.headline)
                .foregroundStyle(palette.error)
            Text(failure.message)
                .foregroundStyle(palette.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.errorSurface, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("错误 \(failure.code)。\(failure.message)")
    }
}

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
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(palette.separator))
                .focused(focus, equals: target)
                .accessibilityLabel(title)
        }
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
