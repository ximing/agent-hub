import SwiftUI

/// Core form & control metrics shared across Agent Hub.
enum HubControlMetrics {
    static let height: CGFloat = 30
    static let radius: CGFloat = 7
    static let font = Font.system(size: 12.5)
    static let labelFont = Font.system(size: 11.5)
}

/// Installed on every application window, including inherited sheets.
struct HubControlTheme: ViewModifier {
    func body(content: Content) -> some View {
        content
            .buttonStyle(HubActionButtonStyle(role: .secondary))
            .textFieldStyle(HubInputStyle())
            .toggleStyle(HubCheckboxStyle())
    }
}

/// Preserves TextField bindings, multiline input, submit and external focus APIs.
struct HubInputStyle: TextFieldStyle {
    @Environment(\.hubPalette) private var palette
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool

    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .labelsHidden()
            .multilineTextAlignment(.leading)
            .textFieldStyle(.plain)
            .font(HubControlMetrics.font)
            .foregroundStyle(palette.text)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(minHeight: HubControlMetrics.height)
            .background(palette.field, in: RoundedRectangle(cornerRadius: HubControlMetrics.radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: HubControlMetrics.radius, style: .continuous)
                    .stroke(focused ? palette.focus : palette.separator, lineWidth: 1)
            }
            .overlay {
                RoundedRectangle(cornerRadius: HubControlMetrics.radius + 1, style: .continuous)
                    .stroke(focused ? palette.focus.opacity(0.22) : .clear, lineWidth: 3)
            }
            .focused($focused)
            .focusEffectDisabled()
            .opacity(enabled ? 1 : 0.45)
    }
}

/// Labeled text input used by form pages; styling remains reusable on native TextField.
struct HubInput: View {
    @Environment(\.hubPalette) private var palette
    var title: String
    @Binding var text: String
    var prompt: Text?
    var axis: Axis
    var showsTitle: Bool

    init(_ title: String, text: Binding<String>, prompt: Text? = nil, axis: Axis = .horizontal, showsTitle: Bool = true) {
        self.title = title
        self._text = text
        self.prompt = prompt
        self.axis = axis
        self.showsTitle = showsTitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if showsTitle {
                Text(title)
                    .font(HubControlMetrics.labelFont.weight(.medium))
                    .foregroundStyle(palette.secondaryText)
            }
            TextField(title, text: $text, prompt: prompt, axis: axis)
                .textFieldStyle(HubInputStyle())
                .accessibilityLabel(title)
        }
    }
}

/// The standard checkbox supplies drawing, keyboard activation and accessibility.
/// Explicitly choosing .checkbox here avoids recursing into the window theme.
struct HubCheckboxStyle: ToggleStyle {
    @Environment(\.hubPalette) private var palette

    func makeBody(configuration: Configuration) -> some View {
        Toggle(isOn: configuration.$isOn) { configuration.label }
            .toggleStyle(.checkbox)
            .controlSize(.small)
            .font(HubControlMetrics.labelFont)
            .tint(palette.accent)
    }
}

/// A native menu picker, including its closed field and selected-item checkmark.
struct HubSelect<Value: Hashable>: View {
    @Environment(\.hubPalette) private var palette
    var title: String
    @Binding var selection: Value
    var options: [(title: String, value: Value)]
    var showsTitle = true

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if showsTitle {
                Text(title)
                    .font(HubControlMetrics.labelFont.weight(.medium))
                    .foregroundStyle(palette.secondaryText)
            }
            Picker(title, selection: $selection) {
                if !options.contains(where: { $0.value == selection }) {
                    Text("请选择").tag(selection).disabled(true)
                }
                ForEach(options, id: \.value) { option in
                    Text(option.title).tag(option.value)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .buttonStyle(.automatic)
            .controlSize(.small)
            .font(HubControlMetrics.font)
            .tint(palette.accent)
            .frame(maxWidth: .infinity, minHeight: HubControlMetrics.height, alignment: .leading)
            .disabled(options.isEmpty)
            .accessibilityLabel(title)
        }
    }
}

/// The system radio-group picker owns drawing, focus and keyboard navigation.
struct HubRadioGroup<Value: Hashable>: View {
    @Environment(\.hubPalette) private var palette
    var title: String
    @Binding var selection: Value
    var options: [(title: String, value: Value)]

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(options, id: \.value) { option in
                Text(option.title).tag(option.value)
            }
        }
        .pickerStyle(.radioGroup)
        .horizontalRadioGroupLayout()
        .labelsHidden()
        .buttonStyle(.automatic)
        .controlSize(.small)
        .font(HubControlMetrics.labelFont)
        .tint(palette.accent)
        .frame(minHeight: HubControlMetrics.height, alignment: .leading)
        .accessibilityLabel(title)
    }
}

/// Shared multiline input surface, preserving native text selection and editing.
struct HubTextArea: View {
    @Environment(\.hubPalette) private var palette
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool
    @Binding var text: String
    var minHeight: CGFloat = 180

    var body: some View {
        TextEditor(text: $text)
            .font(.system(size: 12.5, design: .monospaced))
            .foregroundStyle(palette.text)
            .scrollContentBackground(.hidden)
            .padding(10)
            .frame(minHeight: minHeight)
            .background(palette.field, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(focused ? palette.focus : palette.separator, lineWidth: 1)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(focused ? palette.focus.opacity(0.2) : .clear, lineWidth: 3)
            }
            .focused($focused)
            .focusEffectDisabled()
            .opacity(enabled ? 1 : 0.45)
    }
}
