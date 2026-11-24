import SwiftUI

/// Native segmented selection with its ideal, content-sized width.
struct HubSegmentedControl<Value: Hashable>: View {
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

/// A compact Agent Hub brand mark drawn entirely with native SwiftUI shapes.
///
/// The mark is decorative by default; give the surrounding brand lockup an
/// accessibility label rather than repeating the app name for this image.
@MainActor
struct HubBrandMark: View {
    @Environment(\.hubPalette) private var palette

    /// The width and height of the square mark.
    var size: CGFloat = 36

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(palette.accent)

            HubNetworkGlyph()
                .stroke(
                    palette.accentText,
                    style: StrokeStyle(
                        lineWidth: max(1, size * 0.045),
                        lineCap: .round,
                        lineJoin: .round
                    )
                )
                .padding(size * 0.21)

            HubSparkle()
                .fill(palette.accentText.opacity(0.9))
                .frame(width: size * 0.2, height: size * 0.2)
                .offset(x: size * 0.29, y: -size * 0.29)
        }
        .frame(width: size, height: size)
        .overlay {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .stroke(palette.accentText.opacity(0.18), lineWidth: 1)
        }
        .accessibilityHidden(true)
    }
}

private struct HubNetworkGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX * 0.9, y: rect.midY * 1.08)
        let satellites = [
            CGPoint(x: rect.width * 0.25, y: rect.height * 0.34),
            CGPoint(x: rect.width * 0.64, y: rect.height * 0.29),
            CGPoint(x: rect.width * 0.3, y: rect.height * 0.74),
        ]
        var path = Path()
        for satellite in satellites {
            path.move(to: center)
            path.addLine(to: satellite)
        }
        path.addEllipse(in: circleRect(center: center, radius: rect.width * 0.085, in: rect))
        for satellite in satellites {
            path.addEllipse(in: circleRect(center: satellite, radius: rect.width * 0.07, in: rect))
        }
        return path
    }

    private func circleRect(center: CGPoint, radius: CGFloat, in rect: CGRect) -> CGRect {
        CGRect(
            x: rect.minX + center.x - radius,
            y: rect.minY + center.y - radius,
            width: radius * 2,
            height: radius * 2
        )
    }
}

private struct HubSparkle: Shape {
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let outer = min(rect.width, rect.height) * 0.5
        let inner = outer * 0.24
        var path = Path()
        for index in 0..<8 {
            let angle = Double(index) * .pi / 4 - .pi / 2
            let radius = index.isMultiple(of: 2) ? outer : inner
            let point = CGPoint(
                x: center.x + cos(angle) * radius,
                y: center.y + sin(angle) * radius
            )
            if index == 0 {
                path.move(to: point)
            } else {
                path.addLine(to: point)
            }
        }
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

/// A small, non-interactive status label with an optional SF Symbol.
///
/// When no symbol is supplied, a restrained status dot is shown by default.
@MainActor
struct HubBadge: View {
    @Environment(\.hubPalette) private var palette

    var title: String
    var tone: HubBadgeTone = .neutral
    var systemImage: String? = nil
    var showsDot: Bool = true

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .accessibilityHidden(true)
            } else if showsDot {
                Circle()
                    .fill(foregroundColor)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
            }
            Text(title)
                .lineLimit(1)
        }
        .font(.caption2.weight(.medium))
        .foregroundStyle(foregroundColor)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(backgroundColor, in: RoundedRectangle(cornerRadius: 5))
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
///
/// Steps can represent revision creation, binding, validation, and deployment.
/// Supply stable, unique IDs and render the array in chronological order; no
/// networking or workflow behavior is embedded in this view.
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
        HStack(alignment: .top, spacing: 8) {
            VStack(spacing: 0) {
                marker
                if showsConnector {
                    Rectangle()
                        .fill(palette.separator)
                        .frame(width: 1)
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
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(palette.accentText)
            case .failed:
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(palette.accentText)
            case .current:
                Circle()
                    .fill(palette.accentText)
                    .frame(width: 5, height: 5)
            case .pending:
                Circle()
                    .fill(palette.secondaryText.opacity(0.65))
                    .frame(width: 4, height: 4)
            }
        }
        .frame(width: 16, height: 16)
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

/// A reusable empty, loading-free, or no-result message with optional actions.
///
/// Use the trailing view builder for one or more `HubAction` buttons. The
/// convenience initializer without actions produces an `EmptyView` footer.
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
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(palette.secondaryText)
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
                .foregroundStyle(palette.text)
            Text(message)
                .font(.callout)
                .foregroundStyle(palette.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 420)
            actions()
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
