import AgentHubContract
import AgentHubUI
import Foundation
import SwiftUI

/// Read-only server revision history exposed by `RevisionListModel`.
///
/// Loading, refresh, pagination and comparison all use real Revision responses;
/// no session-only record is presented as a complete server history.
struct RevisionHistoryView: View {
    @Environment(\.hubPalette) private var palette
    @FocusState private var revisionFocus: RevisionHistoryFocus?
    @State private var targetID = ""
    @State private var baseID: String?
    @State private var diffController = DiffController()

    @State private var draftNotice = ""

    private let model: AppModel
    private let shell: HubShellState
    private static let noBaseSelection = "__agent_hub_no_base_revision__"

    init(model: AppModel, shell: HubShellState) {
        self.model = model
        self.shell = shell
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(palette.separator)
            capabilityNotice
            Divider().overlay(palette.separator)
            content
        }
        .frame(minWidth: 720, idealWidth: 980, minHeight: 540, idealHeight: 680)
        .background(palette.background)
        .navigationTitle("版本历史")
        .task(id: selectedAssetID) {
            await model.revisions.select(assetID: selectedAssetID)
            synchronizeSelection()
        }
        .task(id: SessionDiffTaskIdentity(sessionEpoch: model.session.sessionEpoch, comparison: comparisonRequest?.identity)) {
            await diffController.load(comparisonRequest)
        }
        .onDisappear {
            diffController.clear()
        }
        .onChange(of: model.session.authenticated) { _, authenticated in
            if !authenticated { diffController.clear() }
        }
        .onChange(of: model.session.sessionEpoch) { _, _ in
            diffController.clear()
            targetID = ""
            baseID = nil
        }
        .onAppear {
            synchronizeSelection()
            applyRequestedFocus()
        }
        .onChange(of: model.focusToken) { _, _ in
            applyRequestedFocus()
        }
        .onChange(of: revisionIDs) { _, _ in
            synchronizeSelection()
        }
        .onChange(of: headRevisionID) { _, _ in
            synchronizeSelection()
        }
        .onChange(of: targetID) { _, _ in
            baseID = defaultBaseID(for: selectedTarget)
        }
    }

    @ViewBuilder
    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 7) {
                Text(breadcrumb)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                Text("版本历史")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(palette.text)
                    .accessibilityAddTraits(.isHeader)
                Text("不可变版本按创建时间排序。选择真实版本以查看元数据和正文统一差异；不会回写或删除历史。")
                    .font(.callout)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            HubBadge(title: "只读", tone: .info, systemImage: "lock.fill")
            HubAction(
                title: model.revisions.phase == .loading ? "正在刷新" : "刷新历史",
                label: "从服务端刷新版本历史",
                enabled: selectedAssetID != nil && model.revisions.phase != .loading,
                role: .secondary,
                systemImage: "arrow.clockwise"
            ) {
                Task {
                    await model.revisions.refresh()
                    synchronizeSelection()
                }
            }
            .focused($revisionFocus, equals: .refresh)
            HubAction(
                title: "以此版本新建草稿",
                label: "把所选版本的内容复制到编辑器草稿",
                enabled: selectedTarget != nil && selectedAsset != nil && model.revisions.phase != .loading,
                role: .secondary,
                systemImage: "square.and.pencil"
            ) {
                guard let revision = selectedTarget, let asset = selectedAsset else { return }
                if let notice = model.editor.seedDraft(from: revision, asset: asset) {
                    draftNotice = notice
                } else {
                    draftNotice = ""
                    shell.destination = .editor
                }
            }
            .accessibilityHint("把该版本内容复制进草稿。保存时仍以当前 Head 为 baseRevisionId。不会回滚、覆盖或删除历史。")
        }
        .padding(20)
        .background(palette.surface)
        if !draftNotice.isEmpty {
            Text(draftNotice)
                .font(.caption)
                .foregroundStyle(palette.warning)
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
        }
        }
    }

    @ViewBuilder
    private var capabilityNotice: some View {
        if let failure = model.revisions.failure {
            HStack(alignment: .top, spacing: 12) {
                HubErrorBanner(failure: failure)
                if !orderedRevisions.isEmpty {
                    Text("刷新失败，保留此前已读取的服务端版本。")
                        .font(.caption)
                        .foregroundStyle(palette.warning)
                }
            }
            .padding(12)
            .background(palette.warningSurface)
        } else {
            HStack(spacing: 9) {
                if model.revisions.phase == .loading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(palette.success)
                        .accessibilityHidden(true)
                }
                Text(model.revisions.phase == .loading ? "正在从服务端读取不可变版本历史…" : "版本列表来自服务端历史 API；正文差异仅使用已读取的真实 Revision。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                Spacer()
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.subtleSurface)
        }
    }

    @ViewBuilder
    private var content: some View {
        if selectedAssetID == nil {
            HubEmptyState(
                systemImage: "doc.text.magnifyingglass",
                title: "尚未选择资产",
                message: "请先在资产库选择资产。未选择时不会读取或混合不同资产的版本历史。"
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.revisions.phase == .loading && orderedRevisions.isEmpty {
            ProgressView("正在读取服务端版本历史…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !model.revisions.opened {
            HubEmptyState(
                systemImage: "clock.arrow.circlepath",
                title: "版本记录尚未打开",
                message: "打开后从服务端读取真实 Revision，不会生成示例历史。"
            ) {
                HubAction(
                    title: "打开版本记录",
                    label: "打开当前资产的服务端版本历史",
                    enabled: selectedAssetID != nil,
                    role: .secondary,
                    systemImage: "clock.arrow.circlepath"
                ) {
                    model.revisions.open(assetID: selectedAssetID)
                    Task {
                        await model.revisions.load()
                        synchronizeSelection()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if orderedRevisions.isEmpty {
            HubEmptyState(
                systemImage: "clock.arrow.circlepath",
                title: "没有可显示的版本",
                message: emptyHistoryMessage
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HStack(spacing: 0) {
                versionList
                    .frame(width: 238)
                Divider().overlay(palette.separator)
                if let target = selectedTarget {
                    revisionDetail(target)
                } else {
                    HubEmptyState(
                        systemImage: "doc.plaintext",
                        title: "选择一个版本",
                        message: "从左侧选择真实 Revision，查看 Head、base、digest 和正文差异。"
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var versionList: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("版本")
                    .font(.headline)
                    .foregroundStyle(palette.text)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text("\(orderedRevisions.count) 条服务端记录")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)

            if let headRevisionID {
                Text("Head \(shortID(headRevisionID))")
                    .font(.caption.monospaced())
                    .foregroundStyle(palette.secondaryText)
                    .padding(.horizontal, 12)
                    .accessibilityLabel("当前资产 Head \(headRevisionID)")
            } else {
                Text("当前资产未提供 Head")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .padding(.horizontal, 12)
            }

            List(selection: $targetID) {
                ForEach(orderedRevisions, id: \.id.raw) { revision in
                    let selected = selectedTarget?.id.raw == revision.id.raw
                    versionRow(revision, isSelected: selected)
                        .tag(revision.id.raw)
                        .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .background(HubClearTableSelectionHighlight())
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(palette.surface)
            .focused($revisionFocus, equals: .list)
            .accessibilityLabel("版本列表")
            .accessibilityHint("使用上下箭头选择真实服务端 Revision。")

            if model.revisions.nextCursor != nil {
                HubAction(
                    title: model.revisions.phase == .loading ? "正在读取" : "加载更多",
                    label: "加载更多服务端版本",
                    enabled: model.revisions.phase != .loading,
                    role: .secondary,
                    systemImage: "arrow.down.circle"
                ) {
                    Task {
                        await model.revisions.loadMore()
                        synchronizeSelection()
                    }
                }
                .padding(10)
            }
        }
        .background(palette.surface)
    }

    private func versionRow(_ revision: Revision, isSelected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(shortID(revision.id.raw))
                    .font(.callout.monospaced().weight(.semibold))
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if revision.id.raw == headRevisionID {
                    HubBadge(title: "Head", tone: .success, systemImage: "checkmark.circle.fill")
                }
            }
            Text(revisionDate(revision.createdAt.raw))
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
            Text(revision.baseRevisionId.map { "base \(shortID($0.raw))" } ?? "无基础版本")
                .font(.caption2.monospaced())
                .foregroundStyle(palette.tertiaryText)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(palette.isDark ? palette.elevatedSurface : palette.background)
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(palette.accent.opacity(0.5), lineWidth: 1.5)
                    }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(versionRowAccessibility(revision))
        .accessibilityHint("选择后显示版本元数据和统一差异")
    }

    private func revisionDetail(_ target: Revision) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                metadataSection(target)
                comparisonSection(target)
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(palette.background)
    }

    private func metadataSection(_ revision: Revision) -> some View {
        HubSection(
            title: "版本 \(shortID(revision.id.raw))",
            label: "选中版本元数据，Revision ID \(revision.id.raw)"
        ) {
            LabeledContent("状态") {
                HubBadge(
                    title: revisionStatus(revision),
                    tone: revision.id.raw == headRevisionID ? .success : .neutral,
                    systemImage: revision.id.raw == headRevisionID ? "checkmark.circle.fill" : "clock"
                )
            }
            LabeledContent("创建时间") {
                Text(revisionDate(revision.createdAt.raw))
                    .foregroundStyle(palette.text)
                    .accessibilityLabel("创建时间 \(revision.createdAt.raw)")
            }
            LabeledContent("Head") {
                metadataValue(headRevisionID ?? "当前资产未提供")
            }
            LabeledContent("基础版本 base") {
                metadataValue(revision.baseRevisionId?.raw ?? "无")
            }
            LabeledContent("Revision ID") {
                metadataValue(revision.id.raw)
            }
            LabeledContent("Digest") {
                metadataValue(revision.contentDigest.raw)
            }
        }
    }

    private func metadataValue(_ value: String) -> some View {
        Text(value)
            .font(.caption.monospaced())
            .foregroundStyle(palette.text)
            .textSelection(.enabled)
            .multilineTextAlignment(.trailing)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func comparisonSection(_ target: Revision) -> some View {
        HubSection(title: "统一差异", label: "版本正文统一差异，只读") {
            HStack(spacing: 10) {
                HubSelect(title: "基础版本", selection: baseSelection,
                    options: [("无（显示完整正文）", Self.noBaseSelection)] + orderedRevisions.map { (shortID($0.id.raw), $0.id.raw) })
                .accessibilityLabel("基础版本")
                .accessibilityHint("选择旧版本作为差异左侧；无表示从空正文显示目标版本全文")

                HubSelect(title: "目标版本", selection: $targetID,
                    options: orderedRevisions.map { (shortID($0.id.raw), $0.id.raw) })
                .accessibilityLabel("目标版本")
                .accessibilityHint("选择差异右侧的版本")
            }

            if let missingBase = unavailableDeclaredBase(target) {
                notice(
                    icon: "exclamationmark.triangle",
                    text: "目标版本声明的 base \(missingBase) 不在当前已加载历史中。可加载更多或刷新；未读取其正文，也不会用相邻版本冒充。",
                    tone: .warning
                )
            }

            if baseID == nil {
                notice(
                    icon: "info.circle",
                    text: "未选择基础版本：以下以空正文为左侧，展示目标版本完整内容；这不代表它是服务端首个版本。",
                    tone: .info
                )
            }

            diffContents(target: target)
        }
    }

    @ViewBuilder
    private func diffContents(target: Revision) -> some View {
        if let targetBody = readableBody(target),
           baseID == nil || readableBody(selectedBase) != nil {
            if targetBody.omittedFileCount > 0 || (selectedBase.flatMap { readableBody($0)?.omittedFileCount } ?? 0) > 0 {
                notice(
                    icon: "info.circle",
                    text: "Skill 按相对路径拼接内联文本；分隔行中的路径来自真实文件。未内联文本的文件不参与正文比较。",
                    tone: .info
                )
            }
            if diffController.identity == comparisonRequest?.identity, let result = diffController.result {
                switch result {
                case .ready(let diff):
                    readyDiff(diff, target: target)
                case .tooLarge:
                    notice(icon: "doc.text", text: "正文超过差异比较规模限制，已改为只读原文查看。限制为总 UTF-8 2 MiB、每侧 20,000 行；裁剪共同前后缀后剩余行数乘积最多 2,000,000。", tone: .warning)
                    originalBody(title: "基础版本原文", text: selectedBase.flatMap { readableBody($0)?.text } ?? "")
                    originalBody(title: "目标版本原文", text: targetBody.text)
                case .canceled:
                    Text("正文比较已取消。")
                        .foregroundStyle(palette.secondaryText)
                }
            } else {
                ProgressView("正在比较版本正文…")
            }
        } else {
            HubEmptyState(
                systemImage: "doc.badge.ellipsis",
                title: "正文不可比较",
                message: bodyUnavailableMessage(target)
            )
        }
    }

    private var comparisonRequest: DiffRequest? {
        guard model.session.authenticated,
              let target = selectedTarget, let targetBody = readableBody(target),
              baseID == nil || readableBody(selectedBase) != nil else { return nil }
        return DiffRequest(
            cacheScopeID: diffController.cacheScopeID,
            identity: DiffComparisonIdentity(
                oldRevisionID: selectedBase?.id.raw,
                newRevisionID: target.id.raw,
                oldTextDigest: selectedBase?.contentDigest.raw ?? "empty-body",
                newTextDigest: target.contentDigest.raw
            ),
            old: selectedBase.flatMap { readableBody($0)?.text } ?? "",
            new: targetBody.text
        )
    }

    private func originalBody(title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            Text(text.isEmpty ? "（空正文）" : text)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(title)，只读")
    }

    private func readyDiff(_ diff: TextDiff, target: Revision) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("+\(diff.additions)")
                    .foregroundStyle(palette.success)
                Text("−\(diff.deletions)")
                    .foregroundStyle(palette.error)
                if !diff.hasChanges {
                    HubBadge(title: "正文无变化", tone: .neutral, showsDot: false)
                }
                Spacer()
                Text("旧版本 → 目标版本")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
            .font(.callout.monospaced().weight(.semibold))
            .accessibilityElement(children: .combine)
            .accessibilityLabel("新增 \(diff.additions) 行，删除 \(diff.deletions) 行\(diff.hasChanges ? "" : "，正文无变化")")

            VStack(spacing: 0) {
                HStack {
                    Text("\(target.kind.raw) · 统一差异")
                        .font(.caption.monospaced())
                        .foregroundStyle(palette.secondaryText)
                    Spacer()
                    HubBadge(title: "只读", tone: .neutral, showsDot: false)
                }
                .padding(9)
                Divider().overlay(palette.separator)
                HStack(spacing: 0) {
                    Text("旧").frame(width: 44, alignment: .trailing)
                    Text("新").frame(width: 52, alignment: .trailing)
                    Text("").frame(width: 20)
                    Text("正文").frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.caption2.monospaced())
                .foregroundStyle(palette.secondaryText)
                .padding(.vertical, 5)
                .padding(.horizontal, 8)
                .background(palette.subtleSurface)
                .accessibilityHidden(true)

                if diff.lines.isEmpty {
                    Text("两侧正文均为空。")
                        .font(.callout)
                        .foregroundStyle(palette.secondaryText)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(diff.lines) { line in
                            RevisionHistoryDiffLine(line: line)
                        }
                    }
                }
            }
            .background(palette.field, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(palette.separator))
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("统一差异正文")
        }
    }

    private func notice(icon: String, text: String, tone: HubBadgeTone) -> some View {
        let color = tone == .warning ? palette.warning : palette.info
        let background = tone == .warning ? palette.warningSurface : palette.infoSurface
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .accessibilityHidden(true)
            Text(text)
                .font(.caption)
                .foregroundStyle(palette.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background, in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .combine)
    }

    private var selectedAssetID: String? {
        model.browser.selectedID ?? model.prompt.assetID
    }

    private var selectedAsset: Asset? {
        guard let selectedAssetID else { return nil }
        return model.browser.assets.first { $0.id.raw == selectedAssetID }
    }

    private var headRevisionID: String? {
        selectedAsset?.headRevisionId?.raw
    }

    private var breadcrumb: String {
        guard let selectedAsset else { return "资产 / 版本" }
        return "\(selectedAsset.kind.raw.capitalized) / \(selectedAsset.slug) / 版本"
    }

    private var emptyHistoryMessage: String {
        if model.revisions.phase == .failed {
            return "服务端版本历史读取失败；错误已单独显示。失败不会被解释为空历史。"
        }
        if let headRevisionID {
            return "服务端此页没有返回版本，但资产声明了 Head \(headRevisionID)。请刷新确认；不会生成占位版本或伪造差异。"
        }
        return "服务端历史查询返回空页。这表示当前查询没有版本记录，不会生成本地示例版本。"
    }

    private var orderedRevisions: [Revision] {
        model.revisions.visible.sorted { lhs, rhs in
            switch (parseDate(lhs.createdAt.raw), parseDate(rhs.createdAt.raw)) {
            case let (left?, right?):
                if left != right { return left > right }
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                break
            }
            if lhs.createdAt.raw != rhs.createdAt.raw {
                return lhs.createdAt.raw > rhs.createdAt.raw
            }
            return lhs.id.raw < rhs.id.raw
        }
    }

    private var revisionIDs: [String] {
        orderedRevisions.map { $0.id.raw }
    }

    private var selectedTarget: Revision? {
        let revisions = orderedRevisions
        if let exact = revisions.first(where: { $0.id.raw == targetID }) {
            return exact
        }
        if let headRevisionID,
           let head = revisions.first(where: { $0.id.raw == headRevisionID }) {
            return head
        }
        return revisions.first
    }

    private var selectedBase: Revision? {
        guard let baseID else { return nil }
        return orderedRevisions.first { $0.id.raw == baseID }
    }

    private var baseSelection: SwiftUI.Binding<String> {
        SwiftUI.Binding(
            get: { baseID ?? Self.noBaseSelection },
            set: { baseID = $0 == Self.noBaseSelection ? nil : $0 }
        )
    }

    private func defaultBaseID(for target: Revision?) -> String? {
        guard let declaredBase = target?.baseRevisionId?.raw,
              orderedRevisions.contains(where: { $0.id.raw == declaredBase })
        else {
            return nil
        }
        return declaredBase
    }

    private func applyRequestedFocus() {
        guard model.focus == .revisionList else { return }
        revisionFocus = orderedRevisions.isEmpty ? .refresh : .list
    }

    private func synchronizeSelection() {
        let revisions = orderedRevisions
        if !revisions.contains(where: { $0.id.raw == targetID }) {
            if let headRevisionID,
               revisions.contains(where: { $0.id.raw == headRevisionID }) {
                targetID = headRevisionID
            } else {
                targetID = revisions.first?.id.raw ?? ""
            }
        }
        if let baseID, !revisions.contains(where: { $0.id.raw == baseID }) {
            self.baseID = nil
        }
        if targetID.isEmpty {
            baseID = nil
        } else if selectedBase == nil {
            baseID = defaultBaseID(for: selectedTarget)
        }
    }

    private func unavailableDeclaredBase(_ target: Revision) -> String? {
        guard let declaredBase = target.baseRevisionId?.raw,
              !orderedRevisions.contains(where: { $0.id.raw == declaredBase })
        else {
            return nil
        }
        return declaredBase
    }

    private func revisionStatus(_ revision: Revision) -> String {
        if revision.id.raw == headRevisionID { return "Head" }
        return headRevisionID == nil ? "服务端版本 · Head 未确认" : "服务端历史版本"
    }

    private func versionRowAccessibility(_ revision: Revision) -> String {
        [
            "版本 \(revision.id.raw)",
            revision.id.raw == headRevisionID ? "Head" : nil,
            "创建时间 \(revision.createdAt.raw)",
            revision.baseRevisionId.map { "基础版本 \($0.raw)" } ?? "无基础版本",
        ]
        .compactMap { $0 }
        .joined(separator: "，")
    }

    private func bodyUnavailableMessage(_ target: Revision) -> String {
        if case .unknown(let raw) = target.content {
            return "未知内容类型 \(raw) 没有可安全提取的正文。仅显示真实元数据，不用类型名称或空字符串冒充正文。"
        }
        if case .skill = target.content {
            return "此 Skill 没有内联文本文件可供比较。未内联文本不会被当作空正文。"
        }
        if selectedBase != nil {
            return "基础版本没有可读取的内联正文。请选择其他真实基础版本，或选择“无”查看目标版本全文。"
        }
        return "此版本没有可读取的内联正文；仅显示真实元数据。"
    }

    private func readableBody(_ revision: Revision?) -> ReadableRevisionBody? {
        guard let revision else { return nil }
        switch revision.content {
        case .prompt(let content):
            return ReadableRevisionBody(text: content.body, omittedFileCount: 0)
        case .command(let content):
            return ReadableRevisionBody(text: content.body, omittedFileCount: 0)
        case .rule(let content):
            return ReadableRevisionBody(text: content.body, omittedFileCount: 0)
        case .skill(let content):
            let textualFiles = content.files.compactMap { file -> (path: String, text: String)? in
                guard let text = file.text else { return nil }
                return (file.relativePath, text)
            }
            .sorted { $0.path < $1.path }
            guard !textualFiles.isEmpty else { return nil }
            let text = textualFiles
                .map { "### \($0.path)\n\($0.text)" }
                .joined(separator: "\n\n")
            return ReadableRevisionBody(
                text: text,
                omittedFileCount: content.files.count - textualFiles.count
            )
        case .unknown:
            return nil
        }
    }

    private func revisionDate(_ raw: String) -> String {
        HubTimestamp.abbreviated(raw)
    }

    private func parseDate(_ raw: String) -> Date? {
        HubTimestamp.parse(raw)
    }

    private func shortID(_ value: String) -> String {
        guard value.count > 13 else { return value }
        return "\(value.prefix(8))…\(value.suffix(4))"
    }
}

private enum RevisionHistoryFocus: Hashable {
    case list
    case refresh
}

private struct ReadableRevisionBody {
    let text: String
    let omittedFileCount: Int
}

private struct RevisionHistoryDiffLine: View {
    @Environment(\.hubPalette) private var palette
    let line: TextDiff.Line

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Text(number(line.oldLineNumber))
                .frame(width: 44, alignment: .trailing)
            Text(number(line.newLineNumber))
                .frame(width: 52, alignment: .trailing)
            Text(line.prefix)
                .frame(width: 20)
                .foregroundStyle(prefixColor)
                .fontWeight(.bold)
            Text(line.text.isEmpty ? " " : line.text)
                .foregroundStyle(palette.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(.callout, design: .monospaced))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(backgroundColor)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var prefixColor: Color {
        switch line.kind {
        case .context: palette.secondaryText
        case .addition: palette.success
        case .deletion: palette.error
        }
    }

    private var backgroundColor: Color {
        switch line.kind {
        case .context: .clear
        case .addition: palette.successSurface
        case .deletion: palette.errorSurface
        }
    }

    private var accessibilityText: String {
        let kind: String
        let position: String
        switch line.kind {
        case .context:
            kind = "上下文"
            position = "旧行 \(line.oldLineNumber.map(String.init) ?? "无")，新行 \(line.newLineNumber.map(String.init) ?? "无")"
        case .addition:
            kind = "新增"
            position = "新行 \(line.newLineNumber.map(String.init) ?? "无")"
        case .deletion:
            kind = "删除"
            position = "旧行 \(line.oldLineNumber.map(String.init) ?? "无")"
        }
        let newline = line.hasNewline ? "" : "，此行末尾没有换行符"
        let content = line.text.isEmpty ? "空行" : line.text
        return "\(kind)，\(position)\(newline)，\(content)"
    }

    private func number(_ value: Int?) -> String {
        value.map(String.init) ?? ""
    }
}
