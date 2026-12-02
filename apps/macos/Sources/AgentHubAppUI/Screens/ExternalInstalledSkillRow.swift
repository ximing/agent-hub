import AgentHubCore
import AgentHubUI
import AppKit
import SwiftUI

struct ExternalInstalledSkillRow: View {
    let app: AppModel
    let record: ManagedInstallationRecord
    @State private var preview: ExternalSkillPreview?
    @State private var isFetching = false
    @State private var failure: PresentedFailure?
    @State private var confirmsRemoval = false
    @State private var copiedSkillPath = false
    @State private var copiedCheckoutPath = false
    private var plugin: PluginRegistration? { app.plugins.searchablePlugins.first { $0.id == record.externalPluginID } }
    private var state: String {
        switch app.externalInstallations.integrity[record.id] {
        case .intact: "文件已确认"
        case .modified: "本机有修改，未覆盖"
        case .missing: "文件缺失"
        case .unreadable: "无法读取"
        case nil: "待检查"
        }
    }
    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    HubAgentIconTile(product: record.product, size: 32)
                    Text(record.assetName).font(.headline)
                    HubBadge(title: "外部来源 · \(record.externalPluginID ?? "")", tone: .info)
                    Spacer()
                    Text(state).font(.caption)
                }
                HStack {
                    HubAgentChip(product: record.product, compact: true)
                    HubScopeChip(projectName: record.projectDirectory?.lastPathComponent)
                    if case .externalPlugin(_, _, _, _, let version, _) = record.origin { Text(version ?? "未标记版本").font(.caption) }
                    if app.externalInstallations.updates[record.id] == true { HubBadge(title: "有更新", tone: .warning) }
                    Toggle("自动更新", isOn: Binding(get: { record.automaticUpdates }, set: { enabled in
                        Task { await app.externalInstallations.setAutomaticUpdates(record, enabled: enabled) }
                    })).disabled(app.externalInstallations.isBusy || !app.externalInstallations.mayManage(record))
                }
                Text(record.installedURL.appendingPathComponent("SKILL.md").path).font(.caption.monospaced()).textSelection(.enabled)
                if let central = record.centralEntityURL {
                    Text("中央实体 " + central.path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
                checkoutLine
                if app.externalInstallations.metadataSync.isPending(record.id) {
                    Text(ExternalReferenceSyncModel.pendingMessage).font(.callout)
                    Button("重试同步引用元数据") { Task { await app.externalInstallations.metadataSync.retry(record.id); await app.externalInstallations.refresh() } }
                        .disabled(!app.externalInstallations.metadataSync.canRetry(record.id))
                    if let error = app.externalInstallations.metadataSync.failures[record.id] { HubErrorBanner(failure: error) }
                }
                if plugin == nil { Text("来源插件未安装或未启用，仍可核验或安全卸载。").font(.caption).foregroundStyle(.secondary) }
                if let failure { HubErrorBanner(failure: failure) }
                HStack {
                    Button("检查更新") { Task { await checkUpdate() } }
                        .disabled(plugin == nil || isFetching || app.externalInstallations.isBusy
                            || app.externalInstallations.isCheckingUpdates || !app.externalInstallations.mayManage(record))
                    Button(isFetching ? "获取中…" : "更新…") { Task { await fetchUpdate() } }
                        .disabled(plugin == nil || isFetching || app.externalInstallations.isBusy
                            || !app.externalInstallations.mayManage(record))
                    Button(copiedSkillPath ? "已复制" : "复制 SKILL.md") {
                        pasteCopiedText(record.installedURL.appendingPathComponent("SKILL.md").path)
                        copiedSkillPath = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            copiedSkillPath = false
                        }
                    }
                    Button("在 Finder 显示") { NSWorkspace.shared.activateFileViewerSelecting([record.installedURL]) }
                    Spacer()
                    Button("卸载…", role: .destructive) { confirmsRemoval = true }
                        .disabled(isFetching || app.externalInstallations.isBusy
                            || !app.externalInstallations.mayManage(record))
                }
            }.padding(8)
        }
        .confirmationDialog("卸载此 Mac 的 Skill？仅移除未被外部修改的受管文件。", isPresented: $confirmsRemoval) {
            Button("卸载", role: .destructive) { Task { await app.externalInstallations.uninstall(record) } }
        }
        .sheet(isPresented: Binding(get: { preview != nil }, set: { if !$0 { preview?.cleanup(); preview = nil } })) {
            if let plugin, let preview { ExternalSkillInstallationSheet(app: app, plugin: plugin, preview: preview, existing: record) }
        }
        .onDisappear { preview?.cleanup(); preview = nil }
    }

    @ViewBuilder private var checkoutLine: some View {
        if let pluginID = record.externalPluginID,
           let checkouts = app.externalInstallations.checkouts,
           case .externalPlugin(_, let externalID, _, _, _, _) = record.origin {
            let revision = app.externalInstallations.checkoutRevision
            let owned = checkouts.record(pluginID: pluginID, externalID: externalID)
            let predicted = owned?.markdownURL ?? checkouts.markdownURL(pluginID: pluginID, slug: record.slug)
            if let predicted {
                HStack(spacing: 8) {
                    Text(abbreviatedHomePath(predicted.path))
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(predicted.path)
                    Button(copiedCheckoutPath ? "已复制检出" : "复制检出 SKILL.md") {
                        pasteCopiedText(predicted.path)
                        copiedCheckoutPath = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            copiedCheckoutPath = false
                        }
                    }
                    .disabled(owned == nil)
                }
                .id(revision)
                Text("这是 ~/.agent-hub 检出，跟随插件市场的最新版。上面一行是安装到 Agent 的文件。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let key = checkoutMessageKey, let message = app.externalInstallations.checkoutMessages[key] {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var checkoutMessageKey: String? {
        guard let pluginID = record.externalPluginID,
              case .externalPlugin(_, let externalID, _, _, _, _) = record.origin else { return nil }
        return pluginID + "\n" + externalID
    }
    private func checkUpdate() async {
        guard let plugin else { return }
        do {
            let provider = try await app.plugins.services.provider(plugin.id)
            await app.externalInstallations.checkUpdate(record: record, provider: provider, manifest: plugin.manifest)
        } catch { failure = HubFailureMap.present(error) }
    }
    private func fetchUpdate() async {
        guard let plugin, case .externalPlugin(_, let id, let name, _, _, _) = record.origin else { return }
        let activityID = "external-update-preview-" + UUID().uuidString
        isFetching = true; failure = nil
        app.updateExternalSourceActivity(id: activityID, activity: .init(
            id: activityID, title: record.assetName, detail: "正在获取外部来源更新包", stage: .downloading
        ))
        defer {
            isFetching = false
            app.updateExternalSourceActivity(id: activityID, activity: nil)
        }
        do {
            preview = try await ExternalSourceServices(pluginID: plugin.id, provider: app.plugins.services.provider)
                .fetch(.init(externalId: id, slug: record.slug, name: name, title: record.assetName))
        } catch { failure = HubFailureMap.present(error) }
    }
}
