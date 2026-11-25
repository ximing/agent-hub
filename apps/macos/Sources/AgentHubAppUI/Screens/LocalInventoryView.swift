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
            header
            Divider()
            filters
            if let failure = inventory.failure {
                Text(failure).font(.callout).foregroundStyle(palette.warning)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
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

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(agentView ? "Agent 的资产与读取入口" : "此 Mac 上的资产")
                    .font(.title2.weight(.semibold))
                Text(inventory.coverageSummary).font(.caption).foregroundStyle(palette.secondaryText)
                if inventory.isScanning, let progress = inventory.scanProgress {
                    Text("已检查 \(progress.completed) / \(progress.total) 个范围")
                        .font(.caption).foregroundStyle(palette.secondaryText)
                    if let rootID = inventory.activeRootID, let root = inventory.roots.first(where: { $0.id == rootID }) {
                        Text(root.directory.path).font(.caption2).foregroundStyle(palette.secondaryText).lineLimit(1)
                    }
                }
                if let date = inventory.snapshot?.createdAt {
                    Text("最后检查 \(date.formatted(date: .abbreviated, time: .standard))")
                        .font(.caption2).foregroundStyle(palette.secondaryText)
                }
            }
            Spacer(minLength: 8)
            if inventory.isScanning {
                ProgressView().controlSize(.small)
                Button("取消扫描") { inventory.cancel() }
            } else {
                Button { Task { await inventory.refresh() } } label: {
                    Label("刷新本机资产", systemImage: "arrow.clockwise")
                }
            }
            Button("发现设置…") { inventory.presentsAuthorization = true }
            Button { showsCoverage = true } label: { Image(systemName: "info.circle") }
                .help("扫描范围、覆盖状态与入口异常").accessibilityLabel("查看扫描诊断")
        }
        .padding(16).background(palette.surface)
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("搜索名称、说明、路径或 Agent", text: $inventory.query)
                    .textFieldStyle(.roundedBorder).focused($searching)
                    .accessibilityLabel("搜索本机资产").frame(minWidth: 200)
                Picker("类型", selection: $inventory.kindFilter) {
                    Text("所有类型").tag("all")
                    ForEach(LocalAssetKind.allCases, id: \.self) { Text(localKindTitle($0)).tag($0.rawValue) }
                }.frame(maxWidth: 160)
                Picker("范围", selection: $inventory.projectFilter) {
                    Text("所有来源").tag("all")
                    Text("全局").tag("global")
                    ForEach(inventory.projects) { Text($0.name).tag($0.id) }
                }.frame(maxWidth: 220)
            }
            if !agentView {
                HStack {
                    Picker("Agent", selection: $inventory.selectedProfileID) {
                        Text("全部 Agent").tag(String?.none)
                        ForEach(inventory.profiles) { Text($0.label).tag(Optional($0.id)) }
                    }.frame(maxWidth: 240)
                    Picker("来源", selection: $inventory.sourceFilter) {
                        Text("所有来源").tag("all")
                        ForEach(inventory.sourceOptions, id: \.self) {
                            Text($0).tag($0)
                        }
                    }.frame(maxWidth: 230)
                    Picker("状态", selection: $inventory.statusFilter) {
                        Text("全部状态").tag("all")
                        Text("存在问题").tag("issues")
                        Text("待重新确认").tag("stale")
                        Text("同名独立副本").tag("duplicate")
                    }.frame(maxWidth: 220)
                }
            } else if inventory.projectFilter == "all" {
                Text("所有来源为各项目入口的汇总；不表示一次会话同时加载全部项目。")
                    .font(.caption).foregroundStyle(palette.secondaryText)
            } else if inventory.projectFilter != "global" {
                Text("包含此项目及全局候选；没有优先级证据时保留全部入口。")
                    .font(.caption).foregroundStyle(palette.secondaryText)
            }
        }.padding(.horizontal, 16).padding(.vertical, 10)
    }

    private var assetContent: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 0) {
                Text("名称／类型、实体位置、关联 Agent、范围、来源及状态")
                    .font(.caption).foregroundStyle(palette.secondaryText).padding(.horizontal, 14).padding(.vertical, 8)
                ScrollViewReader { proxy in
                    List(selection: $inventory.selectedAssetID) {
                        if !inventory.unmatchedInstallationRecords.isEmpty {
                            Section("安装记录（文件缺失或待核验，不计入已安装数量）") {
                                ForEach(inventory.unmatchedInstallationRecords) { record in
                                    VStack(alignment: .leading, spacing: 6) {
                                        Label(record.entryURL.lastPathComponent, systemImage: "doc.text.magnifyingglass").font(.headline)
                                        Text(record.state == .missing ? "记录存在，文件缺失" : "安装记录，状态待核验")
                                            .font(.caption).foregroundStyle(palette.warning)
                                        Text(record.entryURL.path).font(.callout).textSelection(.enabled)
                                        Text(record.message).font(.caption).foregroundStyle(palette.secondaryText)
                                    }.padding(.vertical, 8).tag("history:" + record.id)
                                }
                            }
                        }
                        ForEach(inventory.filteredAssets) { asset in
                            InventoryAssetRow(asset: asset, inventory: inventory, openAgent: { exposure in
                                inventory.showAgent(for: exposure); navigate(true)
                            })
                            .tag(asset.id).id(asset.id)
                        }
                    }
                    .listStyle(.inset).scrollContentBackground(.hidden)
                    .accessibilityLabel("本机资产列表")
                    .onAppear { if let id = inventory.selectedAssetID { proxy.scrollTo(id, anchor: .center) } }
                    .onChange(of: inventory.selectedAssetID) { _, id in if let id { proxy.scrollTo(id, anchor: .center) } }
                    .overlay {
                        if inventory.filteredAssets.isEmpty, inventory.unmatchedInstallationRecords.isEmpty {
                            inventoryEmpty(inventory.isScanning ? "正在读取本机资产" : "没有匹配的本机资产", message: inventory.isScanning ? "自动核验已知 Agent 位置和本机安装记录，无需先选择目录。" : "可调整筛选或查看诊断；自定义位置可在发现设置中补充。")
                        }
                    }
                }
            }.frame(minWidth: 500, maxWidth: .infinity)
            InstalledAssetDetailView(inventory: inventory, openAgent: { exposure in
                inventory.showAgent(for: exposure); navigate(true)
            }).frame(minWidth: 300, idealWidth: 360, maxWidth: 440)
        }
    }

    private var agentContent: some View {
        HSplitView {
            List(selection: $inventory.selectedProfileID) {
                ForEach(inventory.profiles) { profile in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(profile.label).font(.headline)
                        Text(profile.configurationRoot.path).font(.caption).textSelection(.enabled)
                        Text("版本：\(profile.version ?? "未知")；程序未确认")
                            .font(.caption).foregroundStyle(.secondary)
                        if let index = inventory.index {
                            let entries = (index.exposuresByProfile[profile.id] ?? []).filter { inventory.scopeMatches($0, inheritGlobal: true) }
                            let present = index.confirmedInstanceIDs
                            let candidates = Set(entries.filter { !$0.stale }.compactMap(\.instanceID)).intersection(present).count
                            let known = Set(entries.filter { !$0.stale && $0.visibility == .discoverable }.compactMap(\.instanceID)).intersection(present).count
                            Text("\(candidates) 个实体候选 · \(known) 个读取规则已确认")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 6).tag(profile.id)
                }
            }.listStyle(.sidebar).frame(minWidth: 220, idealWidth: 245, maxWidth: 310)
                .accessibilityLabel("本机 Agent Profiles")
            VStack(alignment: .leading, spacing: 0) {
                if let profile = inventory.selectedProfile {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(profile.label).font(.headline)
                        Text("读取规则和运行状态分别判断；未知规则不会计为运行可用。")
                            .font(.caption).foregroundStyle(palette.secondaryText)
                    }.padding(14)
                    ScrollViewReader { proxy in
                        List(selection: $inventory.selectedExposureID) {
                            ForEach(inventory.agentExposures) { exposure in
                                AgentExposureRow(exposure: exposure, index: inventory.index, openAsset: {
                                    inventory.showAsset(for: exposure); navigate(false)
                                }).tag(exposure.id).id(exposure.id)
                            }
                        }.listStyle(.inset).scrollContentBackground(.hidden)
                            .accessibilityLabel("Agent 资产与入口列表")
                            .onAppear { if let id = inventory.selectedExposureID { proxy.scrollTo(id, anchor: .center) } }
                            .onChange(of: inventory.selectedExposureID) { _, id in if let id { proxy.scrollTo(id, anchor: .center) } }
                            .overlay { if inventory.agentExposures.isEmpty { inventoryEmpty("没有匹配的读取入口", message: "已自动检查已知位置；可在发现设置中补充自定义位置。云端绑定不会生成本机资产。") } }
                    }
                } else {
                    inventoryEmpty("选择一个 Agent Profile", message: "同产品的不同配置目录分别列出。项目上下文在上方选择。")
                }
            }.frame(minWidth: 500, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var coverageView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Text("扫描范围与异常").font(.title2); Spacer(); Button("关闭") { showsCoverage = false }.keyboardShortcut(.cancelAction) }
            Text("\(inventory.coverageSummary)。每个目录分别检查，并非文件系统原子快照。")
                .font(.callout).foregroundStyle(palette.secondaryText)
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
                        Text(inventory.roots.first { $0.id == result.rootID }?.directory.path ?? "授权范围已移除").textSelection(.enabled)
                        Text("\(coverageTitle(result.coverage)) · \(result.observedInstanceIDs.count) 个观察位置")
                        ForEach(result.issues) { issue in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(issue.message).foregroundStyle(palette.warning)
                                InventoryPathLine(title: "入口", url: issue.entryURL)
                            }
                        }
                    } header: { Text(inventory.roots.first { $0.id == result.rootID }.map { $0.scope.label + " · " + $0.format.rawValue } ?? "范围已移除") }
                }
            }
        }.padding(20).frame(minWidth: 680, idealWidth: 800, minHeight: 480, idealHeight: 650)
    }
}

private struct InventoryAssetRow: View {
    let asset: LocalAsset
    var inventory: LocalInventoryModel
    var openAgent: (AssetExposure) -> Void
    var body: some View {
        let instances = inventory.instances(for: asset.id)
        let exposures = inventory.index?.exposuresByAsset[asset.id] ?? []
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(asset.name, systemImage: localKindGlyph(asset.kind)).font(.headline)
                Text(localKindTitle(asset.kind)).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(instances.contains { $0.state == .stale } ? "待重新确认" : "本机存在")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(instances) { instance in
                Text(instance.entityURL.path + (instance.slot.map { " # \($0)" } ?? ""))
                    .font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .top, spacing: 8) {
                Text("关联 Agent").font(.caption).foregroundStyle(.secondary)
                ForEach(uniqueProfileExposures(exposures), id: \.profileID) { exposure in
                    Button((inventory.profiles.first { $0.id == exposure.profileID }?.label ?? "未知 Agent") + "（" + visibilityTitle(exposure.visibility) + "）") { openAgent(exposure) }
                        .buttonStyle(.borderless).font(.caption).help(exposure.ruleEvidence)
                }
            }
            Text("\(Array(Set(exposures.map { $0.scope.label })).sorted().joined(separator: "、")) · \(Array(Set(instances.map(\.source))).sorted().joined(separator: "、"))")
                .font(.caption).foregroundStyle(.secondary)
            if !asset.summary.isEmpty { Text(asset.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            if uniqueProfileExposures(exposures).count > 1 { Text("共享实体 · \(exposures.count) 个读取入口").font(.caption).foregroundStyle(.secondary) }
            if inventory.hasSameNameCopy(asset.id) {
                Text("存在同名独立副本；未合并或建立所有权").font(.caption).foregroundStyle(.orange)
            }
            if instances.contains(where: { $0.state == .metadataInvalid }) { Text("元数据损坏；保留实体和诊断").font(.caption).foregroundStyle(.orange) }
        }.padding(.vertical, 8).accessibilityElement(children: .contain)
    }
    private func uniqueProfileExposures(_ values: [AssetExposure]) -> [AssetExposure] {
        var seen: Set<String> = []; return values.filter { seen.insert($0.profileID).inserted }
    }
}

private struct AgentExposureRow: View {
    let exposure: AssetExposure
    let index: LocalInventoryIndex?
    var openAsset: () -> Void
    var body: some View {
        let instance = exposure.instanceID.flatMap { index?.instancesByID[$0] }
        let asset = instance.flatMap { index?.assetsByID[$0.assetID] }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if let asset { Label(asset.name, systemImage: localKindGlyph(asset.kind)).font(.headline); Text(localKindTitle(asset.kind)).font(.caption) }
                else { Label("待确认入口", systemImage: "exclamationmark.triangle").font(.headline) }
                Spacer()
                Text(exposure.stale ? "待重新确认" : visibilityTitle(exposure.visibility)).font(.caption).foregroundStyle(.secondary)
                Button("在本机资产中查看", action: openAsset).disabled(instance == nil).buttonStyle(.borderless)
            }
            InventoryPathLine(title: "读取入口", url: exposure.entryURL)
            if let entity = exposure.resolvedURL { InventoryPathLine(title: "实体位置", url: entity) }
            if let target = exposure.linkTarget { Text("软链接目标：\(target)").font(.caption).textSelection(.enabled) }
            if let slot = exposure.slot { Text("原生配置槽：\(slot)").font(.caption).textSelection(.enabled) }
            Text("\(exposure.scope.label) · \(instance?.source ?? "目标未确认") · 运行未验证")
                .font(.caption).foregroundStyle(.secondary)
            Text(exposure.ruleEvidence).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(.vertical, 9).accessibilityElement(children: .contain)
    }
}

struct InstalledAssetDetailView: View {
    @Environment(\.hubPalette) private var palette
    var inventory: LocalInventoryModel
    var openAgent: (AssetExposure) -> Void
    var body: some View {
        ScrollView {
            if let asset = inventory.selectedAsset {
                VStack(alignment: .leading, spacing: 18) {
                    Text(asset.name).font(.title2.weight(.semibold))
                    Text(localKindTitle(asset.kind) + " · 版本未知 · 运行未验证").font(.caption).foregroundStyle(palette.secondaryText)
                    ForEach(inventory.instances(for: asset.id)) { instance in
                        VStack(alignment: .leading, spacing: 10) {
                            Label("安装位置", systemImage: "internaldrive").font(.headline)
                            if inventory.selectedInstanceID == instance.id { Text("当前定位的位置").font(.caption).foregroundStyle(palette.accent) }
                            InventoryPathLine(title: instance.slot == nil ? "实体" : "配置文件", url: instance.entityURL)
                            if let slot = instance.slot { Text("配置槽：\(slot)").font(.caption).textSelection(.enabled) }
                            Text(instance.source).font(.caption).foregroundStyle(palette.secondaryText)
                            Text(instance.state == .stale ? "本轮未重新确认，保留上次观察" : "扫描确认存在")
                                .font(.caption).foregroundStyle(palette.secondaryText)
                            Text("关联 Agent 与入口").font(.headline)
                            ForEach(inventory.exposures(for: instance.id)) { exposure in
                                VStack(alignment: .leading, spacing: 6) {
                                    Button(inventory.profiles.first { $0.id == exposure.profileID }?.label ?? "未知 Agent") { openAgent(exposure) }
                                        .buttonStyle(.link)
                                    Text(exposure.scope.label + " · " + visibilityTitle(exposure.visibility)).font(.caption)
                                    InventoryPathLine(title: exposure.linkTarget == nil ? "读取入口" : "软链接入口", url: exposure.entryURL)
                                    if let target = exposure.linkTarget { Text("链接目标：\(target)").font(.caption).textSelection(.enabled) }
                                    Text(exposure.ruleEvidence).font(.caption).foregroundStyle(palette.secondaryText)
                                }.padding(.bottom, 6)
                            }
                            Text("元数据").font(.headline)
                            Text(asset.summary.isEmpty ? "没有可读取的说明" : asset.summary).font(.callout).textSelection(.enabled)
                            ForEach(instance.metadataIssues, id: \.self) { Text($0).font(.caption).foregroundStyle(palette.warning) }
                            Text("包内文件").font(.headline)
                            if instance.packageFiles.isEmpty {
                                Text(instance.slot == nil ? "没有可列出的包内文件" : "原生配置槽；不展开整份配置内容")
                                    .font(.caption).foregroundStyle(palette.secondaryText)
                            } else {
                                DisclosureGroup("查看 \(instance.packageFiles.count) 个文件") {
                                    LazyVStack(alignment: .leading, spacing: 5) {
                                        ForEach(instance.packageFiles, id: \.self) { file in
                                            Text(file).font(.caption).textSelection(.enabled)
                                        }
                                    }
                                }
                                if !instance.packageFilesComplete { Text("文件清单不完整，详见扫描诊断").font(.caption).foregroundStyle(palette.warning) }
                            }
                            Divider()
                        }
                    }
                    Text("云端关联").font(.headline)
                    Text("没有已验证的当前账户归属证据。名称或内容相同不会自动关联；云端绑定可在云端资产库查看。")
                        .font(.caption).foregroundStyle(palette.secondaryText)
                }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
            } else if let record = inventory.snapshot?.managementRecords.first(where: { "history:" + $0.id == inventory.selectedAssetID }) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("本机安装记录").font(.title2.weight(.semibold))
                    InventoryPathLine(title: "记录位置", url: record.entryURL)
                    Text(record.state == .missing ? "记录存在，文件缺失" : "尚未确认本机资产实体").font(.headline)
                    Text(record.message).font(.callout).textSelection(.enabled)
                    Text("此记录不计入已安装数量。刷新会重新核验，旧记录保留，不删除文件或改变所有权。")
                        .font(.caption).foregroundStyle(palette.secondaryText)
                }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                inventoryEmpty(inventory.selectedAssetID == nil ? "选择本机资产" : "该位置已不存在／尚未重新确认", message: "选中记录后可查看实体、所有读取入口和扫描诊断。不会跳到同名的其他副本。")
                    .padding(20)
            }
        }.background(palette.surface)
    }
}

struct InventoryPathLine: View {
    var title: String
    var url: URL
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button { pasteCopiedText(url.path) } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless).help("复制\(title)的完整路径").accessibilityLabel("复制\(title)路径")
                Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Image(systemName: "folder") }
                    .buttonStyle(.borderless).help("在 Finder 中定位\(title)").accessibilityLabel("在 Finder 定位\(title)")
            }
            Text(url.path).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private func inventoryEmpty(_ title: String, message: String) -> some View {
    VStack(spacing: 10) {
        Text(title).font(.headline)
        Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
    }.padding(25).frame(maxWidth: .infinity, maxHeight: .infinity)
}
func localKindTitle(_ kind: LocalAssetKind) -> String {
    switch kind { case .skill: "Skill"; case .command: "原生 Command"; case .rule: "Rule"; case .prompt: "原生模板／Preset" }
}
private func localKindGlyph(_ kind: LocalAssetKind) -> String {
    switch kind { case .skill: "sparkles"; case .command: "command"; case .rule: "checklist"; case .prompt: "text.bubble" }
}
private func visibilityTitle(_ visibility: AssetVisibility) -> String {
    switch visibility {
    case .discoverable: "读取规则已确认"; case .disabled: "已禁用"; case .shadowed: "已遮蔽"
    case .unresolved: "目标待确认"; case .unknown: "读取规则未知"
    }
}
private func coverageTitle(_ value: InventoryCoverage) -> String {
    switch value {
    case .complete: "扫描完成"; case .partial: "部分扫描"; case .denied: "无法访问"
    case .canceled: "已取消"; case .limitReached: "达到扫描预算"
    }
}
