import AgentHubContract
import AgentHubCore
import AgentHubUI
import SwiftUI

/// Cloud asset details, native installation, Prompt use, and type-specific editing.
/// MainView owns asset browsing and the technical Inspector; this view owns only the Detail content.
struct AssetLibraryView: View {
    @Environment(\.hubPalette) private var palette
    @FocusState private var focus: HubFieldFocus?

    @State private var detailTab = AssetDetailTab.content
    @State private var promptUseRequest: PromptUseRequest?
    @State private var installationRequest: Asset?
    @State private var revisionCache: [String: Revision] = [:]
    @State private var revisionFailures: [String: PresentedFailure] = [:]
    @State private var loadingRevisionAssetID: String?
    @State private var selectedSkillFilePath: String?
    @State private var copiedSlug = false
    @State private var editingUpstreamAssetID: String?
    @State private var upstreamURLDraft = ""
    @State private var savingUpstream = false
    @State private var upstreamError: String?

    private let model: AppModel
    private let shell: HubShellState

    init(model: AppModel, shell: HubShellState) {
        self.model = model
        self.shell = shell
    }

    var body: some View {
        detailColumn
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.background)
            .navigationTitle("资产详情")
            .task(id: revisionTaskID) {
                selectedSkillFilePath = nil
                if editingUpstreamAssetID != selectedAsset?.id.raw {
                    editingUpstreamAssetID = nil
                    upstreamError = nil
                }
                await loadSelectedRevision()
            }
            .onChange(of: model.focusToken) { _, _ in
                applyFocus(model.focus)
            }
            .sheet(isPresented: SwiftUI.Binding(get: { installationRequest != nil }, set: { if !$0 { installationRequest = nil } })) {
                if let asset = installationRequest {
                    AssetInstallationSheet(model: model, inventory: shell.inventory, asset: asset) {
                        shell.destination = .localAssets
                    }
                }
            }
            .sheet(item: $promptUseRequest) { request in
                PromptUseSheet(model: model, asset: request.asset, revision: request.revision)
            }
    }

    @ViewBuilder
    private var detailColumn: some View {
        if let asset = selectedAsset {
            if asset.externalReference != nil {
                externalReferenceContent(asset)
            } else { VStack(alignment: .leading, spacing: 0) {
                detailHeader(asset)
                HubDivider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        switch detailTab {
                        case .content:
                            contentTab(asset)
                        case .variables:
                            variablesTab(asset)
                        case .bindings:
                            bindingsTab(asset)
                        case .compatibility:
                            compatibilityTab(asset)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
                }
                .background(palette.background)
            } }
        } else {
            VStack(spacing: 0) {
                HStack {
                    Text("资产详情")
                        .font(.system(size: 14.5, weight: .bold))
                        .foregroundStyle(palette.secondaryText)
                    Spacer()
                    inspectorToggleButton
                }
                .padding(.horizontal, 20)
                .frame(height: HubLayout.topBarHeight)
                .background {
                    ZStack {
                        palette.surface
                        HubWindowDragArea()
                    }
                }
                HubDivider()
                HubEmptyState(
                    systemImage: "sparkles.rectangle.stack",
                    title: "选择一个资产",
                    message: "从左侧选择资产以预览技能包文件、编辑版本或一键安装到本机 Agent。"
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.background)
            }
        }
    }

    @ViewBuilder private func externalReferenceContent(_ asset: Asset) -> some View {
        if let reference = asset.externalReference {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(asset.title).font(.title2.bold())
                    HubBadge(title: "外部引用", tone: .info)
                }.padding(.horizontal, 16).padding(.top, 16)
                Text("内容由本机插件拉取，未托管在云端。").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16)
                if let plugin = model.plugins.searchablePlugins.first(where: { $0.id == reference.pluginId }) {
                    ExternalSourceView(app: model, plugin: plugin, referenceAsset: asset).id(asset.id.raw)
                } else {
                    ContentUnavailableView("插件未安装或未启用", systemImage: "shippingbox",
                        description: Text("此 Skill 来自外部插件 \(reference.pluginId)，当前电脑未安装或未启用该插件，请在设置 → 插件中安装后预览或安装。"))
                }
            }
        }
    }

    private var inspectorToggleButton: some View {
        Button {
            shell.showsInspector.toggle()
        } label: {
            Image(systemName: "sidebar.right")
                .font(.system(size: 13.5, weight: .medium))
        }
        .buttonStyle(HubToolbarButtonStyle())
        .help(shell.showsInspector ? "隐藏检查器" : "显示检查器")
        .accessibilityLabel(shell.showsInspector ? "隐藏检查器" : "显示检查器")
    }

    private func detailHeader(_ asset: Asset) -> some View {
        let records = model.installations.records.filter { $0.assetID == asset.id.raw }
        return VStack(alignment: .leading, spacing: 0) {
            // Integrated top bar aligned pixel-for-pixel with sidebar and assetContext header
            HStack(alignment: .center, spacing: 11) {
                headerKindIcon(asset)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text(asset.title)
                            .font(.system(size: 15.5, weight: .bold))
                            .foregroundStyle(palette.text)
                            .lineLimit(1)
                            .accessibilityAddTraits(.isHeader)
                        kindPill(asset)
                        if let headID = asset.headRevisionId {
                            HubBadge(title: "v \(shortRevisionID(headID.raw))", tone: .neutral, systemImage: "tag")
                        } else {
                            HubBadge(title: "尚无版本", tone: .warning)
                        }
                    }
                    HStack(spacing: 6) {
                        Button {
                            pasteCopiedText(asset.slug)
                            copiedSlug = true
                            Task {
                                try? await Task.sleep(for: .seconds(1.5))
                                copiedSlug = false
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(asset.slug)
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                                Image(systemName: copiedSlug ? "checkmark" : "doc.on.doc")
                                    .font(.system(size: 9))
                            }
                            .foregroundStyle(copiedSlug ? palette.success : palette.secondaryText)
                        }
                        .buttonStyle(.plain)
                        .help("点击复制 Slug")

                        if !records.isEmpty {
                            Text("·")
                                .foregroundStyle(palette.tertiaryText)
                            Text("已安装 \(records.count) 处")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(palette.success)
                        }
                    }
                }

                Spacer(minLength: 10)

                HStack(spacing: 8) {
                    Button {
                        Task { await model.browser.setFavorite(assetID: asset.id.raw, favorite: !asset.favorite) }
                    } label: {
                        Image(systemName: asset.favorite ? "star.fill" : "star")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(asset.favorite ? palette.warning : palette.secondaryText)
                            .frame(width: 30, height: 30)
                            .background(
                                asset.favorite ? palette.warningSurface : palette.elevatedSurface,
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .stroke(asset.favorite ? palette.warning.opacity(0.35) : palette.separator, lineWidth: 1)
                            }
                    }
                    .buttonStyle(.plain)
                    .disabled(model.browser.updatingFavoriteIDs.contains(asset.id.raw))
                    .help(asset.favorite ? "取消收藏" : "收藏此资产")
                    .accessibilityLabel(asset.favorite ? "取消收藏当前资产" : "收藏当前资产")

                    HubAction(title: "编辑", label: "编辑 \(asset.title)", role: .secondary, systemImage: "square.and.pencil") {
                        openAssetEditor(asset.id.raw, model: model, shell: shell)
                    }

                    if case .known(.skill) = asset.kind {
                        HubAction(
                            title: records.isEmpty ? "安装到 Agent…" : "继续安装…",
                            label: "将 \(asset.title) 安装到 Agent",
                            enabled: asset.headRevisionId != nil && !model.installations.isUserOperationInProgress,
                            systemImage: "arrow.down.to.line"
                        ) {
                            installationRequest = asset
                        }
                    }
                    if case .known(.prompt) = asset.kind {
                        HubAction(title: "使用 Prompt", label: "填写变量并使用 \(asset.title)", systemImage: "doc.on.doc") {
                            promptUseRequest = PromptUseRequest(asset: asset, revision: selectedRevision)
                        }
                    }

                    Rectangle()
                        .fill(palette.separator)
                        .frame(width: 1, height: 18)
                        .padding(.horizontal, 2)

                    inspectorToggleButton
                }
            }
            .padding(.leading, 24)
            .padding(.trailing, 14)
            .frame(height: HubLayout.topBarHeight)
            .background {
                ZStack {
                    palette.surface
                    HubWindowDragArea()
                }
            }

            HubDivider()

            if case .known(.skill) = asset.kind {
                SkillCheckoutBar(model: model, asset: asset)
                HubDivider()
            }

            // Sub-header: description, chips, and tabs
            VStack(alignment: .leading, spacing: 11) {
                if let description = asset.description, !description.isEmpty {
                    Text(description)
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.secondaryText)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !records.isEmpty || !asset.tags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(records) { record in
                                HubAgentChip(
                                    product: record.product,
                                    subtitle: record.projectDirectory?.lastPathComponent ?? "全局",
                                    compact: true
                                )
                            }
                            if !records.isEmpty, !asset.tags.isEmpty {
                                Rectangle()
                                    .fill(palette.separator)
                                    .frame(width: 1, height: 14)
                                    .padding(.horizontal, 2)
                            }
                            ForEach(asset.tags, id: \.self) { tag in
                                Text("#\(tag)")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(palette.secondaryText)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(palette.subtleSurface, in: Capsule())
                            }
                        }
                    }
                }

                HStack {
                    HubPillTabs(selection: $detailTab, items: detailTabItems(for: asset, installedCount: records.count))
                    Spacer()
                    Button {
                        openRevisionHistory(model: model, shell: shell)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.system(size: 11))
                            Text("版本历史")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(palette.secondaryText)
                    }
                    .buttonStyle(.plain)
                    .help("查看完整版本历史和差异 (Shift-Command-R)")
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .background(palette.surface.opacity(0.65))
        }
    }

    @ViewBuilder
    private func headerKindIcon(_ asset: Asset) -> some View {
        switch asset.kind {
        case let .known(kind):
            HubKindIcon(kind: kind, size: 30)
        case .unknown:
            HubKindIcon(systemImage: "doc.text", tint: palette.secondaryText, surface: palette.subtleSurface, size: 30)
        }
    }

    @ViewBuilder
    private func kindPill(_ asset: Asset) -> some View {
        if case let .known(kind) = asset.kind {
            let tint = palette.kindTint(kind)
            HStack(spacing: 4.5) {
                Circle()
                    .fill(tint)
                    .frame(width: 5.5, height: 5.5)
                Text(kindShortTitle(kind))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(palette.subtleSurface, in: Capsule())
            .overlay {
                Capsule().stroke(palette.separator, lineWidth: 1)
            }
        } else {
            HubBadge(title: asset.kind.raw, tone: .neutral, showsDot: false)
        }
    }

    private func detailTabItems(
        for asset: Asset,
        installedCount: Int
    ) -> [(title: String, value: AssetDetailTab, badge: Int?, systemImage: String?)] {
        switch asset.kind {
        case .known(.skill):
            let fileCount: Int? = {
                if case let .skill(skill)? = selectedRevision?.content { return skill.files.count }
                return nil
            }()
            return [
                ("技能包", .content, fileCount, "shippingbox"),
                ("语义与扩展", .variables, nil, "slider.horizontal.3"),
                ("本机安装", .bindings, installedCount > 0 ? installedCount : nil, "arrow.down.to.line"),
                ("能力边界", .compatibility, nil, "checkmark.shield"),
            ]
        case .known(.prompt):
            let varCount: Int? = {
                if case let .prompt(prompt)? = selectedRevision?.content { return prompt.variables.count }
                return nil
            }()
            return [
                ("正文", .content, nil, "doc.text"),
                ("变量", .variables, varCount, "curlybraces"),
                ("使用方式", .bindings, nil, "doc.on.doc"),
                ("能力边界", .compatibility, nil, "checkmark.shield"),
            ]
        default:
            return [
                ("正文", .content, nil, "doc.text"),
                ("参数与条件", .variables, nil, "slider.horizontal.3"),
                ("安装状态", .bindings, installedCount > 0 ? installedCount : nil, "arrow.down.to.line"),
                ("能力边界", .compatibility, nil, "checkmark.shield"),
            ]
        }
    }

    // MARK: - Content Tab

    @ViewBuilder
    private func contentTab(_ asset: Asset) -> some View {
        if loadingRevisionAssetID == asset.id.raw {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("正在读取当前版本内容…")
                    .font(.callout)
                    .foregroundStyle(palette.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(44)
        } else if let revision = selectedRevision {
            revisionContent(revision, asset: asset)
        } else {
            HubEmptyState(
                systemImage: "doc.text.magnifyingglass",
                title: asset.headRevisionId == nil ? "没有可读取的 Head" : "远端正文不可用",
                message: revisionUnavailableMessage(asset)
            ) {
                if asset.headRevisionId != nil {
                    HubAction(title: "重试读取", label: "重新读取当前版本", role: .secondary, systemImage: "arrow.clockwise") {
                        Task { await loadSelectedRevision(force: true) }
                    }
                }
            }
            if let failure = revisionFailures[asset.id.raw] {
                HubErrorBanner(failure: failure)
            }
        }
    }

    @ViewBuilder
    private func revisionContent(_ revision: Revision, asset: Asset) -> some View {
        switch revision.content {
        case let .skill(skill):
            skillPackageView(skill, revision: revision, asset: asset)

        case let .prompt(prompt):
            VStack(alignment: .leading, spacing: 14) {
                HubCodeSurface(
                    filename: "prompt.md",
                    subtitle: "Head \(shortRevisionID(revision.id.raw)) · 只读",
                    text: prompt.body,
                    accessibilityLabelText: "Prompt 正文"
                )

                HubSection(title: "模板变量", label: "Prompt 正文变量", systemImage: "curlybraces") {
                    if prompt.variables.isEmpty {
                        Text("此版本没有变量定义，可直接复制使用。")
                            .font(.callout)
                            .foregroundStyle(palette.secondaryText)
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(prompt.variables, id: \.name) { variable in
                                    HubBadge(
                                        title: "{{\(variable.name)}} · \(variable.required ? "必填" : "可选")",
                                        tone: variable.required ? .accent : .neutral,
                                        showsDot: false
                                    )
                                }
                            }
                        }
                        .accessibilityLabel("Prompt 正文变量")
                    }
                }

                infoCallout("使用 Prompt 时只做一次字面替换；变量值不会再次解析，正文也不会在 Agent Hub 中执行。")
            }

        case let .command(command):
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    HubMetricCard(
                        title: "调用名",
                        value: "/\(command.callName)",
                        systemImage: "command",
                        tint: palette.kindTint(.command)
                    )
                    HubMetricCard(
                        title: "参数数量",
                        value: "\(command.parameters.count)",
                        subtitle: command.argumentHint,
                        systemImage: "slider.horizontal.3",
                        tint: palette.info
                    )
                }

                HubCodeSurface(
                    filename: "\(command.callName).md",
                    subtitle: "Command 正文 · \(command.invocation)",
                    text: command.body,
                    accessibilityLabelText: "Command 正文"
                )
            }

        case let .rule(rule):
            VStack(alignment: .leading, spacing: 14) {
                HubSection(title: "触发与作用范围", label: "Rule 触发条件", systemImage: "checkmark.shield") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            HubBadge(title: "matchBase: \(rule.matchBase.raw)", tone: .info, showsDot: false)
                            HubBadge(title: "scope: \(rule.scope.raw)", tone: .neutral, showsDot: false)
                            ForEach(rule.triggerEvents, id: \.raw) { event in
                                HubBadge(title: event.raw, tone: .accent, showsDot: false)
                            }
                        }
                        if !rule.pathPatterns.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("路径匹配模式")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(palette.secondaryText)
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 6) {
                                        ForEach(rule.pathPatterns, id: \.self) { pattern in
                                            Text(pattern)
                                                .font(.system(size: 11.5, design: .monospaced))
                                                .foregroundStyle(palette.text)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 4)
                                                .background(palette.subtleSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                HubCodeSurface(
                    filename: "rule.md",
                    subtitle: "Rule 正文 · 只读",
                    text: rule.body,
                    accessibilityLabelText: "Rule 正文"
                )
            }

        case let .unknown(raw):
            HubEmptyState(title: "未知内容类型 \(raw)", message: "当前客户端没有该类型的内容解码与展示能力，未进行格式转换。")
        }

        if revision.kind.raw != asset.kind.raw {
            HubErrorBanner(failure: PresentedFailure(
                code: "KIND_MISMATCH",
                message: "资产类型与返回版本类型不一致；界面保留原始类型，不静默转换。",
                status: nil
            ))
        }
    }

    // MARK: - Dedicated Skill Package View

    private func skillPackageView(_ skill: SkillContent, revision: Revision, asset: Asset) -> some View {
        let totalBytes = skill.files.reduce(0) { $0 + $1.byteLength }
        let orderedFiles = skill.files.sorted { lhs, rhs in
            if lhs.relativePath == "SKILL.md" { return true }
            if rhs.relativePath == "SKILL.md" { return false }
            return lhs.relativePath < rhs.relativePath
        }
        let activeFile = orderedFiles.first(where: { $0.relativePath == selectedSkillFilePath })
            ?? orderedFiles.first(where: { $0.relativePath == "SKILL.md" || $0.relativePath.hasSuffix("/SKILL.md") })
            ?? orderedFiles.first

        return VStack(alignment: .leading, spacing: 14) {
            githubUpstreamBar(asset)

            // Skill overview strip
            HStack(spacing: 10) {
                HubMetricCard(
                    title: "技能包文件",
                    value: "\(skill.files.count)",
                    subtitle: formattedByteCount(totalBytes),
                    systemImage: "shippingbox.fill",
                    tint: palette.kindTint(.skill)
                )
                HubMetricCard(
                    title: "调用策略",
                    value: skillInvocationLabel(skill.requiredSemantics.invocation.raw),
                    subtitle: skill.requiredSemantics.invocation.raw,
                    systemImage: "bolt.horizontal.fill",
                    tint: palette.info
                )
                HubMetricCard(
                    title: "扩展能力",
                    value: skillCapabilitySummary(skill.requiredSemantics),
                    subtitle: skill.optionalExtensions.isEmpty ? "标准技能" : "\(skill.optionalExtensions.count) 项扩展",
                    systemImage: "sparkles",
                    tint: palette.success
                )
            }

            // Interactive File Explorer + Content Preview
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.kindTint(.skill))
                    Text("包内文件浏览器")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.text)
                    Spacer()
                    HubBadge(
                        title: "Head \(shortRevisionID(revision.id.raw))",
                        tone: revision.id.raw == asset.headRevisionId?.raw ? .success : .info
                    )
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(palette.subtleSurface.opacity(0.55))

                Divider().overlay(palette.separator)

                HStack(alignment: .top, spacing: 0) {
                    // File list sidebar
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(orderedFiles, id: \.relativePath) { file in
                            let isSelected = activeFile?.relativePath == file.relativePath
                            Button {
                                selectedSkillFilePath = file.relativePath
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: skillFileIcon(file))
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(
                                            file.relativePath == "SKILL.md"
                                                ? palette.kindTint(.skill)
                                                : (file.executable ? palette.success : palette.secondaryText)
                                        )
                                        .frame(width: 15)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(file.relativePath)
                                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular, design: .monospaced))
                                            .foregroundStyle(isSelected ? palette.text : palette.secondaryText)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        HStack(spacing: 5) {
                                            Text(formattedByteCount(file.byteLength))
                                                .font(.system(size: 10, design: .monospaced))
                                                .foregroundStyle(palette.tertiaryText)
                                            if file.executable {
                                                Text("可执行")
                                                    .font(.system(size: 9.5, weight: .semibold))
                                                    .foregroundStyle(palette.success)
                                            }
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 7)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    isSelected ? palette.selection : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                )
                                .overlay {
                                    if isSelected {
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .stroke(palette.accent.opacity(0.3), lineWidth: 1)
                                    }
                                }
                                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .padding(10)
                    .frame(width: 224, alignment: .topLeading)

                    Divider().overlay(palette.separator)

                    // File content preview pane
                    if let file = activeFile {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 8) {
                                Text(file.relativePath)
                                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(palette.text)
                                HubBadge(title: file.mediaType, tone: .neutral, showsDot: false)
                                if file.executable {
                                    HubBadge(title: "可执行脚本", tone: .success, systemImage: "terminal")
                                }
                                Spacer()
                                Text("SHA \(file.digest.raw.prefix(10))")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(palette.tertiaryText)
                            }

                            if let text = file.text {
                                HubCodeSurface(
                                    filename: file.relativePath,
                                    subtitle: formattedByteCount(file.byteLength),
                                    text: text,
                                    accessibilityLabelText: "\(file.relativePath) 正文"
                                )
                            } else {
                                HubEmptyState(
                                    systemImage: "doc.zipper",
                                    title: "非内联文本文件",
                                    message: "文件大小为 \(formattedByteCount(file.byteLength))（\(file.mediaType)），摘要 \(file.digest.raw.prefix(16))…。安装时将按完整校验包写入。"
                                )
                            }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
            }
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(palette.separator, lineWidth: 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func skillFileIcon(_ file: SkillFile) -> String {
        if file.relativePath == "SKILL.md" || file.relativePath.hasSuffix("/SKILL.md") {
            return "sparkles"
        }
        if file.executable { return "terminal" }
        if file.relativePath.hasSuffix(".md") { return "doc.richtext" }
        if file.relativePath.hasSuffix(".json") || file.relativePath.hasSuffix(".yaml") || file.relativePath.hasSuffix(".toml") {
            return "curlybraces"
        }
        return "doc.text"
    }

    private func skillInvocationLabel(_ raw: String) -> String {
        switch raw {
        case "modelAndUser": "自动与手动"
        case "userOnly": "仅手动触发"
        default: raw
        }
    }

    private func skillCapabilitySummary(_ semantics: RequiredSemantics) -> String {
        var enabled: [String] = []
        if semantics.toolAuthorization { enabled.append("工具授权") }
        if semantics.subAgent { enabled.append("子代理") }
        if semantics.dynamicPreprocess { enabled.append("预处理") }
        return enabled.isEmpty ? "基础技能" : enabled.joined(separator: " · ")
    }

    // MARK: - GitHub Upstream Auto-Sync Bar

    private func githubUpstreamBar(_ asset: Asset) -> some View {
        let linkedURL = GitHubSkillUpstreamSource.upstreamURL(for: asset)
        let isEditing = editingUpstreamAssetID == asset.id.raw
        let isSyncing = model.githubSync.syncingAssetIDs.contains(asset.id.raw)
        let state = model.githubSync.assetStates[asset.id.raw]

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(linkedURL != nil ? palette.accent : palette.secondaryText)
                    .frame(width: 26, height: 26)
                    .background(palette.subtleSurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(palette.separator, lineWidth: 1)
                    }

                if let linkedURL {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("GitHub 上游")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(palette.text)
                            Text(GitHubSkillUpstreamSource.shortDisplayLabel(for: linkedURL))
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(palette.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(linkedURL)
                        }
                        HStack(spacing: 6) {
                            Text(model.githubSync.enabled ? "客户端每 \(model.githubSync.intervalMinutes) 分钟自动拉取并同步" : "定时自动同步已关闭（可在设置中开启）")
                                .font(.system(size: 11))
                                .foregroundStyle(palette.tertiaryText)
                            if let state {
                                upstreamStatusPill(state)
                            }
                        }
                    }

                    Spacer(minLength: 8)

                    Button {
                        upstreamURLDraft = linkedURL
                        upstreamError = nil
                        editingUpstreamAssetID = isEditing ? nil : asset.id.raw
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 11.5))
                    }
                    .buttonStyle(HubToolbarButtonStyle())
                    .help("修改或解除 GitHub 上游链接")
                    .accessibilityLabel("修改 GitHub 上游链接")

                    HubAction(
                        title: isSyncing ? "同步中…" : "立即同步",
                        label: "从 GitHub 拉取最新内容并同步到服务端",
                        enabled: !isSyncing && model.session.authenticated,
                        role: .secondary,
                        systemImage: "arrow.triangle.2.circlepath"
                    ) {
                        Task { await model.githubSync.syncSkill(asset) }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("未关联 GitHub 上游")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.text)
                        Text("关联 GitHub 技能目录链接后，客户端可定时拉取更新并自动发布新版本到服务端。")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.secondaryText)
                    }
                    Spacer(minLength: 8)
                    HubAction(
                        title: isEditing ? "收起" : "关联 GitHub…",
                        label: "关联 GitHub 上游链接",
                        role: .secondary,
                        systemImage: "link"
                    ) {
                        upstreamURLDraft = ""
                        upstreamError = nil
                        editingUpstreamAssetID = isEditing ? nil : asset.id.raw
                    }
                }
            }

            if isEditing {
                HubDivider(opacity: 0.7)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        TextField("https://github.com/owner/repo/tree/main/skills/my-skill", text: $upstreamURLDraft)
                            .textFieldStyle(HubInputStyle())
                            .accessibilityLabel("GitHub 上游技能目录链接")

                        HubAction(
                            title: savingUpstream ? "保存中…" : "保存并同步",
                            label: "保存 GitHub 上游链接并立即检查同步",
                            enabled: !savingUpstream && !upstreamURLDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ) {
                            Task { await saveUpstreamLink(for: asset, clear: false) }
                        }

                        if linkedURL != nil {
                            HubAction(
                                title: "解除关联",
                                label: "解除 GitHub 上游关联",
                                enabled: !savingUpstream,
                                role: .destructive
                            ) {
                                Task { await saveUpstreamLink(for: asset, clear: true) }
                            }
                        }

                        Button("取消") {
                            editingUpstreamAssetID = nil
                            upstreamError = nil
                        }
                        .disabled(savingUpstream)
                    }

                    if let upstreamError {
                        Text(upstreamError)
                            .font(.caption)
                            .foregroundStyle(palette.error)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(palette.separator, lineWidth: 1)
        }
    }

    @ViewBuilder
    private func upstreamStatusPill(_ state: GitHubSkillSyncAssetState) -> some View {
        switch state {
        case .syncing:
            HubBadge(title: "正在拉取…", tone: .info)
        case .upToDate:
            HubBadge(title: "已是最新", tone: .success)
        case let .updated(revisionID, _):
            HubBadge(title: "已同步 v \(shortRevisionID(revisionID))", tone: .success, systemImage: "checkmark.circle.fill")
        case let .conflict(message):
            HubBadge(title: message, tone: .warning)
        case let .failed(message):
            HubBadge(title: message, tone: .error)
        }
    }

    private func saveUpstreamLink(for asset: Asset, clear: Bool) async {
        savingUpstream = true
        upstreamError = nil
        defer { savingUpstream = false }
        do {
            let updated = try await model.githubSync.setUpstreamGitHubURL(clear ? nil : upstreamURLDraft, for: asset)
            editingUpstreamAssetID = nil
            await model.browser.refresh()
            if !clear {
                await model.githubSync.syncSkill(updated)
            }
        } catch {
            upstreamError = SkillPackageEditing.intakeMessage(error)
        }
    }

    // MARK: - Variables / Semantics Tab

    @ViewBuilder
    private func variablesTab(_ asset: Asset) -> some View {
        if let revision = selectedRevision {
            switch revision.content {
            case let .prompt(prompt):
                HubSection(title: "Prompt 变量定义", label: "当前版本 Prompt 变量", systemImage: "curlybraces") {
                    if prompt.variables.isEmpty {
                        Text("此版本没有变量定义。")
                            .font(.callout)
                            .foregroundStyle(palette.secondaryText)
                    } else {
                        VStack(spacing: 8) {
                            ForEach(prompt.variables, id: \.name) { variable in
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack {
                                        Text("{{\(variable.name)}}")
                                            .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                                        Spacer()
                                        HubBadge(title: variable.required ? "必填" : "可选", tone: variable.required ? .accent : .neutral)
                                    }
                                    Text(variable.description ?? "没有变量说明")
                                        .font(.callout)
                                        .foregroundStyle(palette.secondaryText)
                                }
                                .padding(11)
                                .background(palette.subtleSurface.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                }
            case let .command(command):
                HubSection(title: "Command 参数定义", label: "Command 参数定义", systemImage: "slider.horizontal.3") {
                    if command.parameters.isEmpty {
                        Text("此 Command 没有参数定义。")
                            .font(.callout)
                            .foregroundStyle(palette.secondaryText)
                    } else {
                        VStack(spacing: 8) {
                            ForEach(command.parameters, id: \.name) { parameter in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(parameter.name)
                                            .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                                        HubBadge(title: parameter.valueType, tone: .info, showsDot: false)
                                        Spacer()
                                        HubBadge(title: parameter.required ? "必填" : "可选", tone: parameter.required ? .accent : .neutral)
                                    }
                                    if let desc = parameter.description, !desc.isEmpty {
                                        Text(desc)
                                            .font(.callout)
                                            .foregroundStyle(palette.secondaryText)
                                    }
                                }
                                .padding(11)
                                .background(palette.subtleSurface.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                        }
                    }
                }
            case let .skill(skill):
                VStack(alignment: .leading, spacing: 14) {
                    HubSection(title: "必需语义 (Required Semantics)", label: "Skill 语义定义", systemImage: "cpu") {
                        VStack(spacing: 10) {
                            semanticRow("调用方式 (invocation)", skill.requiredSemantics.invocation.raw, active: true)
                            semanticRow("工具授权 (toolAuthorization)", skill.requiredSemantics.toolAuthorization ? "需要" : "不需要", active: skill.requiredSemantics.toolAuthorization)
                            semanticRow("子代理 (subAgent)", skill.requiredSemantics.subAgent ? "需要" : "不需要", active: skill.requiredSemantics.subAgent)
                            semanticRow("动态预处理 (dynamicPreprocess)", skill.requiredSemantics.dynamicPreprocess ? "需要" : "不需要", active: skill.requiredSemantics.dynamicPreprocess)
                        }
                    }

                    HubSection(title: "可选扩展 (Optional Extensions)", label: "Skill 可选扩展", systemImage: "puzzlepiece.extension") {
                        if skill.optionalExtensions.isEmpty {
                            Text("此技能包未声明额外扩展字段。")
                                .font(.callout)
                                .foregroundStyle(palette.secondaryText)
                        } else {
                            VStack(spacing: 8) {
                                ForEach(skill.optionalExtensions, id: \.key) { ext in
                                    HStack(alignment: .top) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(ext.key)
                                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                            if let val = ext.value {
                                                Text(val)
                                                    .font(.caption.monospaced())
                                                    .foregroundStyle(palette.secondaryText)
                                            }
                                        }
                                        Spacer()
                                        if ext.unresolved {
                                            HubBadge(title: "未解析", tone: .warning)
                                        }
                                    }
                                    .padding(10)
                                    .background(palette.subtleSurface.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                            }
                        }
                    }
                }
            case let .rule(rule):
                HubSection(title: "Rule 触发条件", label: "Rule 条件定义", systemImage: "checkmark.shield") {
                    detailText("pathPatterns", rule.pathPatterns.joined(separator: "\n"))
                    detailText("matchBase", rule.matchBase.raw)
                    detailText("triggerEvents", rule.triggerEvents.map(\.raw).joined(separator: ", "))
                    detailText("scope", rule.scope.raw)
                }
            case .unknown:
                HubEmptyState(title: "变量与条件不可用", message: "未知内容类型没有已解码的变量或条件模型。")
            }
        } else {
            HubEmptyState(title: "变量与条件未读取", message: revisionUnavailableMessage(asset))
        }
    }

    private func semanticRow(_ title: String, _ value: String, active: Bool) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12.5))
                .foregroundStyle(palette.secondaryText)
            Spacer()
            HubBadge(title: value, tone: active ? .accent : .neutral, showsDot: false)
        }
    }

    // MARK: - Bindings / Installations Tab

    private func bindingsTab(_ asset: Asset) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if case .known(.skill) = asset.kind {
                let records = model.installations.records.filter { $0.assetID == asset.id.raw }
                HStack(spacing: 14) {
                    HubKindIcon(kind: .skill, size: 38)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("安装到此 Mac 的 Agent")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.text)
                        Text("可同时选择多个 Agent，以及全局或项目范围。下载校验后写入各自的技能目录。")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                    }
                    Spacer()
                    HubAction(
                        title: "安装到 Agent…",
                        label: "打开安装向导",
                        enabled: asset.headRevisionId != nil && !model.installations.isUserOperationInProgress,
                        systemImage: "arrow.down.to.line"
                    ) {
                        installationRequest = asset
                    }
                }
                .padding(16)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(palette.separator, lineWidth: 1)
                }

                if records.isEmpty {
                    HubEmptyState(
                        systemImage: "internaldrive",
                        title: "尚未安装到此 Mac",
                        message: "点击上方「安装到 Agent…」，可同时选择多个 Agent，并指定全局或项目范围。"
                    )
                } else {
                    HStack {
                        Text("此 Mac 的安装记录 (\(records.count))")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.text)
                        Spacer()
                        Button("在「已安装」中管理 →") { shell.destination = .localAssets }
                            .buttonStyle(.plain)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.accent)
                    }
                    ForEach(records) { record in
                        ManagedInstallationRow(record: record, installations: model.installations)
                    }
                }
            } else if case .known(.prompt) = asset.kind {
                HubEmptyState(
                    systemImage: "doc.on.doc",
                    title: "Prompt 模板按需使用",
                    message: "Prompt 不需要落盘安装。点击右上角「使用 Prompt」填写变量并一键复制正文。"
                ) {
                    HubAction(title: "使用 Prompt", label: "填写变量并复制 Prompt", systemImage: "doc.on.doc") {
                        promptUseRequest = PromptUseRequest(asset: asset, revision: selectedRevision)
                    }
                }
            } else {
                HubEmptyState(
                    systemImage: "shield.lefthalf.filled",
                    title: "原生安装尚未开放",
                    message: "当前类型仅在云端资产库中管理内容与不可变版本，不会生成替代类型文件。"
                )
            }
        }
    }

    // MARK: - Compatibility Tab

    private func compatibilityTab(_ asset: Asset) -> some View {
        HubSection(title: "目标能力与边界", label: "资产目标兼容性", systemImage: "checkmark.shield") {
            HStack(spacing: 8) {
                HubBadge(title: "实机运行验证未接入", tone: .neutral)
                Text("下列仅说明当前界面已有的真实操作或明确限制。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
            Divider().overlay(palette.separator)
            VStack(spacing: 10) {
                if case .known(.prompt) = asset.kind {
                    capabilityRow("Agent Hub 剪贴板", "可用", "填写必填变量后，通过 PromptDraftModel 字面替换并复制；不会安装。", tone: .success)
                    capabilityRow("其他 Agent 原生入口", "未接入", "没有等价入口或兼容性证据时不推断能力。", tone: .neutral)
                } else {
                    capabilityRow("正文 / 包读取", selectedRevision == nil ? "未读取" : "只读", "仅展示已解码的真实 revision content。", tone: selectedRevision == nil ? .warning : .info)
                    capabilityRow("类型专属创建与编辑", "支持", "保留完整内容模型，不跨类型转换。", tone: .info)
                    if case .known(.skill) = asset.kind {
                        capabilityRow("安装到 Agent", "可安装", "可选择一个或多个 Agent，以及全局或项目范围。共用同一目录的 Agent 只写入一次。", tone: .success)
                        capabilityRow("Agent 运行结果", "未知", "文件安装成功不表示 Agent 已在某次会话中加载或执行。", tone: .neutral)
                    } else {
                        capabilityRow("原生安装", "尚未开放", "当前类型只在资产库中管理，不生成替代类型文件。", tone: .neutral)
                    }
                }
            }
        }
    }

    private func capabilityRow(_ title: String, _ status: String, _ detail: String, tone: HubBadgeTone) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.text)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
            Spacer()
            HubBadge(title: status, tone: tone)
        }
        .padding(10)
        .background(palette.subtleSurface.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func infoCallout(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(palette.info)
                .accessibilityHidden(true)
            Text(text)
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.infoSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(palette.info.opacity(0.22), lineWidth: 1)
        }
    }

    private func detailText(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.monospaced()).foregroundStyle(palette.secondaryText)
            Text(value.isEmpty ? "无" : value)
                .font(.callout)
                .foregroundStyle(palette.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Helpers

    private var selectedAsset: Asset? {
        guard let selectedID = model.browser.selectedID else { return nil }
        return model.browser.assets.first(where: { $0.id.raw == selectedID })
    }

    private var selectedRevision: Revision? {
        guard let asset = selectedAsset, let headID = asset.headRevisionId?.raw else { return nil }
        if let editorHead = model.editor.headRevision,
           model.editor.assetID == asset.id.raw,
           editorHead.id.raw == headID {
            return editorHead
        }
        if let localHead = model.revisions.revisions.first(where: {
            $0.assetId.raw == asset.id.raw && $0.id.raw == headID
        }) {
            return localHead
        }
        return revisionCache[headID]
    }

    private func shortRevisionID(_ raw: String) -> String {
        String(raw.prefix(8))
    }

    private var revisionTaskID: String {
        guard let asset = selectedAsset else { return "none" }
        return "\(asset.id.raw)-\(asset.headRevisionId?.raw ?? "no-head")"
    }

    private func revisionUnavailableMessage(_ asset: Asset) -> String {
        if asset.headRevisionId == nil {
            return "资产只有元数据且没有 headRevisionId，不能展示或复制正文。"
        }
        if revisionFailures[asset.id.raw] != nil {
            return "当前版本读取失败。不会以 PromptDraftModel 的本地草稿冒充远端正文。"
        }
        if model.editor.failure != nil {
            return "当前版本读取失败。不会以本地草稿或较旧版本冒充远端 Head。"
        }
        return "尚未取得当前 Head 的 revision content。可重试读取；绑定列表与正文读取是不同能力。"
    }

    private func loadSelectedRevision(force: Bool = false) async {
        guard let asset = selectedAsset else { return }
        guard let headID = asset.headRevisionId?.raw else { return }
        if !force {
            let hasLocalHead = model.revisions.revisions.contains {
                $0.assetId.raw == asset.id.raw && $0.id.raw == headID
            }
            if hasLocalHead || revisionCache[headID] != nil { return }
        }
        loadingRevisionAssetID = asset.id.raw
        revisionFailures[asset.id.raw] = nil
        defer {
            if loadingRevisionAssetID == asset.id.raw {
                loadingRevisionAssetID = nil
            }
        }

        guard let api = model.session.api else { return }
        do {
            let revision = try await api.revision(assetId: asset.id.raw, revisionId: headID)
            try Task.checkCancellation()
            guard selectedAsset?.id == asset.id, selectedAsset?.headRevisionId?.raw == headID,
                  revision.assetId == asset.id, revision.id.raw == headID else { return }
            revisionCache[revision.id.raw] = revision
            model.revisions.record(revision)
        } catch {
            guard !Task.isCancelled else { return }
            revisionFailures[asset.id.raw] = HubFailureMap.presentRead(error)
        }
    }

    private func applyFocus(_ target: HubFocusTarget?) {
        switch target {
        case .binding:
            detailTab = .bindings
            focus = nil
        default:
            break
        }
    }
}

private enum AssetDetailTab: Hashable {
    case content
    case variables
    case bindings
    case compatibility
}

private struct PromptUseRequest: Identifiable {
    let asset: Asset
    let revision: Revision?

    var id: String { asset.id.raw }
}

/// A real Prompt variable-fill and clipboard workflow. It never copies an unread remote body.
private struct PromptUseSheet: View {
    @Environment(\.hubPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: HubFieldFocus?
    @State private var prepared = false
    @State private var attemptedCopy = false

    let model: AppModel
    let asset: Asset
    let revision: Revision?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                HubKindIcon(kind: .prompt, size: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text("使用 Prompt")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(palette.text)
                        .accessibilityAddTraits(.isHeader)
                    Text("\(asset.title) · \(asset.slug)")
                        .font(.caption.monospaced())
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer()
                HubAction(title: "关闭", label: "关闭 Prompt 使用窗口", role: .secondary) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(18)
            .background(palette.surface)
            Divider().overlay(palette.separator)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let prompt = promptContent {
                        HubCodeSurface(
                            filename: "prompt.md",
                            subtitle: "Revision \(revision.map { String($0.id.raw.prefix(8)) } ?? "未知") · 只读",
                            text: prompt.body,
                            accessibilityLabelText: "Prompt 原始正文"
                        )

                        HubSection(title: "填写变量", label: "填写 Prompt 变量", systemImage: "curlybraces") {
                            if model.prompt.variables.isEmpty {
                                Text("此 Prompt 没有变量，可直接复制。")
                                    .foregroundStyle(palette.secondaryText)
                            } else {
                                ForEach(model.prompt.variables) { variable in
                                    HubField(
                                        title: variable.required ? "\(variable.name)（必填）" : variable.name,
                                        text: valueBinding(variable.name),
                                        focus: $focus,
                                        target: .variable(variable.name)
                                    )
                                    if let detail = variable.detail {
                                        Text(detail)
                                            .font(.caption)
                                            .foregroundStyle(palette.secondaryText)
                                    }
                                }
                            }
                        }

                        HubCodeSurface(
                            filename: "渲染预览",
                            subtitle: "字面替换，不执行",
                            text: model.prompt.render().text,
                            accessibilityLabelText: "填写后的 Prompt 正文预览"
                        )
                    } else {
                        HubEmptyState(
                            systemImage: "doc.text.magnifyingglass",
                            title: "正文未接入，不能复制",
                            message: "当前没有此资产的可读取 revision content。界面没有把新建草稿的默认正文当成远端 Prompt，也不会复制空内容或编造变量。"
                        )
                    }

                    if attemptedCopy, let failure = model.prompt.failure {
                        HubErrorBanner(failure: failure)
                    }
                    if attemptedCopy, !model.prompt.copyBlocked.isEmpty {
                        Text("未复制。缺少必填变量：\(model.prompt.copyBlocked.joined(separator: ", "))")
                            .foregroundStyle(palette.error)
                            .accessibilityLabel("未复制，缺少必填变量 \(model.prompt.copyBlocked.joined(separator: "，"))")
                    } else if attemptedCopy, model.prompt.copyText != nil {
                        Label("已复制到剪贴板。这不是安装。", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(palette.success)
                            .accessibilityLabel("已复制到剪贴板，不是安装")
                    }

                    HStack {
                        Spacer()
                        HubAction(
                            title: "复制正文",
                            label: "复制填写后的 Prompt 正文",
                            enabled: promptContent != nil && prepared,
                            systemImage: "doc.on.doc"
                        ) {
                            attemptedCopy = true
                            model.prompt.requestCopy()
                            pasteCopiedText(model.prompt.copyText)
                        }
                    }
                }
                .padding(18)
            }
            .background(palette.background)
        }
        .frame(minWidth: 620, idealWidth: 720, minHeight: 580, idealHeight: 680)
        .background(palette.background)
        .task {
            prepareDraft()
        }
        .onChange(of: model.focusToken) { _, _ in
            if model.focus == .variableValue, let name = model.prompt.variables.first?.name {
                focus = .variable(name)
            }
        }
    }

    private var promptContent: PromptContent? {
        guard let revision, case let .prompt(content) = revision.content else { return nil }
        return content
    }

    private func prepareDraft() {
        guard !prepared, let content = promptContent else { return }
        let previousValues = Dictionary(uniqueKeysWithValues: model.prompt.variables.map { ($0.name, $0.value) })
        model.prompt.applyTitle(asset.title)
        model.prompt.slug = asset.slug
        model.prompt.slugTouched = true
        model.prompt.summary = content.description ?? asset.description ?? ""
        model.prompt.body = content.body
        model.prompt.variables = content.variables.map {
            VariableDraft(
                name: $0.name,
                value: previousValues[$0.name] ?? "",
                required: $0.required,
                detail: $0.description
            )
        }
        attemptedCopy = false
        prepared = true
    }

    private func valueBinding(_ name: String) -> SwiftUI.Binding<String> {
        SwiftUI.Binding(
            get: { model.prompt.variables.first(where: { $0.name == name })?.value ?? "" },
            set: { model.prompt.updateValue(name: name, value: $0) }
        )
    }
}

/// Account checkout path for one Skill. Copy uses this file, not an Agent install path.
private struct SkillCheckoutBar: View {
    @Environment(\.hubPalette) private var palette
    @State private var copied = false
    var model: AppModel
    var asset: Asset

    var body: some View {
        let accountID = model.session.accountID
        let predicted = accountID.flatMap { model.skillCheckouts.displayedMarkdownURL(accountID: $0, assetID: asset.id.raw, slug: asset.slug) }
        let owned = accountID.flatMap {
            model.skillCheckouts.ownedMarkdownURL(accountID: $0, assetID: asset.id.raw, slug: asset.slug)
        }
        let checkoutRevision = accountID.flatMap { model.skillCheckouts.checkoutRevision(accountID: $0, assetID: asset.id.raw) }
        let message = model.skillCheckouts.messages[asset.id.raw]
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "folder")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.tertiaryText)
                if asset.headRevisionId == nil {
                    Text("尚无版本，没有本地 SKILL.md")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.secondaryText)
                } else if let predicted = owned ?? predicted {
                    Text(abbreviatedHomePath(predicted.path))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(predicted.path)
                    Spacer(minLength: 8)
                    Button {
                        pasteCopiedText(predicted.path)
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            copied = false
                        }
                    } label: {
                        Label(copied ? "已复制" : "复制 SKILL.md", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(copied ? palette.success : palette.secondaryText)
                    }
                    .buttonStyle(.plain)
                    .disabled(owned == nil)
                    .help(owned == nil ? "本地 SKILL.md 还没写好" : predicted.path)
                    .accessibilityLabel("复制 \(asset.title) 的 SKILL.md 路径")
                }
            }
            Text("这是账户检出，跟随云端 Head。安装到 Agent 的 SKILL.md 在已安装卡片上另给复制。")
                .font(.system(size: 11))
                .foregroundStyle(palette.tertiaryText)
            if let head = asset.headRevisionId?.raw, let checkoutRevision, checkoutRevision != head {
                Text("本地文件正在更新到当前版本。")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.warning)
            }
            if let message, owned == nil || asset.headRevisionId == nil {
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.warning)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.field)
        .task(id: asset.headRevisionId?.raw ?? "") {
            await model.skillCheckouts.materializeHead(of: asset)
        }
    }
}
