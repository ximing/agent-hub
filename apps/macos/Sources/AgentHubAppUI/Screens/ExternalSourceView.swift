import AgentHubContract
import AgentHubCore
import AgentHubUI
import SwiftUI

struct ExternalSourceView: View {
    let app: AppModel
    let plugin: PluginRegistration
    let referenceAsset: Asset?
    @State private var browser: ExternalSourceBrowserModel
    @State private var previewEditor: AssetEditorModel
    @State private var presentsInstall = false

    init(app: AppModel, plugin: PluginRegistration, referenceAsset: Asset? = nil) {
        self.app = app; self.plugin = plugin; self.referenceAsset = referenceAsset
        _browser = State(initialValue: ExternalSourceBrowserModel(manifest: plugin.manifest,
            services: .init(pluginID: plugin.id, provider: app.plugins.services.provider)))
        _previewEditor = State(initialValue: AssetEditorModel(session: app.session))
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
            if browser.isFetching { ProgressView("正在获取并校验 Skill…") }
            HSplitView {
                if referenceAsset == nil {
                    VStack(alignment: .leading) {
                        List(browser.items) { item in
                            Button { Task { await browser.select(item) } } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.title).font(.headline)
                                    Text(item.description ?? item.name).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                                    if let tags = item.tags { Text(tags.joined(separator: " · ")).font(.caption2) }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.buttonStyle(.plain)
                        }
                        if browser.hasMore { Button("加载更多") { Task { await browser.search(nextPage: true) } }.disabled(browser.isSearching) }
                    }.frame(minWidth: 220, idealWidth: 280, maxWidth: 350)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let preview = browser.preview {
                            Text(preview.summary.title).font(.title2.bold())
                            if let expected = referenceAsset?.externalReference?.expectedDigest {
                                Text(expected.raw == preview.digest ? "与上次同步指纹一致" : "上游已有新版本，当前将安装最新版")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            ForEach(Array(preview.diagnostics.enumerated()), id: \.offset) { _, diagnostic in
                                Text(diagnostic).font(.caption).foregroundStyle(.secondary)
                            }
                            Button("安装到此 Mac…") { presentsInstall = true }
                                .disabled(!preview.canInstall || app.externalInstallations.isBusy)
                            SkillPackageEditorSection(editor: previewEditor, readOnly: true)
                        } else if !browser.isFetching {
                            ContentUnavailableView("选择一个 Skill 预览", systemImage: "doc.text.magnifyingglass",
                                description: Text("插件将内容获取到本机临时目录，关闭预览时清理。"))
                        }
                    }.padding(12)
                }.frame(minWidth: 380, maxWidth: .infinity)
            }
        }.padding(16)
        .onChange(of: browser.preview?.directory) { _, _ in
            if let preview = browser.preview { previewEditor.importLocalSkillDirectory(url: preview.directory) }
        }
        .task {
            if let reference = referenceAsset?.externalReference {
                await browser.select(.init(externalId: reference.externalId, slug: referenceAsset!.slug,
                    name: reference.externalName, title: referenceAsset!.title, tags: referenceAsset!.tags,
                    locatorHints: reference.locatorHints))
            }
        }
        .onDisappear { browser.close() }
        .sheet(isPresented: $presentsInstall) {
            if let preview = browser.preview {
                ExternalSkillInstallationSheet(app: app, plugin: plugin, preview: preview, hubAssetID: referenceAsset?.id.raw)
            }
        }
    }

    private var searchControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("搜索外部 Skill", text: Bindable(browser).query).onSubmit { Task { await browser.search() } }
                Button(browser.isSearching ? "搜索中…" : "搜索") { Task { await browser.search() } }.disabled(browser.isSearching)
            }
            ForEach(plugin.manifest.filters, id: \.key) { filter in
                if filter.type == "boolean" {
                    Toggle(filter.label, isOn: SwiftUI.Binding(get: { browser.filters[filter.key] == .bool(true) }, set: { browser.filters[filter.key] = .bool($0) }))
                } else if filter.type == "enum" {
                    Picker(filter.label, selection: filterText(filter.key)) {
                        Text("全部").tag("")
                        ForEach(filter.options ?? [], id: \.self) { Text($0).tag($0) }
                    }
                } else { TextField(filter.label, text: filterText(filter.key)) }
            }
        }
    }
    private func filterText(_ key: String) -> SwiftUI.Binding<String> {
        SwiftUI.Binding(get: { browser.filters[key]?.stringValue ?? "" }, set: { browser.filters[key] = $0.isEmpty ? nil : .string($0) })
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
                    Button(projectDirectory?.path ?? "选择项目目录…", action: selectProject)
                }
            }
            Text("内容由本机插件获取并由 Agent Hub 校验安装，不上传文件内容。").font(.caption).foregroundStyle(.secondary)
            if let selectionError { Text(selectionError).foregroundStyle(.red) }
            if submitted {
                Text(app.externalInstallations.status).textSelection(.enabled)
                if let failure = app.externalInstallations.failure { HubErrorBanner(failure: failure) }
            }
            HStack {
                Button(submitted && app.externalInstallations.installedRecord != nil ? "完成" : "取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(existing == nil ? "立即安装" : "更新") { Task { await install() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled((existing == nil && projectScope && projectDirectory == nil) || (submitted && app.externalInstallations.installedRecord != nil))
            }
        }.padding(24).frame(width: 540)
            .disabled(app.externalInstallations.isBusy).interactiveDismissDisabled(app.externalInstallations.isBusy)
    }
    private func selectProject() {
        do {
            projectDirectory = try DirectorySelectionService().select(.init(purpose: .projectPathDraft, selection: .single, initialDirectory: nil, prompt: "选择项目"))?.first
        } catch { selectionError = error.localizedDescription }
    }
    private func install() async {
        submitted = true
        do {
            let authorization = try existing.map(ExternalInstallationCoordinator.authorization) ?? ManagedInstallationAuthorization(product: product, projectDirectory: projectScope ? projectDirectory : nil)
            _ = await app.externalInstallations.install(preview: preview, pluginID: plugin.id, authorization: authorization, existing: existing, hubAssetID: hubAssetID)
            await app.installations.refreshRecords()
        } catch { selectionError = error.localizedDescription }
    }
}
