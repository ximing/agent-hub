import AgentHubContract
import AgentHubCore
import AgentHubUI
import AppKit
import SwiftUI

struct ExternalSourceView: View {
    @Environment(\.hubPalette) private var palette
    @Environment(\.hubTitlebarLeadingInset) private var titlebarLeadingInset
    let app: AppModel
    let plugin: PluginRegistration
    let referenceAsset: Asset?
    let showsSidebar: Bool
    let onToggleSidebar: (() -> Void)?

    @State private var browser: ExternalSourceBrowserModel
    @State private var queryInput = ""
    @State private var textFilterDrafts: [String: String] = [:]
    @State private var presentsInstall = false
    @State private var hoveredItemID: String?

    init(
        app: AppModel,
        plugin: PluginRegistration,
        referenceAsset: Asset? = nil,
        showsSidebar: Bool = true,
        onToggleSidebar: (() -> Void)? = nil
    ) {
        self.app = app
        self.plugin = plugin
        self.referenceAsset = referenceAsset
        self.showsSidebar = showsSidebar
        self.onToggleSidebar = onToggleSidebar
        let model = ExternalSourceBrowserModel(
            manifest: plugin.manifest,
            services: .init(pluginID: plugin.id, provider: app.plugins.services.provider),
            activityChange: { id, activity in
                app.updateExternalSourceActivity(id: id, activity: activity)
            }
        )
        _browser = State(initialValue: model)
        var initialTextFilters: [String: String] = [:]
        for filter in plugin.manifest.filters where filter.type == "text" {
            initialTextFilters[filter.key] = filter.defaultValue?.stringValue ?? ""
        }
        _textFilterDrafts = State(initialValue: initialTextFilters)
    }

    private var leadingInsetForTrafficLights: CGFloat {
        max(14, titlebarLeadingInset + 8)
    }

    var body: some View {
        Group {
            if referenceAsset == nil {
                HSplitView {
                    listColumn
                        .frame(minWidth: 296, idealWidth: 326, maxWidth: 420)
                        .modifier(HubIntegratedTitlebarTopEdge())
                    detailColumn
                        .frame(minWidth: 440, maxWidth: .infinity)
                        .layoutPriority(1)
                        .modifier(HubIntegratedTitlebarTopEdge())
                }
                .modifier(HubIntegratedTitlebarTopEdge())
            } else {
                detailColumn
                    .frame(minWidth: 680, minHeight: 540)
                    .modifier(HubIntegratedTitlebarTopEdge())
            }
        }
        .background(palette.background)
        .task(id: browser.preview?.digest) {
            guard let preview = browser.preview else { return }
            app.externalInstallations.rememberImportedCheckout(preview: preview, pluginID: plugin.id)
        }
        .task {
            if let reference = referenceAsset?.externalReference {
                await browser.select(.init(
                    externalId: reference.externalId,
                    slug: referenceAsset!.slug,
                    name: reference.externalName,
                    title: referenceAsset!.title,
                    tags: referenceAsset!.tags,
                    locatorHints: reference.locatorHints
                ))
            } else if browser.page == 0 {
                await browser.goToPage(1)
            }
        }
        .onDisappear { browser.close() }
        .sheet(isPresented: $presentsInstall) {
            if let preview = browser.preview {
                ExternalSkillInstallationSheet(
                    app: app,
                    plugin: plugin,
                    preview: preview,
                    hubAssetID: referenceAsset?.id.raw
                )
            }
        }
    }

    // MARK: - Left Context Column (Search + Compact Filters + List + Pagination)

    private var listColumn: some View {
        VStack(spacing: 0) {
            // Integrated 48pt top bar aligned pixel-for-pixel with Sidebar & Detail header
            HStack(spacing: 8) {
                if !showsSidebar, let onToggleSidebar {
                    Button(action: onToggleSidebar) {
                        Image(systemName: "sidebar.left")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .buttonStyle(HubToolbarButtonStyle())
                    .help("显示侧边栏")
                }
                HStack(spacing: 7) {
                    Image(systemName: plugin.manifest.icon ?? "shippingbox")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.accent)
                    Text(plugin.manifest.displayName)
                        .font(.system(size: 14.5, weight: .bold))
                        .foregroundStyle(palette.text)
                        .lineLimit(1)
                    if browser.total > 0 {
                        Text("\(browser.total)")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(palette.secondaryText)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 1.5)
                            .background(palette.subtleSurface, in: Capsule())
                    }
                }
                Spacer(minLength: 4)
                if browser.isSearching {
                    ProgressView()
                        .controlSize(.small)
                    Button {
                        browser.cancelSearch()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(HubToolbarButtonStyle())
                    .help("取消搜索")
                } else {
                    Button {
                        triggerSearch(page: max(1, browser.page))
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .buttonStyle(HubToolbarButtonStyle())
                    .help("刷新列表")
                }
            }
            .padding(.leading, showsSidebar ? 14 : leadingInsetForTrafficLights)
            .padding(.trailing, 12)
            .frame(height: HubLayout.topBarHeight)
            .background {
                ZStack {
                    palette.surface
                    HubWindowDragArea()
                }
            }

            HubDivider()

            // Compact Search + Inline Filter Strip inside left column
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.tertiaryText)
                    TextField("搜索 Skill 名称或关键词…", text: $queryInput)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .onSubmit { triggerSearch(page: 1) }
                    if !queryInput.isEmpty {
                        Button {
                            queryInput = ""
                            triggerSearch(page: 1)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.tertiaryText)
                        }
                        .buttonStyle(.plain)
                        .help("清空关键词")
                    }
                    Button {
                        triggerSearch(page: 1)
                    } label: {
                        Image(systemName: "return")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.secondaryText)
                    }
                    .buttonStyle(.plain)
                    .help("搜索 (Return)")
                }
                .padding(.horizontal, 9)
                .frame(height: 30)
                .background(palette.field, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(palette.separator, lineWidth: 1)
                }

                if !plugin.manifest.filters.isEmpty {
                    compactFilterStrip
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(palette.surface.opacity(0.65))

            HubDivider()

            // Error banner inside left pane if search fails
            if let failure = browser.failure, browser.preview == nil, !browser.isFetching {
                HubErrorBanner(failure: failure)
                    .padding(10)
                HubDivider()
            }

            // Results list
            ZStack {
                if browser.isSearching && browser.items.isEmpty {
                    VStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.regular)
                        Text("正在搜索 \(plugin.manifest.displayName)…")
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.secondaryText)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if browser.items.isEmpty {
                    ContentUnavailableView(
                        "未找到匹配的 Skill",
                        systemImage: "magnifyingglass",
                        description: Text("尝试调整关键词或筛选条件后按回车搜索。")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(browser.items) { item in
                                skillListRow(item)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 8)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.background)

            if browser.page > 0 {
                HubDivider()
                paginationBar
            }
        }
        .background(palette.background)
    }

    private var compactFilterStrip: some View {
        let booleanFilters = plugin.manifest.filters.filter { $0.type == "boolean" }
        let textFilters = plugin.manifest.filters.filter { $0.type == "text" }
        let enumFilters = plugin.manifest.filters.filter { $0.type == "enum" }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ForEach(booleanFilters, id: \.key) { filter in
                    let active = browser.filters[filter.key] == .bool(true)
                    HubFilterChip(
                        title: filter.label,
                        isSelected: active,
                        systemImage: active ? "checkmark.seal.fill" : "checkmark.seal"
                    ) {
                        browser.filters[filter.key] = .bool(!active)
                        triggerSearch(page: 1)
                    }
                }
                ForEach(textFilters, id: \.key) { filter in
                    HStack(spacing: 5) {
                        Image(systemName: "tag")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(palette.tertiaryText)
                        TextField(filter.label, text: textFilterBinding(filter.key))
                            .textFieldStyle(.plain)
                            .font(.system(size: 11.5))
                            .onSubmit { triggerSearch(page: 1) }
                        if !(textFilterDrafts[filter.key] ?? "").isEmpty {
                            Button {
                                textFilterDrafts[filter.key] = ""
                                browser.filters[filter.key] = nil
                                triggerSearch(page: 1)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(palette.tertiaryText)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .frame(maxWidth: .infinity)
                    .background(palette.field, in: Capsule())
                    .overlay {
                        Capsule().stroke(palette.separator.opacity(0.9), lineWidth: 1)
                    }
                }
            }
            if !enumFilters.isEmpty {
                HStack(spacing: 6) {
                    ForEach(enumFilters, id: \.key) { filter in
                        Picker(filter.label, selection: enumFilterBinding(filter.key)) {
                            Text("\(filter.label)：全部").tag("")
                            ForEach(filter.options ?? [], id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private func skillListRow(_ item: ExternalSkillSummary) -> some View {
        let isSelected = browser.selectedSummary?.id == item.id || browser.preview?.summary.id == item.id
        let isHovered = hoveredItemID == item.id
        let checkout = checkoutPath(externalID: item.externalId, slug: item.slug)
        return HStack(alignment: .center, spacing: 4) {
            Button {
                Task { await browser.select(item) }
            } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .center, spacing: 5) {
                    Text(item.title)
                        .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(palette.text)
                        .lineLimit(1)
                    if item.verified == true {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.accent)
                            .help("已认证")
                    }
                    Spacer(minLength: 4)
                    if let visibility = item.visibility, !visibility.isEmpty {
                        Text(visibility == "public" ? "公开" : "私有")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(palette.tertiaryText)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(palette.subtleSurface, in: Capsule())
                    }
                }

                if let desc = item.description, !desc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(desc)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(item.name)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(palette.tertiaryText)
                        .lineLimit(1)
                }

                HStack(spacing: 6) {
                    if let author = item.author, !author.isEmpty {
                        Label(author, systemImage: "person")
                            .font(.system(size: 10.5))
                            .foregroundStyle(palette.tertiaryText)
                            .lineLimit(1)
                    }
                    if let tags = item.tags, !tags.isEmpty {
                        ForEach(tags.prefix(2), id: \.self) { tag in
                            Text(tag)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(palette.secondaryText)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1)
                                .background(palette.subtleSurface, in: Capsule())
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isSelected
                            ? palette.selection
                            : (isHovered ? palette.subtleSurface.opacity(0.65) : Color.clear)
                    )
            )
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(palette.accent.opacity(0.35), lineWidth: 1)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
            .buttonStyle(.plain)
            .onHover { hovering in
                if hovering { hoveredItemID = item.id }
                else if hoveredItemID == item.id { hoveredItemID = nil }
            }
            if let checkout {
                Button {
                    pasteCopiedText(checkout.path)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11))
                        .foregroundStyle(checkout.ready ? palette.secondaryText : palette.tertiaryText)
                }
                .buttonStyle(.plain)
                .disabled(!checkout.ready)
                .help(checkout.ready ? "复制 SKILL.md 绝对路径" : "本地 SKILL.md 还没写好")
                .accessibilityLabel("复制 \(item.title) 的 SKILL.md 路径")
            }
        }
    }

    private func checkoutPath(externalID: String, slug: String?) -> ExternalCheckoutPath? {
        _ = app.externalInstallations.checkoutRevision
        let previewSlug = browser.preview?.summary.externalId == externalID ? browser.preview?.parsedFrontmatter.name : nil
        return app.externalInstallations.externalCheckoutPath(pluginID: plugin.id, externalID: externalID, slug: previewSlug ?? slug)
    }

    private var paginationBar: some View {
        HStack(spacing: 8) {
            Text("共 \(browser.total) 条 · 第 \(browser.page)/\(browser.totalPages) 页")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
            Spacer(minLength: 4)
            HStack(spacing: 4) {
                Button {
                    Task { await browser.previousPage() }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10, weight: .semibold))
                        Text("上一页")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                }
                .buttonStyle(HubToolbarButtonStyle())
                .disabled(!browser.hasPreviousPage || browser.isSearching)

                Button {
                    Task { await browser.nextPage() }
                } label: {
                    HStack(spacing: 3) {
                        Text("下一页")
                            .font(.system(size: 11.5, weight: .medium))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                }
                .buttonStyle(HubToolbarButtonStyle())
                .disabled(!browser.hasNextPage || browser.isSearching)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(palette.surface.opacity(0.75))
    }

    // MARK: - Right Detail & Preview Column

    private var detailColumn: some View {
        VStack(spacing: 0) {
            // Integrated 48pt Detail Top Bar with sticky Install CTA
            HStack(spacing: 10) {
                if let preview = browser.preview {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(preview.summary.title)
                                .font(.system(size: 14.5, weight: .bold))
                                .foregroundStyle(palette.text)
                                .lineLimit(1)
                            if preview.summary.verified == true {
                                Image(systemName: "checkmark.seal.fill")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.accent)
                            }
                        }
                        Text(preview.summary.name)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(palette.tertiaryText)
                            .lineLimit(1)
                    }
                } else {
                    Text(referenceAsset?.title ?? "技能预览")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(palette.secondaryText)
                }

                Spacer(minLength: 8)

                HubBadge(
                    title: plugin.manifest.contentPolicy == "metadataOnly" ? "仅同步元数据 · 内容不上传" : "本机插件来源",
                    tone: plugin.manifest.contentPolicy == "metadataOnly" ? .success : .info,
                    systemImage: plugin.manifest.contentPolicy == "metadataOnly" ? "lock.shield" : "shippingbox",
                    showsDot: false
                )

                if let preview = browser.preview {
                    Button {
                        presentsInstall = true
                    } label: {
                        Label("安装到此 Mac…", systemImage: "arrow.down.circle.fill")
                            .labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(HubActionButtonStyle(role: .primary))
                    .disabled(!preview.canInstall || app.externalInstallations.isBusy)
                }
            }
            .padding(.horizontal, 16)
            .frame(height: HubLayout.topBarHeight)
            .background {
                ZStack {
                    palette.surface
                    HubWindowDragArea()
                }
            }

            HubDivider()

            checkoutPathBar

            // Detail body — non-jumping fetching state inside right pane only
            if browser.isFetching {
                VStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.regular)
                    Text("正在从本机插件获取并校验 Skill…")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                    Text("拉取到隔离临时目录进行校验，不会修改你的 Agent 目录。")
                        .font(.caption)
                        .foregroundStyle(palette.tertiaryText)
                    Button("取消获取") { browser.cancelFetch() }
                        .buttonStyle(HubActionButtonStyle(role: .secondary))
                        .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.background)
            } else if let preview = browser.preview {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let failure = browser.failure {
                            HubErrorBanner(failure: failure)
                        }
                        previewMetadataBanner(preview)
                        ExternalSkillPackagePreviewSection(
                            package: preview.externalPackage,
                            frontmatter: preview.parsedFrontmatter
                        )
                    }
                    .padding(18)
                }
                .background(palette.background)
            } else {
                VStack(spacing: 12) {
                    if let failure = browser.failure {
                        HubErrorBanner(failure: failure)
                            .padding(.horizontal, 24)
                    }
                    ContentUnavailableView(
                        "选择一个 Skill 查看详情",
                        systemImage: "doc.text.magnifyingglass",
                        description: Text("点击左侧列表中的技能，插件会将其获取到本机临时目录供只读预览；关闭预览时自动清理。")
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.background)
            }
        }
        .background(palette.background)
    }

    @ViewBuilder private var checkoutPathBar: some View {
        let summary = browser.selectedSummary ?? browser.preview?.summary
        let slug = browser.preview?.parsedFrontmatter.name ?? summary?.slug ?? referenceAsset?.slug
        if let summary, let checkout = checkoutPath(externalID: summary.externalId, slug: slug) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: "folder")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.tertiaryText)
                    Text(abbreviatedHomePath(checkout.path))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(checkout.path)
                    Spacer(minLength: 8)
                    Button {
                        pasteCopiedText(checkout.path)
                    } label: {
                        Label("复制 SKILL.md", systemImage: "doc.on.doc")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .disabled(!checkout.ready)
                    .help(checkout.ready ? checkout.path : "本地 SKILL.md 还没写好")
                    .accessibilityLabel("复制 \(summary.title) 的 SKILL.md 路径")
                }
                Text("这是 ~/.agent-hub 检出，跟随插件市场的最新版。")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.tertiaryText)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func previewMetadataBanner(_ preview: ExternalSkillPreview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if let author = preview.summary.author, !author.isEmpty {
                    HubBadge(title: "作者：\(author)", tone: .neutral, systemImage: "person", showsDot: false)
                }
                if let slug = preview.parsedFrontmatter.name, PluginManifestValidator.validID(slug) {
                    HubBadge(title: "安装目录：\(slug)", tone: .accent, systemImage: "folder", showsDot: false)
                }
                if !preview.externalPackage.binaryFiles.isEmpty {
                    HubBadge(
                        title: "含 \(preview.externalPackage.binaryFiles.count) 个二进制文件",
                        tone: .info,
                        systemImage: "doc.zipper",
                        showsDot: false
                    )
                }
                if let expected = referenceAsset?.externalReference?.expectedDigest {
                    let matched = expected.raw == preview.digest
                    HubBadge(
                        title: matched ? "与同步指纹一致" : "上游已有新版本",
                        tone: matched ? .success : .warning,
                        systemImage: matched ? "checkmark.circle" : "arrow.up.circle",
                        showsDot: false
                    )
                }
                Spacer(minLength: 0)
            }

            // Show blocking diagnostics prominently only when installation is blocked
            if !preview.canInstall {
                VStack(alignment: .leading, spacing: 4) {
                    Label("此 Skill 暂不满足安装校验条件", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.warning)
                    ForEach(Array(preview.installBlockers.enumerated()), id: \.offset) { _, diagnostic in
                        Text("• \(diagnostic)")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.warningSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    // MARK: - Helpers

    private func triggerSearch(page: Int) {
        browser.query = queryInput
        for (key, value) in textFilterDrafts {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            browser.filters[key] = trimmed.isEmpty ? nil : .string(trimmed)
        }
        Task { await browser.goToPage(page) }
    }

    private func textFilterBinding(_ key: String) -> SwiftUI.Binding<String> {
        SwiftUI.Binding(
            get: { textFilterDrafts[key] ?? "" },
            set: { textFilterDrafts[key] = $0 }
        )
    }

    private func enumFilterBinding(_ key: String) -> SwiftUI.Binding<String> {
        SwiftUI.Binding(
            get: { browser.filters[key]?.stringValue ?? "" },
            set: {
                browser.filters[key] = $0.isEmpty ? nil : .string($0)
                triggerSearch(page: 1)
            }
        )
    }
}

// MARK: - Skill Package Read-Only Preview

private struct ExternalSkillPackagePreviewSection: View {
    @Environment(\.hubPalette) private var palette
    let package: ExternalSkillPackage
    let frontmatter: SkillFrontmatter
    @State private var selectedPath = "SKILL.md"
    @State private var copiedFeedback = false

    private var selectedFile: ExternalSkillPackageFile? {
        package.file(selectedPath) ?? package.file("SKILL.md") ?? package.files.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Frontmatter summary card
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("技能说明（SKILL.md）")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.secondaryText)
                    Spacer()
                    if let disable = frontmatter.disableModelInvocation {
                        HubBadge(
                            title: disable ? "仅手动调用" : "允许模型自动调用",
                            tone: disable ? .info : .neutral,
                            showsDot: false
                        )
                    }
                }
                Text(frontmatter.description ?? "—")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(palette.separator, lineWidth: 1)
            }

            // Unified File Explorer + Code Preview Card
            HStack(alignment: .top, spacing: 0) {
                fileTree
                    .frame(width: 224)
                Rectangle()
                    .fill(palette.separator)
                    .frame(width: 1)
                selectedFileViewer
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(minHeight: 340, maxHeight: 520)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(palette.separator, lineWidth: 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .onChange(of: package.treeDigest) { _, _ in
            selectedPath = package.file("SKILL.md") != nil ? "SKILL.md" : (package.files.first?.relativePath ?? "SKILL.md")
        }
    }

    private var fileTree: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("文件（\(package.files.count)）")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(palette.secondaryText)
                Spacer()
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(palette.subtleSurface.opacity(0.6))

            HubDivider()

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(package.files, id: \.relativePath) { file in
                        let isSelected = selectedFile?.relativePath == file.relativePath
                        Button {
                            selectedPath = file.relativePath
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: iconName(for: file))
                                    .font(.system(size: 11))
                                    .foregroundStyle(file.isBinary ? palette.warning : (isSelected ? palette.accent : palette.tertiaryText))
                                    .frame(width: 14)
                                Text(file.relativePath)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(isSelected ? palette.text : palette.secondaryText)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 4)
                                Text(formatBytes(file.byteLength))
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(palette.tertiaryText)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                isSelected ? palette.selection : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(6)
            }
        }
    }

    private var selectedFileViewer: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let file = selectedFile {
                HStack(spacing: 8) {
                    Text(file.relativePath)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.text)
                        .lineLimit(1)
                    if file.isBinary {
                        HubBadge(title: "二进制", tone: .warning, showsDot: false)
                    } else if file.executable {
                        HubBadge(title: "可执行", tone: .accent, showsDot: false)
                    }
                    Spacer()
                    Text("\(formatBytes(file.byteLength)) · \(file.mediaType)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(palette.tertiaryText)
                    if let text = file.text {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                            copiedFeedback = true
                            Task {
                                try? await Task.sleep(for: .seconds(1.5))
                                copiedFeedback = false
                            }
                        } label: {
                            Label(copiedFeedback ? "已复制" : "复制", systemImage: copiedFeedback ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(HubToolbarButtonStyle())
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(palette.subtleSurface.opacity(0.6))

                HubDivider()

                if let text = file.text {
                    ScrollView {
                        Text(text)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(palette.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding(14)
                    }
                    .background(palette.background.opacity(0.6))
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("二进制文件（不作为文本预览）", systemImage: "doc.zipper")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.text)
                        Text("安装时将原样写入目标目录并纳入 SHA-256 完整性校验，不会上传到云端。")
                            .font(.callout)
                            .foregroundStyle(palette.secondaryText)
                        HStack(spacing: 6) {
                            Text("SHA-256:")
                                .font(.caption.monospaced().weight(.semibold))
                                .foregroundStyle(palette.tertiaryText)
                            Text(file.digest)
                                .font(.caption.monospaced())
                                .foregroundStyle(palette.secondaryText)
                                .textSelection(.enabled)
                        }
                        .padding(10)
                        .background(palette.subtleSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(palette.background.opacity(0.6))
                }
            }
        }
    }

    private func iconName(for file: ExternalSkillPackageFile) -> String {
        if file.isBinary { return "doc.zipper" }
        if file.executable { return "terminal" }
        if file.relativePath.hasSuffix(".md") { return "doc.text" }
        if file.relativePath.hasSuffix(".json") { return "curlybraces" }
        return "doc"
    }

    private func formatBytes(_ count: Int) -> String {
        if count < 1024 { return "\(count) B" }
        if count < 1_048_576 { return String(format: "%.1f KB", Double(count) / 1024.0) }
        return String(format: "%.1f MB", Double(count) / 1_048_576.0)
    }
}

// MARK: - Installation Sheet

struct ExternalSkillInstallationSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.hubPalette) private var palette
    let app: AppModel
    let plugin: PluginRegistration
    let preview: ExternalSkillPreview
    var hubAssetID: String?
    var existing: ManagedInstallationRecord?
    @State private var agentChoice = InstalledAgentChoiceSession()
    @State private var projectScope = false
    @State private var projectDirectory: URL?
    @State private var selectionError: String?
    @State private var submitted = false
    @State private var syncMetadata = false
    @State private var note = ""
    @State private var submitting = false
    @State private var completedRecordIDs: [String] = []
    @State private var automaticUpdates = true
    @State private var replaceSelectedDirectory = false

    private var metadata: ExternalReferenceSyncModel { app.externalInstallations.metadataSync }
    private var agentChoiceContext: String {
        guard projectScope else { return "global" }
        guard let projectDirectory else { return "project" }
        return "project\n\(projectDirectory.standardizedFileURL.path)"
    }

    private var installedAgentProducts: Set<LocalAgentProduct> {
        let project = projectScope ? projectDirectory : nil
        guard !projectScope || project != nil else { return [] }
        return InstalledAgentChoice.installedProducts(
            records: app.externalInstallations.records,
            localStates: InstalledAgentChoice.localStates(for: app.externalInstallations.integrity),
            identity: .externalSource(pluginID: plugin.id, externalID: preview.summary.externalId),
            home: installHome, projectDirectory: project)
    }

    private var products: Set<LocalAgentProduct> {
        agentChoice.products(proposed: InstalledAgentChoice.proposedProducts(installed: installedAgentProducts), context: agentChoiceContext)
    }

    private var productsBinding: SwiftUI.Binding<Set<LocalAgentProduct>> {
        SwiftUI.Binding(
            get: { products },
            set: { newValue in
                var choice = agentChoice
                choice.userEdited(newValue, context: agentChoiceContext)
                agentChoice = choice
            }
        )
    }

    private var orderedProducts: [LocalAgentProduct] {
        LocalAgentProduct.allCases.filter { products.contains($0) }
    }
    private var installHome: URL { URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true) }
    private var selectedProject: URL? { projectScope ? projectDirectory : nil }
    private var destinations: [InstallationAgentDestination] {
        guard existing == nil, !projectScope || projectDirectory != nil else { return [] }
        return (try? InstallationAgentSelection.destinations(products: orderedProducts, home: installHome, projectDirectory: selectedProject)) ?? []
    }
    private var finishedSuccessfully: Bool {
        submitted && !completedRecordIDs.isEmpty && app.externalInstallations.failure == nil
    }
    private var actionTitle: String {
        if existing != nil { return "更新" }
        if submitted && (app.externalInstallations.failure != nil || app.externalInstallations.waitingStatus != nil) { return "重试安装" }
        return products.count > 1 ? "安装到 \(products.count) 个 Agent" : "立即安装"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                HubKindIcon(kind: .skill, size: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(existing == nil ? "安装到此 Mac" : "更新此 Mac 的 Skill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(palette.text)
                    Text("\(preview.summary.title) · \(plugin.manifest.displayName)")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer()
            }
            .padding(18)
            .background(palette.surface)

            HubDivider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let existing {
                        LabeledContent("安装目标", value: "\(existing.product.displayName) · \(existing.scope.label)")
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Text("选择目标 Agent")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(palette.secondaryText)
                                Text("可多选")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(palette.tertiaryText)
                                Spacer(minLength: 0)
                                Text(products.isEmpty ? "至少选择一个" : "已选 \(products.count) 个")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(products.isEmpty ? palette.warning : palette.secondaryText)
                            }
                            HubAgentChoiceGrid(products: productsBinding, installed: installedAgentProducts)
                        }
                        .disabled(submitting || finishedSuccessfully)
                        Toggle("安装到指定项目目录", isOn: $projectScope)
                            .disabled(submitting || finishedSuccessfully)
                        if projectScope {
                            if !rememberedProjects.isEmpty {
                                Picker("已记住的项目", selection: $projectDirectory) {
                                    Text("选择项目…").tag(nil as URL?)
                                    ForEach(rememberedProjects, id: \.self) { Text($0.path).tag(Optional($0)) }
                                }
                                .disabled(submitting || finishedSuccessfully)
                            }
                            Button(projectDirectory?.path ?? "选择项目目录…", action: selectProject)
                                .disabled(submitting || finishedSuccessfully)
                        }
                        if !destinations.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(destinations.count > 1 ? "将写入 \(destinations.count) 处本机位置" : "将写入本机位置")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(palette.secondaryText)
                                ForEach(destinations) { destination in
                                    let location = destination.rootURL.appendingPathComponent(preview.summary.slug)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(destination.products.map(\.displayName).joined(separator: "、"))
                                            .font(.system(size: 12, weight: .semibold))
                                        Text(abbreviatedHomePath(location.path))
                                            .font(.system(size: 12, design: .monospaced))
                                            .textSelection(.enabled)
                                        if destination.products.count > 1 {
                                            Text("这些 Agent 共用此目录，只会写入一次。")
                                                .font(.caption)
                                                .foregroundStyle(palette.secondaryText)
                                        }
                                    }
                                }
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(palette.field, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                    }

                    HubDivider()

                    Toggle("自动更新（应用运行期间）", isOn: $automaticUpdates).disabled(finishedSuccessfully)
                    Toggle("覆盖选定目录中已有的 Skill", isOn: $replaceSelectedDirectory).disabled(finishedSuccessfully)
                    Text(replaceSelectedDirectory
                         ? "用本次安装包替换每个选定位置的同名真实目录。共用目录只写一次。不跟随快捷方式，不影响其他 Skill。自动更新不会这样做。"
                         : "已有同名目录或外部修改会停止，不会接管。")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                    Toggle("同步引用元数据到云端（不上传内容）", isOn: $syncMetadata)
                        .disabled(!app.session.authenticated || finishedSuccessfully)
                    if syncMetadata {
                        TextField("非敏感备注（可选，默认留空）", text: $note)
                            .textFieldStyle(HubInputStyle())
                            .disabled(finishedSuccessfully)
                        Text("仅同步名称、标签、来源 ID、版本和指纹；不会上传正文、脚本或上游描述。")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                    } else {
                        Text("内容由本机插件获取并由 Agent Hub 校验落盘，不上传到服务端。")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                    }

                    if let selectionError {
                        Text(selectionError).font(.callout).foregroundStyle(palette.error)
                    }
                    if submitted {
                        if let waiting = app.externalInstallations.waitingStatus {
                            HubWaitingStatusView(message: waiting)
                        } else if let failure = app.externalInstallations.failure {
                            HubErrorBanner(failure: failure)
                        } else if app.externalInstallations.isBusy {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(app.externalInstallations.status)
                                    .font(.callout)
                                    .foregroundStyle(palette.secondaryText)
                            }
                        } else if let success = app.externalInstallations.successStatus {
                            HubSuccessStatusPill(message: success.message)
                        } else if !app.externalInstallations.status.isEmpty {
                            Text(app.externalInstallations.status)
                                .font(.callout)
                                .foregroundStyle(palette.secondaryText)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        ForEach(completedRecordIDs, id: \.self) { id in
                            if metadata.isPending(id) {
                                Text(ExternalReferenceSyncModel.pendingMessage)
                                    .font(.callout)
                                if let failure = metadata.failures[id] { HubErrorBanner(failure: failure) }
                                Button("重试同步引用元数据") { Task { await metadata.retry(id); await app.externalInstallations.refresh() } }
                                    .disabled(!metadata.canRetry(id))
                            }
                        }
                    }
                }
                .padding(18)
            }

            HubDivider()

            HStack {
                Button(finishedSuccessfully ? "完成" : "取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(actionTitle) { Task { await install() } }
                    .buttonStyle(HubActionButtonStyle(role: .primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(installBlocked)
            }
            .padding(16)
            .background(palette.surface)
        }
        .frame(width: existing == nil ? 560 : 520, height: existing == nil ? 760 : 540)
        .background(palette.background)
        .disabled(app.externalInstallations.isBusy || submitting)
        .interactiveDismissDisabled(app.externalInstallations.isBusy || submitting)
        .onAppear { syncMetadata = app.session.authenticated; automaticUpdates = existing?.automaticUpdates ?? true }
        .onChange(of: agentChoiceContext) { _, context in
            var choice = agentChoice
            choice.noteContext(context)
            agentChoice = choice
        }
    }

    private func selectProject() {
        do {
            projectDirectory = try DirectorySelectionService().select(.init(purpose: .projectPathDraft, selection: .single, initialDirectory: nil, prompt: "选择项目"))?.first
        } catch { selectionError = error.localizedDescription }
    }

    private var rememberedProjects: [URL] {
        Array(Set((app.installations.records + app.externalInstallations.records).compactMap(\.projectDirectory))).sorted { $0.path < $1.path }
    }

    private var installBlocked: Bool {
        if submitting || app.externalInstallations.isBusy || finishedSuccessfully { return true }
        if existing == nil && (products.isEmpty || (projectScope && projectDirectory == nil)) { return true }
        return false
    }

    private func install() async {
        guard !submitting else { return }
        submitted = true; submitting = true
        if existing == nil {
            var choice = agentChoice
            choice.userEdited(products, context: agentChoiceContext)
            agentChoice = choice
        }
        defer { submitting = false }
        let context = syncMetadata ? metadata.contextProvider() : nil
        let records: [ManagedInstallationRecord]
        if let existing {
            do {
                let authorization = try ExternalInstallationCoordinator.authorization(existing)
                if let record = await app.externalInstallations.install(preview: preview, pluginID: plugin.id, authorization: authorization, existing: existing, hubAssetID: hubAssetID, automaticUpdates: automaticUpdates, replacePolicy: replaceSelectedDirectory ? .replaceSelectedDirectory : .preserveUnmanaged) {
                    records = [record]
                } else { records = [] }
            } catch {
                selectionError = error.localizedDescription
                return
            }
        } else {
            records = await app.externalInstallations.install(preview: preview, pluginID: plugin.id, products: orderedProducts,
                projectDirectory: selectedProject, home: installHome, hubAssetID: hubAssetID, automaticUpdates: automaticUpdates,
                replacePolicy: replaceSelectedDirectory ? .replaceSelectedDirectory : .preserveUnmanaged)
        }
        completedRecordIDs = records.map(\.id)
        if let context {
            for record in records {
                await metadata.enqueueAndSync(record: record, preview: preview, manifest: plugin.manifest, note: note, context: context)
            }
            if !records.isEmpty { await app.externalInstallations.refresh() }
        } else if !syncMetadata {
            for record in records { metadata.disableAutomaticSync(record.id) }
        }
        await app.installations.refreshRecords()
    }
}
