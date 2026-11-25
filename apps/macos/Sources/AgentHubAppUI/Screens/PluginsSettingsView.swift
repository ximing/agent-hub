import AgentHubCore
import AgentHubUI
import AppKit
import SwiftUI

struct PluginsSettingsView: View {
    @Bindable var model: PluginManagementModel
    @State private var sourceURL = ""
    @State private var developmentLink = false
    @State private var removing: PluginRegistration?
    @State private var selectionFailure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("插件在此 Mac 上运行，可访问当前用户可访问的文件与网络。仅安装你信任的来源。内容由本机拉取；云端仅保存你选择同步的引用元数据。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                TextField("Git URL 或 HTTPS 归档 / 清单 URL", text: $sourceURL)
                Button("从 URL 添加") { Task { await model.prepare(url: sourceURL) } }
                    .disabled(sourceURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            HStack {
                Button("从文件夹添加…", action: selectFolder)
                Toggle("本地开发链接（直接执行所选目录）", isOn: $developmentLink).font(.caption)
            }
            if let selectionFailure { Text(selectionFailure).foregroundStyle(.red) }
            if let failure = model.failure { HubErrorBanner(failure: failure) }
            if !model.status.isEmpty { Text(model.status).font(.callout).textSelection(.enabled) }
            ForEach(model.plugins) { plugin in
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label(plugin.manifest.displayName, systemImage: "shippingbox")
                            Text("\(plugin.id) · \(plugin.manifest.version)").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Toggle("启用", isOn: Binding(get: { plugin.enabled }, set: { enabled in Task { await model.setEnabled(plugin.id, enabled) } }))
                                .toggleStyle(.switch).controlSize(.small)
                        }
                        Text("内容策略：\(plugin.manifest.contentPolicy)").font(.caption)
                        HStack {
                            Button("配置") { model.beginConfiguration(plugin) }
                            if plugin.manifest.capabilities.contains("healthcheck") {
                                Button("测试连接") { Task { await model.testConnection(plugin.id) } }
                            }
                            Button("检查插件更新") { Task { await model.checkUpdate(plugin.id) } }
                            Button("移除…", role: .destructive) { removing = plugin }
                        }
                        if let health = model.health[plugin.id] {
                            Text("\(health.status)：\(health.message)").font(.callout).textSelection(.enabled)
                        }
                        if model.configuringID == plugin.id { configurationForm(plugin) }
                    }.padding(8)
                }
            }
            if model.plugins.isEmpty { Text("尚未安装插件。添加后可在侧边栏浏览外部来源，未登录也可安装 Skill。").foregroundStyle(.secondary) }
        }
        .disabled(model.isBusy)
        .overlay(alignment: .topTrailing) { if model.isBusy { ProgressView().controlSize(.small) } }
        .task { await model.refresh() }
        .sheet(isPresented: Binding(get: { model.pendingTrust != nil }, set: { if !$0 { model.cancelTrust() } })) {
            if let prepared = model.pendingTrust { trustGate(prepared) }
        }
        .confirmationDialog("移除插件？本机已安装的 Skill 将保留。", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            if let plugin = removing { Button("移除 \(plugin.manifest.displayName)", role: .destructive) { removing = nil; Task { await model.remove(plugin.id) } } }
        }
    }

    private func trustGate(_ prepared: PreparedPluginInstall) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("信任并安装插件？").font(.title2.bold())
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    LabeledContent("来源", value: String(describing: prepared.sourceSpec))
                    LabeledContent("ID / 版本", value: "\(prepared.manifest.id) / \(prepared.manifest.version)")
                    LabeledContent("可执行文件", value: prepared.manifest.executable)
                    LabeledContent("运行时", value: prepared.manifest.runtime?.kind ?? "native")
                    LabeledContent("能力", value: prepared.manifest.capabilities.joined(separator: ", "))
                    LabeledContent("内容策略", value: prepared.manifest.contentPolicy)
                    LabeledContent("配置键", value: prepared.manifest.configSchema.map { "\($0.key) (\($0.type))" }.joined(separator: ", "))
                    if let revision = prepared.resolvedRevision { LabeledContent("提交", value: revision) }
                    LabeledContent("包指纹", value: prepared.packageDigest)
                    Label("插件将以当前用户身份执行代码，并可访问文件与网络。请核对来源和能力，仅继续安装可信插件。", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    if prepared.contentPolicyBroadened || prepared.capabilitiesChanged || prepared.executableChanged {
                        Text("本次更新更改了可执行文件、能力或内容策略，请重新核对。 ").foregroundStyle(.orange)
                    }
                }.textSelection(.enabled)
            }
            if let failure = model.failure { HubErrorBanner(failure: failure) }
            HStack {
                Button("取消") { model.cancelTrust() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(model.isBusy ? "安装中…" : "信任并安装") {
                    let mode: PluginInstallMode
                    if case .localDirectory(_, let linked) = prepared.sourceSpec { mode = linked ? .developmentLink : .copy }
                    else { mode = .copy }
                    Task { await model.acceptTrust(mode: mode) }
                }.keyboardShortcut(.defaultAction)
            }.disabled(model.isBusy)
        }.padding(24).frame(width: 620, height: 490).interactiveDismissDisabled(model.isBusy)
    }

    private func configurationForm(_ plugin: PluginRegistration) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            ForEach(plugin.manifest.configSchema, id: \.key) { field in
                VStack(alignment: .leading, spacing: 4) {
                    if field.type == "secret" {
                        SecureField("\(field.label)（留空保留已存密钥）", text: Binding(get: { model.secrets[field.key] ?? "" }, set: { model.secrets[field.key] = $0 }))
                    } else if field.type == "boolean" {
                        Toggle(field.label, isOn: Binding(get: { model.configuration[field.key] == .bool(true) }, set: { model.configuration[field.key] = .bool($0) }))
                    } else if field.type == "enum" {
                        Picker(field.label, selection: configText(field.key)) {
                            Text("请选择").tag("")
                            ForEach(field.options ?? [], id: \.self) { Text($0).tag($0) }
                        }
                    } else {
                        HStack {
                            TextField(field.label + (field.required == true ? " *" : ""), text: configText(field.key))
                            if field.type == "filePath" || field.type == "binaryPath" {
                                Button("选择…") { selectFile(field.key) }
                            }
                        }
                    }
                    if let help = field.help { Text(help).font(.caption).foregroundStyle(.secondary) }
                }
            }
            Text("密钥仅保存到系统钥匙串；留空不会移除现有密钥。").font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("保存配置") { Task { await model.saveConfiguration() } }
                if plugin.manifest.capabilities.contains("healthcheck") {
                    Button("保存并测试连接") { Task { await model.saveConfiguration(testConnection: true) } }
                }
                Button("关闭") { model.endConfiguration() }
            }
        }
    }
    private func configText(_ key: String) -> Binding<String> {
        Binding(get: { model.configuration[key]?.stringValue ?? "" }, set: { model.configuration[key] = .string($0) })
    }
    private func selectFolder() {
        do {
            guard let urls = try DirectorySelectionService().select(.init(purpose: .pluginInstall, selection: .single, initialDirectory: nil, prompt: "审查插件")), let url = urls.first else { return }
            Task {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                await model.prepare(directory: url, developmentLink: developmentLink)
            }
        } catch { selectionFailure = error.localizedDescription }
    }
    private func selectFile(_ key: String) {
        let panel = NSOpenPanel(); panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { model.configuration[key] = .string(url.path) }
    }
}
