import AgentHubCore
import AgentHubUI
import AppKit
import SwiftUI

/// Both destinations consume the exact same immutable Core snapshot.
struct LocalInventoryView: View {
    @Environment(\.hubPalette) private var palette
    @Bindable var inventory: LocalInventoryModel
    var agentView: Bool
    var navigate: (Bool) -> Void
    @FocusState private var searching: Bool
    @State private var showsCoverage = false

    var body: some View {
        VStack(spacing: 0) {
            statusAndActionsStrip
            HubDivider(opacity: 0.75)
            filtersBar
            HubDivider()

            if let failure = inventory.failure {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(palette.warning)
                    Text(failure)
                        .font(.callout)
                        .foregroundStyle(palette.text)
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 9)
                .background(palette.warningSurface)
                .overlay(alignment: .bottom) { HubDivider() }
            }

            if agentView {
                agentContent
            } else {
                assetContent
            }
        }
        .background(palette.background)
        .sheet(isPresented: $inventory.presentsAuthorization) { InventoryAuthorizationView(inventory: inventory) }
        .sheet(isPresented: $showsCoverage) { coverageView }
        .task { await inventory.refreshIfNeeded() }
        .onChange(of: inventory.searchFocusRequest) { _, _ in searching = true }
    }

    private var statusAndActionsStrip: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                if inventory.isScanning {
                    ProgressView().controlSize(.small)
                    if let progress = inventory.scanProgress {
                        Text("正在检查 \(progress.completed)/\(progress.total) 个范围")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.text)
                    } else {
                        Text("正在扫描本机资产…")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.text)
                    }
                    if let rootID = inventory.activeRootID,
                       let root = inventory.roots.first(where: { $0.id == rootID }) {
                        Text(abbreviatedHomePath(root.directory.path))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(palette.tertiaryText)
                            .lineLimit(1)
                    }
                } else {
                    HubBadge(title: inventory.coverageSummary, tone: .neutral, systemImage: "checkmark.circle")
                    if let date = inventory.snapshot?.createdAt {
                        Text("更新于 \(date.formatted(date: .omitted, time: .shortened))")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.tertiaryText)
                    }
                }
            }

            Spacer(minLength: 8)

            if inventory.isScanning {
                HubAction(title: "取消扫描", label: "取消本机扫描", role: .secondary) {
                    inventory.cancel()
                }
            } else {
                HubAction(title: "刷新盘点", label: "刷新本机资产", role: .secondary, systemImage: "arrow.clockwise") {
                    Task { await inventory.refresh() }
                }
            }
            HubAction(title: "发现设置…", label: "打开本机发现设置", role: .secondary, systemImage: "slider.horizontal.3") {
                inventory.presentsAuthorization = true
            }
            Button {
                showsCoverage = true
            } label: {
                Image(systemName: "info.circle")
                    .font(.system(size: 13.5))
            }
            .buttonStyle(HubToolbarButtonStyle())
            .help("扫描范围、覆盖状态与入口异常")
            .accessibilityLabel("查看扫描诊断")
        }
        .padding(.horizontal, 20)
        .frame(height: HubLayout.subBarHeight)
        .background(palette.background)
    }

    private var filtersBar: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.tertiaryText)
                    TextField("搜索名称、说明、路径或 Agent…", text: $inventory.query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .focused($searching)
                        .accessibilityLabel("搜索本机资产")
                    if !inventory.query.isEmpty {
                        Button { inventory.query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.tertiaryText)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .frame(minWidth: 220, maxWidth: 320, minHeight: 30, maxHeight: 30)
                .background(palette.field, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(searching ? palette.focus : palette.separator, lineWidth: 1)
                }

                // Semantic kind filter chips
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        HubFilterChip(title: "全部类型", isSelected: inventory.kindFilter == "all") {
                            inventory.kindFilter = "all"
                        }
                        ForEach(LocalAssetKind.allCases, id: \.self) { kind in
                            HubFilterChip(
                                title: localKindTitle(kind),
                                isSelected: inventory.kindFilter == kind.rawValue,
                                dotColor: palette.localKindTint(kind)
                            ) {
                                inventory.kindFilter = kind.rawValue
                            }
                        }
                    }
                }

                Spacer(minLength: 4)

                Picker("范围", selection: $inventory.projectFilter) {
                    Text("所有范围").tag("all")
                    Text("全局").tag("global")
                    ForEach(inventory.projects) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .buttonStyle(.automatic)
                .controlSize(.small)
                .frame(maxWidth: 150)
            }

            if !agentView {
                HStack(spacing: 10) {
                    Picker("Agent", selection: $inventory.selectedProfileID) {
                        Text("全部 Agent").tag(String?.none)
                        ForEach(inventory.profiles) { Text($0.label).tag(Optional($0.id)) }
                    }
                    .pickerStyle(.menu)
                    .buttonStyle(.automatic)
                    .controlSize(.small)
                    .frame(maxWidth: 210)

                    Picker("来源", selection: $inventory.sourceFilter) {
                        Text("所有来源").tag("all")
                        ForEach(inventory.sourceOptions, id: \.self) { Text($0).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .buttonStyle(.automatic)
                    .controlSize(.small)
                    .frame(maxWidth: 200)

                    Picker("状态", selection: $inventory.statusFilter) {
                        Text("全部状态").tag("all")
                        Text("存在问题").tag("issues")
                        Text("待重新确认").tag("stale")
                        Text("同名独立副本").tag("duplicate")
                    }
                    .pickerStyle(.menu)
                    .buttonStyle(.automatic)
                    .controlSize(.small)
                    .frame(maxWidth: 170)

                    Spacer()

                    Text("\(inventory.filteredAssets.count) 项匹配")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.tertiaryText)
                }
            } else if inventory.projectFilter == "all" {
                Text("当前汇总各项目及全局读取入口；不代表单次 Agent 会话同时加载全部项目。")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.tertiaryText)
            } else if inventory.projectFilter != "global" {
                Text("包含所选项目及全局候选；未确认覆盖优先级时保留全部读取入口。")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.tertiaryText)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(palette.surface.opacity(0.65))
    }

    // MARK: - Local Assets Split View

    private var assetContent: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 0) {
                if inventory.filteredAssets.isEmpty, inventory.unmatchedInstallationRecords.isEmpty {
                    HubEmptyState(
                        systemImage: inventory.isScanning ? "magnifyingglass" : "macbook",
                        title: inventory.isScanning ? "正在读取本机资产…" : "没有匹配的本机资产",
                        message: inventory.isScanning
                            ? "正在自动核验已知 Agent 位置和本机安装记录。"
                            : "可调整筛选条件或查看诊断；自定义位置可在「发现设置」中补充。"
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 10) {
                                if !inventory.unmatchedInstallationRecords.isEmpty {
                                    Text("历史安装记录（文件缺失或待核验）")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(palette.secondaryText)
                                        .padding(.top, 2)

                                    ForEach(inventory.unmatchedInstallationRecords) { record in
                                        let rowID = "history:" + record.id
                                        let isSelected = inventory.selectedAssetID == rowID
                                        Button {
                                            inventory.selectedAssetID = rowID
                                        } label: {
                                            VStack(alignment: .leading, spacing: 6) {
                                                HStack {
                                                    Image(systemName: "exclamationmark.triangle.fill")
                                                        .foregroundStyle(palette.warning)
                                                    Text(record.entryURL.lastPathComponent)
                                                        .font(.system(size: 13, weight: .semibold))
                                                        .foregroundStyle(palette.text)
                                                    Spacer()
                                                    HubBadge(
                                                        title: record.state == .missing ? "文件缺失" : "待核验",
                                                        tone: .warning
                                                    )
                                                }
                                                Text(abbreviatedHomePath(record.entryURL.path))
                                                    .font(.system(size: 11.5, design: .monospaced))
                                                    .foregroundStyle(palette.secondaryText)
                                                Text(record.message)
                                                    .font(.caption)
                                                    .foregroundStyle(palette.tertiaryText)
                                            }
                                            .padding(12)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .background(palette.warningSurface.opacity(0.55), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                            .overlay {
                                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                                    .stroke(isSelected ? palette.warning : palette.warning.opacity(0.3), lineWidth: isSelected ? 1.5 : 1)
                                            }
                                            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                                        }
                                        .buttonStyle(.plain)
                                        .id(rowID)
                                    }
                                }

                                ForEach(inventory.filteredAssets) { asset in
                                    InventoryAssetRow(
                                        asset: asset,
                                        inventory: inventory,
                                        isSelected: inventory.selectedAssetID == asset.id,
                                        onSelect: {
                                            inventory.selectedAssetID = asset.id
                                        },
                                        openAgent: { exposure in
                                            inventory.showAgent(for: exposure)
                                            navigate(true)
                                        }
                                    )
                                    .id(asset.id)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 14)
                        }
                        .accessibilityLabel("本机资产列表")
                        .onAppear { if let id = inventory.selectedAssetID { proxy.scrollTo(id, anchor: .center) } }
                        .onChange(of: inventory.selectedAssetID) { _, id in if let id { proxy.scrollTo(id, anchor: .center) } }
                    }
                }
            }
            .frame(minWidth: 500, maxWidth: .infinity)
            .background(palette.background)

            InstalledAssetDetailView(
                inventory: inventory,
                openAgent: { exposure in
                    inventory.showAgent(for: exposure)
                    navigate(true)
                }
            )
            .frame(minWidth: 330, idealWidth: 380, maxWidth: 460)
        }
    }

    // MARK: - By Agent View

    private var agentContent: some View {
        HSplitView {
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(inventory.profiles) { profile in
                        AgentProfileRow(
                            profile: profile,
                            inventory: inventory,
                            isSelected: inventory.selectedProfileID == profile.id,
                            onSelect: {
                                inventory.selectedProfileID = profile.id
                            }
                        )
                    }
                }
                .padding(12)
            }
            .background(palette.source)
            .frame(minWidth: 245, idealWidth: 270, maxWidth: 320)
            .accessibilityLabel("本机 Agent Profiles")

            VStack(alignment: .leading, spacing: 0) {
                if let profile = inventory.selectedProfile {
                    HStack(spacing: 12) {
                        HubAgentIconTile(product: profile.product, size: 36)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text(profile.label)
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundStyle(palette.text)
                                HubBadge(
                                    title: "版本 \(profile.version ?? "未知")",
                                    tone: .neutral,
                                    showsDot: false
                                )
                            }
                            Text(abbreviatedHomePath(profile.configurationRoot.path))
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(palette.secondaryText)
                        }
                        Spacer()
                        HubBadge(title: "\(inventory.agentExposures.count) 个入口", tone: .info)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                    .background(palette.surface)

                    HubDivider()

                    if inventory.agentExposures.isEmpty {
                        HubEmptyState(
                            systemImage: "cpu",
                            title: "没有匹配的读取入口",
                            message: "已自动检查该 Agent 的已知目录；可在「发现设置」中补充自定义路径。"
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVStack(spacing: 10) {
                                    ForEach(inventory.agentExposures) { exposure in
                                        AgentExposureRow(
                                            exposure: exposure,
                                            index: inventory.index,
                                            isSelected: inventory.selectedExposureID == exposure.id,
                                            onSelect: {
                                                inventory.selectedExposureID = exposure.id
                                            },
                                            openAsset: {
                                                inventory.showAsset(for: exposure)
                                                navigate(false)
                                            }
                                        )
                                        .id(exposure.id)
                                    }
                                }
                                .padding(.horizontal, 18)
                                .padding(.vertical, 14)
                            }
                            .accessibilityLabel("Agent 资产与入口列表")
                            .onAppear { if let id = inventory.selectedExposureID { proxy.scrollTo(id, anchor: .center) } }
                            .onChange(of: inventory.selectedExposureID) { _, id in if let id { proxy.scrollTo(id, anchor: .center) } }
                        }
                    }
                } else {
                    HubEmptyState(
                        systemImage: "cpu",
                        title: "选择一个 Agent Profile",
                        message: "从左侧选择 Claude、Codex、Grok 或 Antigravity 配置，查看其读取入口与实体映射。"
                    )
                }
            }
            .frame(minWidth: 500, maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.background)
        }
    }

    // MARK: - Coverage Diagnostics Sheet

    private var coverageView: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("扫描范围与诊断")
                        .font(.title3.weight(.bold))
                    Text("\(inventory.coverageSummary) · 每个目录独立检查，并非文件系统原子快照。")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer()
                HubAction(title: "关闭", label: "关闭扫描诊断", role: .secondary) {
                    showsCoverage = false
                }
                .keyboardShortcut(.cancelAction)
            }
            List {
                if !inventory.startupIssues.isEmpty {
                    Section("启动记录读取诊断") {
                        ForEach(inventory.startupIssues) { issue in
                            Text(issue.message).font(.callout).foregroundStyle(palette.warning)
                        }
                    }
                }
                if let snapshot = inventory.snapshot, !snapshot.managementRecords.isEmpty {
                    Section("安装历史（不计入已安装总数）") {
                        ForEach(snapshot.managementRecords) { record in
                            VStack(alignment: .leading, spacing: 5) {
                                InventoryPathLine(title: record.state == .missing ? "记录存在，文件缺失" : "历史入口，归属未验证", url: record.entryURL)
                                Text(record.message).font(.caption).foregroundStyle(palette.secondaryText)
                            }
                        }
                    }
                }
                ForEach(inventory.snapshot?.roots ?? []) { result in
                    Section {
                        Text(inventory.roots.first { $0.id == result.rootID }?.directory.path ?? "授权范围已移除")
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                        Text("\(coverageTitle(result.coverage)) · \(result.observedInstanceIDs.count) 个观察位置")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                        ForEach(result.issues) { issue in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(issue.message).foregroundStyle(palette.warning)
                                InventoryPathLine(title: "入口", url: issue.entryURL)
                            }
                        }
                    } header: {
                        Text(inventory.roots.first { $0.id == result.rootID }.map { $0.scope.label + " · " + $0.format.rawValue } ?? "范围已移除")
                    }
                }
            }
        }
        .padding(20)
        .frame(minWidth: 680, idealWidth: 800, minHeight: 480, idealHeight: 650)
        .background(palette.background)
    }
}

// MARK: - Agent Profile Row

private struct AgentProfileRow: View {
    @Environment(\.hubPalette) private var palette
    @State private var hovered = false
    let profile: LocalAgentProfile
    var inventory: LocalInventoryModel
    var isSelected: Bool
    var onSelect: () -> Void

    var body: some View {
        let stats = profileStats
        let tint = palette.agentTint(profile.product)
        Button(action: onSelect) {
            HStack(alignment: .center, spacing: 11) {
                HubAgentIconTile(product: profile.product, size: 34)
                VStack(alignment: .leading, spacing: 3.5) {
                    Text(profile.label)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.text)
                        .lineLimit(1)
                    Text(abbreviatedHomePath(profile.configurationRoot.path))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: 6) {
                        Text("\(stats.candidates) 实体")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(tint)
                        Text("·")
                            .foregroundStyle(palette.tertiaryText)
                        Text("\(stats.known) 规则已确认")
                            .font(.system(size: 10.5))
                            .foregroundStyle(palette.secondaryText)
                    }
                }
                Spacer(minLength: 4)
                if isSelected {
                    Circle()
                        .fill(tint)
                        .frame(width: 6, height: 6)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        isSelected
                            ? tint.opacity(palette.isDark ? 0.14 : 0.09)
                            : (hovered ? palette.subtleSurface.opacity(0.75) : palette.surface.opacity(palette.isDark ? 0.45 : 0.7))
                    )
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(
                        isSelected ? tint.opacity(palette.isDark ? 0.55 : 0.45) : (hovered ? palette.separator : palette.separator.opacity(0.6)),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var profileStats: (candidates: Int, known: Int) {
        guard let index = inventory.index else { return (0, 0) }
        let entries = (index.exposuresByProfile[profile.id] ?? []).filter { inventory.scopeMatches($0, inheritGlobal: true) }
        let present = index.confirmedInstanceIDs
        let candidates = Set(entries.filter { !$0.stale }.compactMap(\.instanceID)).intersection(present).count
        let known = Set(entries.filter { !$0.stale && $0.visibility == .discoverable }.compactMap(\.instanceID)).intersection(present).count
        return (candidates, known)
    }
}

// MARK: - Local Asset Row Card

private struct InventoryAssetRow: View {
    @Environment(\.hubPalette) private var palette
    @State private var hovered = false
    let asset: LocalAsset
    var inventory: LocalInventoryModel
    var isSelected: Bool
    var onSelect: () -> Void
    var openAgent: (AssetExposure) -> Void

    var body: some View {
        let instances = inventory.instances(for: asset.id)
        let exposures = inventory.index?.exposuresByAsset[asset.id] ?? []
        let scopes = Array(Set(exposures.map(\.scope))).sorted { $0.label < $1.label }
        let sources = Array(Set(instances.map(\.source))).sorted()
        let isStale = instances.contains { $0.state == .stale }
        let hasDuplicate = inventory.hasSameNameCopy(asset.id)
        let hasBrokenMeta = instances.contains { $0.state == .metadataInvalid }

        HStack(alignment: .top, spacing: 11) {
            HubKindIcon(localKind: asset.kind, size: 34)

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 7) {
                    Text(asset.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.text)
                        .lineLimit(1)

                    Text(localKindTitle(asset.kind))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(palette.localKindTint(asset.kind))
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(palette.localKindSurface(asset.kind), in: Capsule())

                    Spacer(minLength: 4)

                    if hasBrokenMeta {
                        HubBadge(title: "元数据损坏", tone: .warning, systemImage: "exclamationmark.triangle")
                    } else if hasDuplicate {
                        HubBadge(title: "同名副本", tone: .warning, systemImage: "square.on.square")
                    } else if isStale {
                        HubBadge(title: "待重新确认", tone: .warning)
                    } else {
                        HubBadge(title: "本机存在", tone: .success)
                    }
                }

                if !asset.summary.isEmpty {
                    Text(asset.summary)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(2)
                }

                // Agent & Scope chips row
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(uniqueProfileExposures(exposures), id: \.profileID) { exposure in
                            if let profile = inventory.profiles.first(where: { $0.id == exposure.profileID }) {
                                Button {
                                    openAgent(exposure)
                                } label: {
                                    HubAgentChip(
                                        product: profile.product,
                                        subtitle: visibilityShortTitle(exposure.visibility),
                                        compact: true
                                    )
                                }
                                .buttonStyle(.plain)
                                .help(exposure.ruleEvidence)
                            }
                        }

                        ForEach(scopes, id: \.self) { scope in
                            HubScopeChip(projectName: scope.projectID == nil ? nil : scope.label)
                        }

                        ForEach(sources, id: \.self) { source in
                            HubBadge(
                                title: source,
                                tone: source.localizedCaseInsensitiveContains("Agent Hub") ? .accent : .neutral,
                                showsDot: false
                            )
                        }
                    }
                }

                if let first = instances.first {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.plaintext")
                            .font(.system(size: 10))
                            .foregroundStyle(palette.tertiaryText)
                        Text(abbreviatedHomePath(first.entityURL.path) + (first.slot.map { " # \($0)" } ?? ""))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(palette.tertiaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if instances.count > 1 {
                            Text("+\(instances.count - 1) 处")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(palette.secondaryText)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(palette.subtleSurface, in: Capsule())
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isSelected
                ? palette.selection.opacity(palette.isDark ? 0.72 : 0.85)
                : (hovered ? palette.elevatedSurface : palette.surface),
            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(
                    isSelected ? palette.accent.opacity(0.6) : (hovered ? palette.controlBorder : palette.separator),
                    lineWidth: isSelected ? 1.5 : 1
                )
        }
        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .onTapGesture(perform: onSelect)
        .onHover { hovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func uniqueProfileExposures(_ values: [AssetExposure]) -> [AssetExposure] {
        var seen: Set<String> = []
        return values.filter { seen.insert($0.profileID).inserted }
    }
}

// MARK: - Agent Exposure Card

private struct AgentExposureRow: View {
    @Environment(\.hubPalette) private var palette
    @State private var hovered = false
    let exposure: AssetExposure
    let index: LocalInventoryIndex?
    var isSelected: Bool
    var onSelect: () -> Void
    var openAsset: () -> Void

    var body: some View {
        let instance = exposure.instanceID.flatMap { index?.instancesByID[$0] }
        let asset = instance.flatMap { index?.assetsByID[$0.assetID] }

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                if let asset {
                    HubKindIcon(localKind: asset.kind, size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(asset.name)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(palette.text)
                            Text(localKindTitle(asset.kind))
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(palette.localKindTint(asset.kind))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(palette.localKindSurface(asset.kind), in: Capsule())
                        }
                        HStack(spacing: 6) {
                            HubScopeChip(projectName: exposure.scope.projectID == nil ? nil : exposure.scope.label)
                            HubBadge(title: instance?.source ?? "目标未确认", tone: .neutral, showsDot: false)
                        }
                    }
                } else {
                    HubKindIcon(systemImage: "exclamationmark.triangle", tint: palette.warning, surface: palette.warningSurface, size: 32)
                    Text("待确认入口")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.text)
                }

                Spacer()

                HubBadge(
                    title: exposure.stale ? "待重新确认" : visibilityTitle(exposure.visibility),
                    tone: visibilityTone(exposure)
                )

                Button(action: openAsset) {
                    Label("资产详情", systemImage: "arrow.right")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(instance == nil ? palette.tertiaryText : palette.accent)
                }
                .buttonStyle(.plain)
                .disabled(instance == nil)
            }

            VStack(alignment: .leading, spacing: 6) {
                InventoryPathLine(title: "读取入口", url: exposure.entryURL)
                if let entity = exposure.resolvedURL, entity != exposure.entryURL {
                    InventoryPathLine(title: "实体位置", url: entity)
                }
                if let target = exposure.linkTarget {
                    Text("软链接目标：\(abbreviatedHomePath(target))")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(palette.secondaryText)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let slot = exposure.slot {
                    Text("原生配置槽：\(slot)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(palette.secondaryText)
                        .textSelection(.enabled)
                }
            }
            .padding(10)
            .background(palette.field, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(palette.separator.opacity(0.8), lineWidth: 1)
            }

            Text(exposure.ruleEvidence)
                .font(.system(size: 11))
                .foregroundStyle(palette.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isSelected
                ? palette.selection.opacity(palette.isDark ? 0.55 : 0.7)
                : (hovered ? palette.elevatedSurface : palette.surface),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(
                    isSelected ? palette.accent.opacity(0.6) : (hovered ? palette.controlBorder : palette.separator),
                    lineWidth: isSelected ? 1.5 : 1
                )
        }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture(perform: onSelect)
        .onHover { hovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func visibilityTone(_ exposure: AssetExposure) -> HubBadgeTone {
        if exposure.stale { return .warning }
        switch exposure.visibility {
        case .discoverable: return .success
        case .disabled, .shadowed, .unresolved: return .warning
        case .unknown: return .neutral
        }
    }
}

// MARK: - Detail Inspector View

struct InstalledAssetDetailView: View {
    @Environment(\.hubPalette) private var palette
    var inventory: LocalInventoryModel
    var openAgent: (AssetExposure) -> Void

    var body: some View {
        ScrollView {
            if let asset = inventory.selectedAsset {
                VStack(alignment: .leading, spacing: 14) {
                    // Detail Header
                    HStack(alignment: .top, spacing: 12) {
                        HubKindIcon(localKind: asset.kind, size: 38)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(asset.name)
                                .font(.system(size: 17, weight: .bold))
                                .foregroundStyle(palette.text)
                            HStack(spacing: 6) {
                                Text(localKindTitle(asset.kind))
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(palette.localKindTint(asset.kind))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(palette.localKindSurface(asset.kind), in: Capsule())
                                HubBadge(title: "运行未验证", tone: .neutral, showsDot: false)
                            }
                        }
                    }

                    ForEach(inventory.instances(for: asset.id)) { instance in
                        HubSection(title: "安装位置", label: "实体安装位置", systemImage: "internaldrive") {
                            if inventory.selectedInstanceID == instance.id {
                                HubBadge(title: "当前定位位置", tone: .accent, systemImage: "scope")
                            }
                            InventoryPathLine(title: instance.slot == nil ? "实体目录 / 文件" : "配置文件", url: instance.entityURL)
                            if let slot = instance.slot {
                                Text("配置槽：\(slot)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(palette.secondaryText)
                                    .textSelection(.enabled)
                            }
                            HStack(spacing: 6) {
                                HubBadge(title: instance.source, tone: .neutral, showsDot: false)
                                HubBadge(
                                    title: instance.state == .stale ? "待重新确认" : "扫描确认存在",
                                    tone: instance.state == .stale ? .warning : .success
                                )
                            }
                        }

                        HubSection(title: "关联 Agent 与读取入口", label: "关联 Agent 与读取入口", systemImage: "cpu") {
                            let exposures = inventory.exposures(for: instance.id)
                            if exposures.isEmpty {
                                Text("没有观察到对应的 Agent 读取入口。")
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryText)
                            } else {
                                VStack(spacing: 8) {
                                    ForEach(exposures) { exposure in
                                        VStack(alignment: .leading, spacing: 7) {
                                            HStack(spacing: 6) {
                                                if let profile = inventory.profiles.first(where: { $0.id == exposure.profileID }) {
                                                    Button {
                                                        openAgent(exposure)
                                                    } label: {
                                                        HubAgentChip(product: profile.product, compact: true)
                                                    }
                                                    .buttonStyle(.plain)
                                                }
                                                HubScopeChip(projectName: exposure.scope.projectID == nil ? nil : exposure.scope.label)
                                                Spacer()
                                                HubBadge(
                                                    title: visibilityShortTitle(exposure.visibility),
                                                    tone: exposure.visibility == .discoverable ? .success : .neutral
                                                )
                                            }
                                            InventoryPathLine(title: exposure.linkTarget == nil ? "读取入口" : "软链接入口", url: exposure.entryURL)
                                            if let target = exposure.linkTarget {
                                                Text("链接目标：\(target)")
                                                    .font(.caption.monospaced())
                                                    .foregroundStyle(palette.secondaryText)
                                                    .textSelection(.enabled)
                                            }
                                            Text(exposure.ruleEvidence)
                                                .font(.caption2)
                                                .foregroundStyle(palette.tertiaryText)
                                        }
                                        .padding(10)
                                        .background(palette.subtleSurface.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    }
                                }
                            }
                        }

                        HubSection(title: "说明与包内文件", label: "元数据与包内文件", systemImage: "doc.text") {
                            Text(asset.summary.isEmpty ? "没有可读取的说明。" : asset.summary)
                                .font(.callout)
                                .foregroundStyle(palette.text)
                                .textSelection(.enabled)
                            ForEach(instance.metadataIssues, id: \.self) { issue in
                                Label(issue, systemImage: "exclamationmark.triangle.fill")
                                    .font(.caption)
                                    .foregroundStyle(palette.warning)
                            }
                            Divider().overlay(palette.separator)
                            if instance.packageFiles.isEmpty {
                                Text(instance.slot == nil ? "没有可列出的包内文件" : "原生配置槽；不展开整份配置内容")
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryText)
                            } else {
                                DisclosureGroup("查看 \(instance.packageFiles.count) 个包内文件") {
                                    LazyVStack(alignment: .leading, spacing: 4) {
                                        ForEach(instance.packageFiles, id: \.self) { file in
                                            Text(file)
                                                .font(.system(size: 11.5, design: .monospaced))
                                                .foregroundStyle(palette.secondaryText)
                                                .textSelection(.enabled)
                                        }
                                    }
                                    .padding(.top, 6)
                                }
                                .font(.caption.weight(.semibold))
                                if !instance.packageFilesComplete {
                                    Text("文件清单不完整，详见扫描诊断")
                                        .font(.caption)
                                        .foregroundStyle(palette.warning)
                                }
                            }
                        }
                    }

                    HubSection(title: "云端归属说明", label: "云端关联边界", systemImage: "icloud") {
                        Text("本机盘点不自动推断云端账户归属。名称或内容相同不会自动关联；托管记录请在「Agent Hub 托管」查看。")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else if let record = inventory.snapshot?.managementRecords.first(where: { "history:" + $0.id == inventory.selectedAssetID }) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("本机安装记录")
                        .font(.title3.weight(.bold))
                    HubSection(title: "记录详情", label: "历史记录位置", systemImage: "clock") {
                        InventoryPathLine(title: "记录位置", url: record.entryURL)
                        HubBadge(title: record.state == .missing ? "记录存在，文件缺失" : "尚未确认本机实体", tone: .warning)
                        Text(record.message)
                            .font(.callout)
                            .textSelection(.enabled)
                        Text("此记录不计入已安装数量。刷新会重新核验，旧记录保留，不删除文件或改变所有权。")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HubEmptyState(
                    systemImage: "doc.text.magnifyingglass",
                    title: inventory.selectedAssetID == nil ? "选择本机资产" : "该位置尚未重新确认",
                    message: "从左侧选择任意本机资产，查看实体路径、关联 Agent 读取入口及包内文件清单。"
                )
                .padding(20)
            }
        }
        .background(palette.source)
    }
}

struct InventoryPathLine: View {
    @Environment(\.hubPalette) private var palette
    @State private var copied = false
    var title: String
    var url: URL

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(palette.tertiaryText)
                Spacer()
                Button {
                    pasteCopiedText(url.path)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11))
                        .foregroundStyle(copied ? palette.success : palette.secondaryText)
                }
                .buttonStyle(.plain)
                .help("复制\(title)的完整路径")
                .accessibilityLabel("复制\(title)路径")

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.secondaryText)
                }
                .buttonStyle(.plain)
                .help("在 Finder 中定位\(title)")
                .accessibilityLabel("在 Finder 定位\(title)")
            }
            Text(abbreviatedHomePath(url.path))
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(palette.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .help(url.path)
        }
    }
}

func localKindTitle(_ kind: LocalAssetKind) -> String {
    switch kind {
    case .skill: "Skill"
    case .command: "Command"
    case .rule: "Rule"
    case .prompt: "Preset"
    }
}

private func visibilityTitle(_ visibility: AssetVisibility) -> String {
    switch visibility {
    case .discoverable: "读取规则已确认"
    case .disabled: "已禁用"
    case .shadowed: "已遮蔽"
    case .unresolved: "目标待确认"
    case .unknown: "读取规则未知"
    }
}

private func visibilityShortTitle(_ visibility: AssetVisibility) -> String {
    switch visibility {
    case .discoverable: "已确认"
    case .disabled: "禁用"
    case .shadowed: "遮蔽"
    case .unresolved: "待确认"
    case .unknown: "未知"
    }
}

private func coverageTitle(_ value: InventoryCoverage) -> String {
    switch value {
    case .complete: "扫描完成"
    case .partial: "部分扫描"
    case .denied: "无法访问"
    case .canceled: "已取消"
    case .limitReached: "达到扫描预算"
    }
}
