import AgentHubCore
import AgentHubUI
import AppKit
import SwiftUI

/// Managed records and the two inventory projections remain local, even when the cloud is unavailable.
struct InstalledAssetsView: View {
    @Environment(\.hubPalette) private var palette
    var model: AppModel
    var inventory: LocalInventoryModel
    var initialAgentView = false
    var openLibrary: () -> Void
    @State private var view = InstalledViewMode.managed
    @State private var query = ""
    @State private var product = "all"
    @State private var scope = "all"

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("已安装").font(.title2.weight(.semibold))
                Spacer()
                Picker("查看", selection: $view) {
                    Text("Agent Hub 安装").tag(InstalledViewMode.managed)
                    Text("本机全部").tag(InstalledViewMode.local)
                    Text("按 Agent").tag(InstalledViewMode.agents)
                }.pickerStyle(.segmented).frame(maxWidth: 450)
            }.padding(16).background(palette.surface)
            Divider()
            if view == .managed { managedContent }
            else {
                LocalInventoryView(inventory: inventory, agentView: view == .agents,
                    navigate: { view = $0 ? .agents : .local })
            }
        }
        .background(palette.background)
        .task { view = initialAgentView ? .agents : .managed; await model.installations.refreshRecords() }
        .onChange(of: initialAgentView) { _, value in view = value ? .agents : .managed }
    }

    private var managedContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                TextField("搜索已安装资产或项目", text: $query).textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 360)
                Picker("Agent", selection: $product) {
                    Text("所有 Agent").tag("all")
                    ForEach(LocalAgentProduct.allCases, id: \.self) { Text($0.displayName).tag($0.rawValue) }
                }.frame(maxWidth: 170)
                Picker("范围", selection: $scope) {
                    Text("所有范围").tag("all")
                    Text("全局").tag("global")
                    Text("项目").tag("project")
                }.frame(maxWidth: 160)
                Spacer()
                Button("检查更新") { Task { await model.installations.checkForUpdates() } }
                    .disabled(!model.session.authenticated || model.installations.isBusy)
            }.padding(16)
            if !model.installations.status.isEmpty {
                HStack {
                    if model.installations.isBusy { ProgressView().controlSize(.small) }
                    Text(model.installations.status).font(.callout)
                }.padding(.horizontal, 16).padding(.bottom, 10)
            }
            if let failure = model.installations.failure {
                HubErrorBanner(failure: failure).padding(.horizontal, 16).padding(.bottom, 10)
            }
            if model.installations.records.isEmpty {
                HubEmptyState(systemImage: "arrow.down.to.line", title: "从资产库安装到此 Mac",
                    message: "选择资产、Agent 和全局或项目范围。手工及其他工具安装的资产可在“本机全部”查看。") {
                    Button("打开资产库", action: openLibrary)
                        .buttonStyle(HubActionButtonStyle(role: .primary))
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(filteredRecords) { record in
                            VStack(alignment: .leading, spacing: 6) {
                                ManagedInstallationRow(record: record, installations: model.installations)
                                Button("查看本机读取入口") {
                                    Task {
                                        await inventory.refresh()
                                        inventory.query = ""; inventory.projectFilter = "all"
                                        inventory.kindFilter = "all"; inventory.sourceFilter = "all"
                                        inventory.statusFilter = "all"; inventory.selectedProfileID = nil
                                        guard let instance = inventory.snapshot?.instances.first(where: {
                                            $0.entityURL.standardizedFileURL.path == record.entityURL.standardizedFileURL.path
                                        }) else { view = .local; return }
                                        inventory.selectAsset(id: instance.assetID, instanceID: instance.id)
                                        view = .local
                                    }
                                }.buttonStyle(.link).font(.caption).padding(.horizontal, 16)
                            }.padding(.vertical, 12)
                            Divider()
                        }
                        if filteredRecords.isEmpty {
                            Text("没有匹配的安装记录。").foregroundStyle(palette.secondaryText).padding(20)
                        }
                    }
                }
                Text("安装记录来自此 Mac；文件状态以最近一次检查为准。")
                    .font(.caption).foregroundStyle(palette.secondaryText).padding(12)
            }
        }
    }

    private var filteredRecords: [ManagedInstallationRecord] {
        model.installations.records.filter { record in
            (product == "all" || record.product.rawValue == product) &&
            (scope == "all" || (scope == "global" ? record.projectDirectory == nil : record.projectDirectory != nil)) &&
            (query.isEmpty || record.assetName.localizedCaseInsensitiveContains(query) ||
                record.entityURL.path.localizedCaseInsensitiveContains(query))
        }
    }
}

private enum InstalledViewMode { case managed, local, agents }

struct ManagedInstallationRow: View {
    @Environment(\.hubPalette) private var palette
    var record: ManagedInstallationRecord
    var installations: InstallationModel

    private var localState: InstallationLocalState { installations.localStates[record.id] ?? .unknown }
    private var localStateTitle: String {
        switch localState {
        case .present: "文件已确认"
        case .modified: "本机有修改"
        case .missing: "文件缺失"
        case .unreadable: "无法读取"
        case .unknown: "待检查"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(record.assetName).font(.headline)
                        Text(localStateTitle).font(.caption)
                            .foregroundStyle(localState == .present ? palette.success : palette.warning)
                    }
                    Text("\(record.product.displayName) · \(record.projectDirectory.map { "项目：" + $0.lastPathComponent } ?? "全局")")
                        .font(.callout).foregroundStyle(palette.secondaryText)
                }
                Spacer()
                Toggle("自动更新", isOn: SwiftUI.Binding(
                    get: { record.automaticUpdates },
                    set: { enabled in Task { await installations.setAutomaticUpdates(recordID: record.id, enabled: enabled) } }
                )).toggleStyle(.switch).controlSize(.small)
                    .disabled(installations.isBusy || !installations.canManage(record: record))
                    .frame(maxWidth: 140)
            }
            HStack(spacing: 12) {
                Text("版本 \(record.revisionID.prefix(8))")
                Text(record.automaticUpdates ? "跟随新版本" : "固定版本")
                if let status = installations.recordStatuses[record.id] { Text(status) }
            }.font(.caption).foregroundStyle(palette.secondaryText)
            HStack {
                Text(record.entityURL.path).font(.caption).textSelection(.enabled)
                Spacer()
                Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([record.entityURL]) }
                    .buttonStyle(.link).font(.caption)
            }
        }.padding(.horizontal, 16)
    }
}
