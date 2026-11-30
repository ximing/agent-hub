import AgentHubUI
import SwiftUI

/// Compact, truthful background work above the account footer. Indeterminate by design:
/// models report stages, never estimated durations or fabricated percentages.
struct BackgroundActivityCard: View {
    @Environment(\.hubPalette) private var palette
    let snapshot: BackgroundActivitySnapshot
    @State private var isExpanded = false

    init(snapshot: BackgroundActivitySnapshot, initiallyExpanded: Bool = false) {
        self.snapshot = snapshot
        _isExpanded = State(initialValue: initiallyExpanded)
    }

    var body: some View {
        if let primary = snapshot.primary {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: symbol(for: primary.stage))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(primary.stage == .waiting ? palette.secondaryText : palette.accent)
                        .frame(width: 16, height: 16)
                        .padding(.top, 1)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Text(primary.title)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(palette.text)
                                .lineLimit(1)
                            if snapshot.count > 1 {
                                Text("\(snapshot.count)")
                                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                                    .foregroundStyle(palette.secondaryText)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(palette.subtleSurface, in: Capsule())
                            }
                        }
                        Text(primary.detail)
                            .font(.system(size: 10.5))
                            .foregroundStyle(palette.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if snapshot.count > 1 {
                        Button {
                            isExpanded.toggle()
                        } label: {
                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(palette.secondaryText)
                                .frame(width: 18, height: 18)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(isExpanded ? "收起任务队列" : "展开任务队列")
                        .accessibilityLabel(isExpanded ? "收起任务队列" : "展开 \(snapshot.count) 项任务")
                    }
                }

                HStack(spacing: 6) {
                    Text(primary.stage == .waiting ? "等待另一项任务" : "当前阶段")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(palette.tertiaryText)
                    Text(primary.stage.label)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(primary.stage == .waiting ? palette.secondaryText : palette.accent)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(
                            (primary.stage == .waiting ? palette.subtleSurface : palette.selection),
                            in: Capsule()
                        )
                }

                if primary.stage != .waiting {
                    IndeterminateActivityBar(tint: palette.accent, track: palette.subtleSurface)
                        .frame(height: 3)
                        .accessibilityLabel("任务正在进行，无法测量百分比")
                }

                if isExpanded, snapshot.count > 1 {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(snapshot.items.dropFirst()) { item in
                            HStack(alignment: .top, spacing: 7) {
                                Image(systemName: symbol(for: item.stage))
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(item.stage == .waiting ? palette.tertiaryText : palette.secondaryText)
                                    .frame(width: 12)
                                    .padding(.top, 1)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("\(item.title) · \(item.stage.label)")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(palette.text)
                                    Text(item.detail)
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(palette.tertiaryText)
                                        .lineLimit(2)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                    .padding(.top, 2)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .padding(10)
            .background(palette.elevatedSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(palette.separator, lineWidth: 1)
            }
            .padding(.horizontal, 10)
            .padding(.top, 4)
            .padding(.bottom, 2)
            .accessibilityElement(children: .contain)
            .onChange(of: snapshot.count) { _, count in
                if count < 2 { isExpanded = false }
            }
        }
    }

    private func symbol(for stage: BackgroundActivityStage) -> String {
        switch stage {
        case .checking: "magnifyingglass"
        case .preparing: "shippingbox"
        case .downloading: "arrow.down.circle"
        case .validating: "checkmark.shield"
        case .installing: "arrow.down.to.line"
        case .syncing: "arrow.triangle.2.circlepath"
        case .waiting: "clock"
        }
    }
}

struct HubSuccessStatusPill: View {
    @Environment(\.hubPalette) private var palette
    let message: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 10.5, weight: .semibold))
            Text(message)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(palette.success)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(palette.successSurface, in: Capsule())
        .overlay {
            Capsule().stroke(palette.success.opacity(0.18), lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(message)
    }
}

struct HubWaitingStatusView: View {
    @Environment(\.hubPalette) private var palette
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: "clock")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(palette.info)
                .padding(.top, 1)
            Text(message)
                .font(.system(size: 11.5))
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(palette.infoSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("等待另一个安装任务。\(message)")
    }
}

private struct IndeterminateActivityBar: View {
    let tint: Color
    let track: Color
    @State private var travels = false

    var body: some View {
        GeometryReader { proxy in
            let segmentWidth = max(32, proxy.size.width * 0.28)
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                Capsule()
                    .fill(tint.opacity(0.72))
                    .frame(width: segmentWidth)
                    .offset(x: travels ? max(0, proxy.size.width - segmentWidth) : 0)
            }
            .onAppear {
                withAnimation(.easeInOut(duration: 1.15).repeatForever(autoreverses: true)) {
                    travels = true
                }
            }
            .onDisappear { travels = false }
        }
        .clipShape(Capsule())
    }
}
