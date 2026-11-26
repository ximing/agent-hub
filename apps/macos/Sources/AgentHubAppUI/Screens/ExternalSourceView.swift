import AgentHubContract
import AgentHubCore
import AgentHubUI
import SwiftUI

struct ExternalSourceView: View {
    @Environment(\.hubPalette) private var palette
    let app: AppModel
    let plugin: PluginRegistration
    let referenceAsset: Asset?
    @State private var browser: ExternalSourceBrowserModel
    @State private var queryInput = ""
    @State private var presentsInstall = false

    init(app: AppModel, plugin: PluginRegistration, referenceAsset: Asset? = nil) {
        self.app = app; self.plugin = plugin; self.referenceAsset = referenceAsset
        _browser = State(initialValue: ExternalSourceBrowserModel(manifest: plugin.manifest,
            services: .init(pluginID: plugin.id, provider: app.plugins.services.provider)))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(plugin.manifest.displayName, systemImage: "shippingbox").font(.headline)
                Spacer()
                HubBadge(title: "仅本机获取内容", tone: .info)
                HubBadge(title: plugin.manifest.contentPolicy, tone: .neutral)
            }
            if referenceAsset == nil { searchControls }
            if let failure = browser.failure { HubErrorBanner(failure: failure) }
            if browser.isFetching {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在获取并校验 Skill…").font(.callout).foregroundStyle(.secondary)
                    Button("取消") { browser.cancelFetch() }.controlSize(.small)
                }
            }
            HSplitView {
                if referenceAsset == nil {
                    VStack(alignment: .leading, spacing: 0) {
                        if browser.isSearching {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("正在搜索…").font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Button("取消") { browser.cancelSearch() }.controlSize(.mini)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            Divider().overlay(palette.separator)
                        }
                        if browser.isSearching && browser.items.isEmpty {
                            ProgressView("正在加载 Skill 列表…")
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            List(browser.items) { item in
                                let isSelected = browser.preview?.summary.id == item.id
                                Button { Task { await browser.select(item) } } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 6) {
                                            Text(item.title).font(.headline).lineLimit(1)
                                            if item.verified == true {
                                                Image(systemName: "checkmark.seal.fill")
                                                    .font(.caption)
                                                    .foregroundStyle(palette.accent)
                                            }
                                        }
                                        Text(item.description ?? item.name)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(3)
                                        HStack(spacing: 6) {
                                            if let author = item.author, !author.isEmpty {
                                                Text(author).font(.caption2).foregroundStyle(.tertiary)
                                            }
                                            if let tags = item.tags, !tags.isEmpty {
                                                Text(tags.joined(separator: " · ")).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                                            }
                                        }
                                    }
                                    .padding(.vertical, 4)
                                    .padding(.horizontal, 6)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        isSelected ? palette.selection : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    )
                                }.buttonStyle(.plain)
                            }
                        }
                        if browser.page > 0 {
                            Divider().overlay(palette.separator)
                            paginationBar
                        }
                    }.frame(minWidth: 240, idealWidth: 300, maxWidth: 380)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let preview = browser.preview {
                            HStack(alignment: .center, spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(preview.summary.title).font(.title2.bold())
                                    Text(preview.summary.name)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("安装到此 Mac…") { presentsInstall = true }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(!preview.canInstall || app.externalInstallations.isBusy)
                            }
                            if let expected = referenceAsset?.externalReference?.expectedDigest {
                                Text(expected.raw == preview.digest ? "与上次同步指纹一致" : "上游已有新版本，当前将安装最新版")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            ForEach(Array(preview.diagnostics.enumerated()), id: \.offset) { _, diagnostic in
                                Text(diagnostic).font(.caption).foregroundStyle(.secondary)
                            }
                            ExternalSkillPackagePreviewSection(package: preview.externalPackage, frontmatter: preview.parsedFrontmatter)
                        } else if !browser.isFetching {
                            ContentUnavailableView("选择一个 Skill 预览", systemImage: "doc.text.magnifyingglass",
                                description: Text("插件将内容获取到本机临时目录，关闭预览时清理。"))
                        }
                    }.padding(12)
                }.frame(minWidth: 380, maxWidth: .infinity)
            }
        }.padding(16)
        .task {
            if let reference = referenceAsset?.externalReference {
                await browser.select(.init(externalId: reference.externalId, slug: referenceAsset!.slug,
                    name: reference.externalName, title: referenceAsset!.title, tags: referenceAsset!.tags,
                    locatorHints: reference.locatorHints))
            } else if browser.page == 0 {
                await browser.goToPage(1)
            }
        }
        .onDisappear { browser.close() }
        .sheet(isPresented: $presentsInstall) {
            if let preview = browser.preview {
                ExternalSkillInstallationSheet(app: app, plugin: plugin, preview: preview, hubAssetID: referenceAsset?.id.raw)
            }
        }
    }

    private var paginationBar: some View {
        HStack(spacing: 8) {
            Text("共 \(browser.total) 条 · 第 \(browser.page)/\(browser.totalPages) 页")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button {
                Task { await browser.previousPage() }
            } label: {
                Label("上一页", systemImage: "chevron.left")
                    .labelStyle(.titleOnly)
            }
            .controlSize(.small)
            .disabled(!browser.hasPreviousPage || browser.isSearching)

            Button {
                Task { await browser.nextPage() }
            } label: {
                Label("下一页", systemImage: "chevron.right")
                    .labelStyle(.titleOnly)
            }
            .controlSize(.small)
            .disabled(!browser.hasNextPage || browser.isSearching)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var searchControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("搜索外部 Skill", text: $queryInput)
                    .onSubmit { triggerSearch(page: 1) }
                Button("搜索") { triggerSearch(page: 1) }
                if browser.isSearching {
                    ProgressView().controlSize(.small)
                    Button("取消") { browser.cancelSearch() }
                }
            }
            ForEach(plugin.manifest.filters, id: \.key) { filter in
                if filter.type == "boolean" {
                    Toggle(filter.label, isOn: SwiftUI.Binding(get: { browser.filters[filter.key] == .bool(true) }, set: {
                        browser.filters[filter.key] = .bool($0)
                        triggerSearch(page: 1)
                    }))
                } else if filter.type == "enum" {
                    Picker(filter.label, selection: filterText(filter.key)) {
                        Text("全部").tag("")
                        ForEach(filter.options ?? [], id: \.self) { Text($0).tag($0) }
                    }
                    .onChange(of: browser.filters[filter.key]) { _, _ in
                        triggerSearch(page: 1)
                    }
                } else {
                    TextField(filter.label, text: filterText(filter.key))
                        .onSubmit { triggerSearch(page: 1) }
                }
            }
        }
    }

    private func triggerSearch(page: Int) {
        browser.query = queryInput
        Task { await browser.goToPage(page) }
    }
    private func filterText(_ key: String) -> SwiftUI.Binding<String> {
        SwiftUI.Binding(get: { browser.filters[key]?.stringValue ?? "" }, set: { browser.filters[key] = $0.isEmpty ? nil : .string($0) })
    }
}

private struct ExternalSkillPackagePreviewSection: View {
    @Environment(\.hubPalette) private var palette
    let package: ExternalSkillPackage
    let frontmatter: SkillFrontmatter
    @State private var selectedPath = "SKILL.md"

    private var selectedFile: ExternalSkillPackageFile? {
        package.file(selectedPath) ?? package.file("SKILL.md") ?? package.files.first
    }

    var body: some View {
        HubSection(title: "技能包", label: "Skill 目录只读预览") {
            Text("由本机插件拉取的只读预览，内容未上传到云端。")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
            HStack(alignment: .top, spacing: 12) {
                fileTree
                    .frame(minWidth: 220, maxWidth: 280, alignment: .topLeading)
                parsedFrontmatter
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            selectedFilePreview
        }
        .onChange(of: package.treeDigest) { _, _ in
            selectedPath = package.file("SKILL.md") != nil ? "SKILL.md" : (package.files.first?.relativePath ?? "SKILL.md")
        }
    }

    private var fileTree: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("目录（\(package.files.count) 个文件）")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.secondaryText)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(package.files, id: \.relativePath) { file in
                        Button {
                            selectedPath = file.relativePath
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(file.relativePath)
                                    .font(.body.monospaced())
                                    .foregroundStyle(palette.text)
                                    .lineLimit(2)
                                Spacer(minLength: 4)
                                Text("\(file.byteLength) 字节")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(palette.secondaryText)
                                if file.isBinary {
                                    Text("二进制")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(palette.warning)
                                } else if file.executable {
                                    Text("可执行")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(palette.selectionText)
                                }
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                selectedFile?.relativePath == file.relativePath ? palette.selection : Color.clear,
                                in: RoundedRectangle(cornerRadius: 5)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 240)
        }
    }

    private var parsedFrontmatter: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("SKILL.md 解析")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.secondaryText)
            labeled("name", frontmatter.name ?? "—")
            labeled("description", frontmatter.description ?? "—")
            if let disable = frontmatter.disableModelInvocation {
                labeled("disable-model-invocation", disable ? "true" : "false")
            }
        }
    }

    private func labeled(_ key: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(key).font(.caption.monospaced()).foregroundStyle(palette.tertiaryText)
            Text(value).font(.callout).foregroundStyle(palette.text).textSelection(.enabled)
        }
    }

    private var selectedFilePreview: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let file = selectedFile {
                HStack {
                    Text(file.relativePath)
                        .font(.caption.monospaced().weight(.semibold))
                        .foregroundStyle(palette.secondaryText)
                    Spacer()
                    Text("\(file.byteLength) 字节 · \(file.mediaType)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(palette.tertiaryText)
                }
                if let text = file.text {
                    ScrollView {
                        Text(text)
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(palette.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding(10)
                    }
                    .frame(minHeight: 180, maxHeight: 380)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(palette.separator, lineWidth: 1)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("二进制文件（不作为文本预览）", systemImage: "doc.fill")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(palette.text)
                        Text("安装时将原样写入目标目录并纳入 SHA-256 完整性校验。")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                        Text("SHA-256: \(file.digest)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(palette.tertiaryText)
                            .textSelection(.enabled)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(palette.separator, lineWidth: 1)
                    }
                }
            }
        }
    }
}

struct ExternalSkillInstallationSheet: View {
    @Environment(\.dismiss) private var dismiss
    let app: AppModel
    let plugin: PluginRegistration
    let preview: ExternalSkillPreview
    var hubAssetID: String?
    var existing: ManagedInstallationRecord?
    @State private var product = LocalAgentProduct.claude
    @State private var projectScope = false
    @State private var projectDirectory: URL?
    @State private var selectionError: String?
    @State private var submitted = false
    @State private var syncMetadata = false
    @State private var note = ""
    @State private var submitting = false
    @State private var completedRecordID: String?
    @State private var automaticUpdates = true

    private var metadata: ExternalReferenceSyncModel { app.externalInstallations.metadataSync }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(existing == nil ? "安装到此 Mac" : "更新此 Mac 的 Skill").font(.title2.bold())
            Text("\(preview.summary.title) · \(plugin.manifest.displayName)")
            if let existing {
                Text("\(existing.product.displayName) · \(existing.scope.label)")
            } else {
                Picker("Agent", selection: $product) {
                    ForEach(LocalAgentProduct.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                Toggle("安装到项目", isOn: $projectScope)
                if projectScope {
                    if !rememberedProjects.isEmpty {
                        Picker("已记住的项目", selection: $projectDirectory) {
                            Text("选择项目…").tag(nil as URL?)
                            ForEach(rememberedProjects, id: \.self) { Text($0.path).tag(Optional($0)) }
                        }
                    }
                    Button(projectDirectory?.path ?? "选择项目目录…", action: selectProject)
                }
            }
            Text("内容由本机插件获取并由 Agent Hub 校验安装，不上传文件内容。").font(.caption).foregroundStyle(.secondary)
            Toggle("自动更新（应用运行期间）", isOn: $automaticUpdates).disabled(completedRecordID != nil)
            Toggle("同步引用元数据到云端（不上传内容）", isOn: $syncMetadata)
                .disabled(!app.session.authenticated || completedRecordID != nil)
            if syncMetadata {
                TextField("非敏感备注（可选，默认留空）", text: $note)
                    .disabled(completedRecordID != nil)
                Text("仅同步名称、标签、来源 ID、版本和指纹；不会自动复制上游描述或文件。").font(.caption).foregroundStyle(.secondary)
            }
            if let selectionError { Text(selectionError).foregroundStyle(.red) }
            if submitted {
                Text(completedRecordID.map { metadata.isPending($0) ? ExternalReferenceSyncModel.pendingMessage : "已安装到此 Mac。" } ?? app.externalInstallations.status).textSelection(.enabled)
                if let failure = app.externalInstallations.failure { HubErrorBanner(failure: failure) }
                if let id = completedRecordID, metadata.isPending(id) {
                    if let failure = metadata.failures[id] { HubErrorBanner(failure: failure) }
                    Button("重试同步引用元数据") { Task { await metadata.retry(id); await app.externalInstallations.refresh() } }
                        .disabled(!metadata.canRetry(id))
                }
            }
            HStack {
                Button(completedRecordID != nil ? "完成" : "取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(existing == nil ? "立即安装" : "更新") { Task { await install() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled((existing == nil && projectScope && projectDirectory == nil) || completedRecordID != nil)
            }
        }.padding(24).frame(width: 540)
            .disabled(app.externalInstallations.isBusy || submitting).interactiveDismissDisabled(app.externalInstallations.isBusy || submitting)
            .onAppear { syncMetadata = app.session.authenticated; automaticUpdates = existing?.automaticUpdates ?? true }
    }
    private func selectProject() {
        do {
            projectDirectory = try DirectorySelectionService().select(.init(purpose: .projectPathDraft, selection: .single, initialDirectory: nil, prompt: "选择项目"))?.first
        } catch { selectionError = error.localizedDescription }
    }
    private var rememberedProjects: [URL] {
        Array(Set((app.installations.records + app.externalInstallations.records).compactMap(\.projectDirectory))).sorted { $0.path < $1.path }
    }
    private func install() async {
        guard !submitting else { return }
        submitted = true; submitting = true
        defer { submitting = false }
        let context = syncMetadata ? metadata.contextProvider() : nil
        do {
            let authorization = try existing.map(ExternalInstallationCoordinator.authorization) ?? ManagedInstallationAuthorization(product: product, projectDirectory: projectScope ? projectDirectory : nil)
            if let record = await app.externalInstallations.install(preview: preview, pluginID: plugin.id, authorization: authorization, existing: existing, hubAssetID: hubAssetID, automaticUpdates: automaticUpdates) {
                completedRecordID = record.id
                if let context {
                    await metadata.enqueueAndSync(record: record, preview: preview, manifest: plugin.manifest, note: note, context: context)
                    await app.externalInstallations.refresh()
                } else if !syncMetadata { metadata.disableAutomaticSync(record.id) }
            }
            await app.installations.refreshRecords()
        } catch { selectionError = error.localizedDescription }
    }
}
