import AgentHubCore
import AgentHubUI
import AppKit
import SwiftUI

/// Managed records and the two inventory projections remain local, even when the cloud is unavailable.
struct InstalledAssetsView: View {
    @Environment(\.hubPalette) private var palette
    @Environment(\.hubTitlebarLeadingInset) private var titlebarLeadingInset
    var model: AppModel
    var inventory: LocalInventoryModel
    var initialAgentView = false
    var showsSidebar = true
    var onToggleSidebar: (() -> Void)? = nil
    var openLibrary: () -> Void
    var onSelectAgentView: ((Bool) -> Void)? = nil
    @State private var view = InstalledViewMode.managed
    @State private var query = ""
    @State private var product = "all"
    @State private var scope = "all"

    var body: some View {
        VStack(spacing: 0) {
            topHeader
            HubDivider()
            if view == .managed {
                managedContent
            } else {
                LocalInventoryView(
                    inventory: inventory,
                    agentView: view == .agents,
                    navigate: { view = $0 ? .agents : .local }
                )
            }
        }
        .background(palette.background)
        .task {
            view = initialAgentView ? .agents : .managed
            await model.installations.refreshRecords()
            await model.externalInstallations.refresh()
            await inventory.refreshIfNeeded()
        }
        .onChange(of: initialAgentView) { _, value in
            if value, view != .agents {
                view = .agents
            } else if !value, view == .agents {
                view = .managed
            }
        }
        .onChange(of: view) { _, newValue in
            onSelectAgentView?(newValue == .agents)
        }
    }

    private var topHeader: some View {
        HStack(alignment: .center, spacing: 12) {
            if !showsSidebar, let onToggleSidebar {
                Button(action: onToggleSidebar) {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 13.5, weight: .medium))
                }
                .buttonStyle(HubToolbarButtonStyle())
                .help("显示侧边栏")
                .accessibilityLabel("显示或隐藏 Source List")
            }

            HStack(spacing: 10) {
                HubKindIcon(
                    systemImage: view == .agents ? "cpu" : "internaldrive",
                    tint: view == .managed ? palette.success : (view == .agents ? palette.info : palette.accent),
                    surface: view == .managed ? palette.successSurface : (view == .agents ? palette.infoSurface : palette.selection),
                    size: 30
                )
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(headerTitle)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(palette.text)
                    Text(headerSubtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            HubPillTabs(
                selection: $view,
                items: [
                    ("Agent Hub 托管", .managed, allRecords.count, "checkmark.seal"),
                    ("本机全部", .local, inventory.snapshot?.assets.count, "macbook"),
                    ("按 Agent", .agents, inventory.profiles.count, "cpu"),
                ]
            )
        }
        .padding(.leading, showsSidebar ? 20 : (titlebarLeadingInset > 0 ? titlebarLeadingInset : 14))
        .padding(.trailing, 20)
        .frame(height: HubLayout.topBarHeight)
        .background {
            ZStack {
                palette.surface
                HubWindowDragArea()
            }
        }
    }

    private var headerTitle: String {
        switch view {
        case .managed: "已安装"
        case .local: "此 Mac 全部资产"
        case .agents: "按 Agent 查看"
        }
    }

    private var headerSubtitle: String {
        switch view {
        case .managed: "由 Agent Hub 校验安装并跟踪更新的本机资产"
        case .local: "统一盘点本机各 Agent 目录中的托管与手工资产"
        case .agents: "按 Claude、Codex、Grok、Antigravity 配置目录检查读取入口"
        }
    }

    // MARK: - Managed Installations Tab

    private var allRecords: [ManagedInstallationRecord] { model.installations.records + model.externalInstallations.records }

    private var managedContent: some View {
        let records = allRecords
        let autoUpdateCount = records.filter(\.automaticUpdates).count
        let coveredProducts = Set(records.map(\.product))
        let attentionCount = records.filter {
            if let external = model.externalInstallations.integrity[$0.id] { return external != .intact }
            let state = model.installations.localStates[$0.id] ?? .unknown
            return state == .modified || state == .missing || state == .unreadable
        }.count

        return VStack(alignment: .leading, spacing: 0) {
            if let waiting = model.externalInstallations.waitingStatus {
                HubWaitingStatusView(message: waiting).padding(.horizontal, 20).padding(.top, 12)
            } else if let failure = model.externalInstallations.failure, failure.code == "INSTALLATION_BUSY" {
                HubWaitingStatusView(message: failure.message).padding(.horizontal, 20).padding(.top, 12)
            }
            if let failure = model.externalInstallations.failure, failure.code != "INSTALLATION_BUSY" {
                HubErrorBanner(failure: failure).padding(.horizontal, 20).padding(.top, 12)
            }
            transientFeedbackRow
            if !records.isEmpty {
                // KPI summary strip
                HStack(spacing: 12) {
                    HubMetricCard(
                        title: "托管安装",
                        value: "\(records.count)",
                        subtitle: "全局 \(globalRecords.count) · 项目 \(projectRecords.count)",
                        systemImage: "arrow.down.to.line.compact",
                        tint: palette.accent
                    )
                    HubMetricCard(
                        title: "自动更新",
                        value: "\(autoUpdateCount)",
                        subtitle: autoUpdateCount == records.count ? "全部跟随最新" : "固定版本 \(records.count - autoUpdateCount) 项",
                        systemImage: "arrow.triangle.2.circlepath",
                        tint: palette.info
                    )
                    HubMetricCard(
                        title: "覆盖 Agent",
                        value: "\(coveredProducts.count)",
                        subtitle: coveredProducts.map(\.displayName).sorted().joined(separator: " · "),
                        systemImage: "cpu",
                        tint: palette.kindTint(.skill)
                    )
                    HubMetricCard(
                        title: "文件状态",
                        value: attentionCount == 0 ? "正常" : "\(attentionCount) 项异常",
                        subtitle: attentionCount == 0 ? "本机校验一致" : "需要查看本机改动或缺失",
                        systemImage: attentionCount == 0 ? "checkmark.shield.fill" : "exclamationmark.triangle.fill",
                        tint: attentionCount == 0 ? palette.success : palette.warning
                    )
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 12)

                // Filter & Actions Bar
                HStack(spacing: 10) {
                    HubSearchField(placeholder: "搜索资产名称、项目或路径…", text: $query)
                        .frame(maxWidth: 280)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            HubFilterChip(
                                title: "全部 Agent",
                                isSelected: product == "all",
                                count: records.count
                            ) { product = "all" }

                            ForEach(LocalAgentProduct.allCases, id: \.self) { agent in
                                let count = records.filter { $0.product == agent }.count
                                HubFilterChip(
                                    title: agent.displayName,
                                    isSelected: product == agent.rawValue,
                                    agentProduct: agent,
                                    count: count > 0 ? count : nil
                                ) { product = agent.rawValue }
                            }
                        }
                    }

                    Spacer(minLength: 6)

                    HStack(spacing: 4) {
                        scopeFilterButton("全部", value: "all")
                        scopeFilterButton("全局", value: "global")
                        scopeFilterButton("项目", value: "project")
                    }
                    .padding(3)
                    .background(palette.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(palette.separator, lineWidth: 1)
                    }

                    HubAction(
                        title: model.installations.isBusy ? "检查中…" : "检查更新",
                        label: "检查已安装资产更新",
                        enabled: model.session.authenticated && !model.installations.isBusy,
                        role: .secondary,
                        systemImage: "arrow.triangle.2.circlepath"
                    ) {
                        Task { await model.installations.checkForUpdates(reportSuccess: true) }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 12)

                HubDivider()
            }

            if let waiting = model.installations.waitingStatus {
                HubWaitingStatusView(message: waiting)
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
            } else if let failure = model.installations.failure, failure.code == "BUSY" {
                HubWaitingStatusView(message: failure.message)
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
            }

            if let failure = model.installations.failure, failure.code != "BUSY" {
                HubErrorBanner(failure: failure)
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
            }

            if records.isEmpty {
                HubEmptyState(
                    systemImage: "arrow.down.to.line.circle",
                    title: "尚未通过 Agent Hub 安装资产",
                    message: "前往资产库选择一个 Skill，指定 Claude、Codex、Grok 或 Antigravity 及全局或项目范围即可安装。手工安装的其他本机资产可在上方「本机全部」查看。"
                ) {
                    HStack(spacing: 10) {
                        HubAction(title: "前往 Skill 资产库", label: "打开 Skill 资产库", systemImage: "sparkles") {
                            openLibrary()
                        }
                        HubAction(title: "查看本机全部资产", label: "切换到本机全部视图", role: .secondary, systemImage: "macbook") {
                            view = .local
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredRecords.isEmpty {
                HubEmptyState(
                    systemImage: "magnifyingglass",
                    title: "没有匹配的安装记录",
                    message: "调整搜索关键词、Agent 或范围筛选以查看其他已安装资产。"
                ) {
                    HubAction(title: "重置筛选", label: "清除所有筛选条件", role: .secondary) {
                        query = ""
                        product = "all"
                        scope = "all"
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        let globalFiltered = filteredRecords.filter { $0.projectDirectory == nil }
                        let projectFiltered = filteredRecords.filter { $0.projectDirectory != nil }

                        if !globalFiltered.isEmpty {
                            installationGroup(
                                title: "全局安装",
                                subtitle: "对当前 macOS 用户的所有会话可见",
                                systemImage: "globe",
                                tint: palette.info,
                                records: globalFiltered
                            )
                        }

                        if !projectFiltered.isEmpty {
                            installationGroup(
                                title: "项目安装",
                                subtitle: "仅作用于指定项目目录",
                                systemImage: "folder.fill",
                                tint: palette.warning,
                                records: projectFiltered
                            )
                        }
                    }
                    .padding(20)
                }
            }
        }
    }

    @ViewBuilder private var transientFeedbackRow: some View {
        let cloudSuccess = model.installations.successStatus
        let externalSuccess = model.externalInstallations.successStatus
        if cloudSuccess != nil || externalSuccess != nil {
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                if let cloudSuccess {
                    HubSuccessStatusPill(message: cloudSuccess.message)
                }
                if let externalSuccess {
                    HubSuccessStatusPill(message: externalSuccess.message)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .transition(.opacity)
        }
    }

    private func installationGroup(
        title: String,
        subtitle: String,
        systemImage: String,
        tint: Color,
        records: [ManagedInstallationRecord]
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(palette.text)
                Text("\(records.count)")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 1.5)
                    .background(tint.opacity(palette.isDark ? 0.18 : 0.12), in: Capsule())
                Text("· \(subtitle)")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.tertiaryText)
                Spacer()
            }

            VStack(spacing: 10) {
                ForEach(records) { record in
                    if record.externalPluginID != nil {
                        ExternalInstalledSkillRow(app: model, record: record)
                    } else { ManagedInstallationRow(
                        record: record,
                        installations: model.installations,
                        openLocalEntry: {
                            openLocalInventoryEntry(for: record)
                        }
                    ) }
                }
            }
        }
    }

    private func scopeFilterButton(_ title: String, value: String) -> some View {
        let selected = scope == value
        return Button {
            scope = value
        } label: {
            Text(title)
                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? palette.text : palette.secondaryText)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(selected ? palette.elevatedSurface : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func openLocalInventoryEntry(for record: ManagedInstallationRecord) {
        Task {
            await inventory.refresh()
            inventory.query = ""
            inventory.projectFilter = "all"
            inventory.kindFilter = "all"
            inventory.sourceFilter = "all"
            inventory.statusFilter = "all"
            inventory.selectedProfileID = nil
            guard let instance = inventory.snapshot?.instances.first(where: {
                $0.entityURL.standardizedFileURL.path == record.entityURL.standardizedFileURL.path
            }) else {
                view = .local
                return
            }
            inventory.selectAsset(id: instance.assetID, instanceID: instance.id)
            view = .local
        }
    }

    private var globalRecords: [ManagedInstallationRecord] {
        allRecords.filter { $0.projectDirectory == nil }
    }

    private var projectRecords: [ManagedInstallationRecord] {
        allRecords.filter { $0.projectDirectory != nil }
    }

    private var filteredRecords: [ManagedInstallationRecord] {
        allRecords.filter { record in
            (product == "all" || record.product.rawValue == product) &&
            (scope == "all" || (scope == "global" ? record.projectDirectory == nil : record.projectDirectory != nil)) &&
            (query.isEmpty || record.assetName.localizedCaseInsensitiveContains(query) ||
                record.entityURL.path.localizedCaseInsensitiveContains(query) ||
                (record.projectDirectory?.lastPathComponent.localizedCaseInsensitiveContains(query) ?? false))
        }
    }
}

private enum InstalledViewMode { case managed, local, agents }

/// Elevated card representing one managed installation on this Mac.
struct ManagedInstallationRow: View {
    @Environment(\.hubPalette) private var palette
    @State private var copiedPath = false
    var record: ManagedInstallationRecord
    var installations: InstallationModel
    var openLocalEntry: (() -> Void)? = nil

    private var localState: InstallationLocalState { installations.localStates[record.id] ?? .unknown }

    private var localStateInfo: (title: String, tone: HubBadgeTone, symbol: String) {
        switch localState {
        case .present: ("文件已确认", .success, "checkmark.circle.fill")
        case .modified: ("本机有修改", .warning, "pencil.circle.fill")
        case .missing: ("文件缺失", .error, "exclamationmark.triangle.fill")
        case .unreadable: ("无法读取", .error, "lock.slash.fill")
        case .unknown: ("待检查", .neutral, "questionmark.circle")
        }
    }

    var body: some View {
        let state = localStateInfo
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .top, spacing: 12) {
                HubAgentIconTile(product: record.product, size: 36)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(record.assetName)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.text)
                        HubBadge(title: state.title, tone: state.tone, systemImage: state.symbol)
                    }

                    HStack(spacing: 6) {
                        HubAgentChip(product: record.product, compact: true)
                        HubScopeChip(projectName: record.projectDirectory?.lastPathComponent)
                        HubBadge(
                            title: "v \(record.revisionID.prefix(8))",
                            tone: .neutral,
                            showsDot: false
                        )
                        HubBadge(
                            title: record.automaticUpdates ? "跟随新版本" : "固定版本",
                            tone: record.automaticUpdates ? .info : .neutral,
                            systemImage: record.automaticUpdates ? "arrow.triangle.2.circlepath" : "pin.fill"
                        )
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 8) {
                    Text("自动更新")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                    Toggle("自动更新", isOn: SwiftUI.Binding(
                        get: { record.automaticUpdates },
                        set: { enabled in Task { await installations.setAutomaticUpdates(recordID: record.id, enabled: enabled) } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(installations.isUserOperationInProgress || !installations.canManage(record: record))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(palette.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if let status = installations.recordStatuses[record.id], !status.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.info)
                    Text(status)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.secondaryText)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.infoSurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }

            // Path & quick actions bar
            HStack(spacing: 10) {
                Image(systemName: "folder")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.tertiaryText)
                VStack(alignment: .leading, spacing: 2) {
                    Text(abbreviatedHomePath(record.entityURL.appendingPathComponent("SKILL.md").path))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(record.entityURL.appendingPathComponent("SKILL.md").path)
                    if let central = record.centralEntityURL {
                        Text("中央实体 " + abbreviatedHomePath(central.path))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(palette.tertiaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .help(central.path)
                    }
                }

                Spacer(minLength: 8)

                Button {
                    pasteCopiedText(record.entityURL.appendingPathComponent("SKILL.md").path)
                    copiedPath = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copiedPath = false
                    }
                } label: {
                    Label(copiedPath ? "已复制" : "复制 SKILL.md", systemImage: copiedPath ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(copiedPath ? palette.success : palette.secondaryText)
                }
                .buttonStyle(.plain)

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([record.entityURL])
                } label: {
                    Label("Finder", systemImage: "arrow.up.forward.square")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                }
                .buttonStyle(.plain)

                if let openLocalEntry {
                    Button(action: openLocalEntry) {
                        Label("读取入口", systemImage: "scope")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(palette.accent)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(palette.field, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(palette.separator.opacity(0.8), lineWidth: 1)
            }
        }
        .padding(14)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(palette.separator, lineWidth: 1)
        }
    }
}
