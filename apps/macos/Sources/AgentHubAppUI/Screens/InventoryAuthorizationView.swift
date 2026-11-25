import AgentHubCore
import AgentHubUI
import AppKit
import SwiftUI

struct InventoryAuthorizationView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.hubPalette) private var palette
    @Bindable var inventory: LocalInventoryModel
    @State private var approved: Set<String> = []
    @State private var product = LocalAgentProduct.claude
    @State private var version = ""
    @State private var editedProfileID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("发现设置与 Profiles").font(.title2.weight(.semibold))
                    Text("已自动检查标准 Agent 位置与已有本机记录；这里可补充自定义位置或关闭部分检查。")
                        .font(.callout).foregroundStyle(palette.secondaryText)
                }
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack {
                Picker("自定义 Agent", selection: $product) {
                    ForEach(LocalAgentProduct.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }.frame(width: 190)
                Button("添加配置 Home…") { chooseDirectory { directory in
                    inventory.addProfile(product: product, directory: directory,
                        label: product.displayName + " — " + directory.lastPathComponent)
                } }
                Button("添加项目…") { chooseDirectory { inventory.addProject($0) } }
                Button("授权链接目标…") { chooseDirectory { inventory.addReadRoot($0) } }
            }
            HStack {
                Button("启用全部已知入口") { approved = Set(inventory.roots.map(\.id)) }
                Button("清除选择") { approved = [] }
                Spacer()
                Button("重新读取本机项目映射") { inventory.addMappedProjectCandidates() }
                Button("添加历史清单…") { chooseManifest() }
            }
            Text("Profile、项目与额外授权的变更立即保存；下方勾选的扫描入口在确认后生效。链接目标授权不会自动扫描其他目录。")
                .font(.caption).foregroundStyle(palette.secondaryText)
            List {
                ForEach(inventory.profiles) { profile in
                    Section {
                        ForEach(inventory.roots.filter { $0.profileID == profile.id }) { root in
                            Toggle(isOn: SwiftUI.Binding(get: { approved.contains(root.id) }, set: { value in
                                if value { approved.insert(root.id) } else { approved.remove(root.id) }
                            })) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(root.directory.path).textSelection(.enabled)
                                    Text("\(root.scope.label) · \(formatTitle(root.format))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }.toggleStyle(.checkbox)
                        }
                        HStack {
                            Text("版本 \(profile.version ?? "未知")").font(.caption).foregroundStyle(.secondary)
                            Button("设置已知版本…") { editedProfileID = profile.id; version = profile.version ?? "" }
                            Spacer()
                            Button("移除此 Profile", role: .destructive) {
                                let removed = Set(inventory.roots.filter { $0.profileID == profile.id }.map(\.id))
                                approved.subtract(removed); inventory.removeProfile(id: profile.id)
                            }
                        }
                        if editedProfileID == profile.id {
                            HStack {
                                TextField("确切版本，未知请留空", text: $version).textFieldStyle(.roundedBorder)
                                Button("保存版本") {
                                    let cleaned = version.trimmingCharacters(in: .whitespacesAndNewlines)
                                    inventory.setProfileVersion(id: profile.id, version: cleaned.isEmpty ? nil : cleaned)
                                    editedProfileID = nil
                                }
                            }
                        }
                    } header: {
                        Text(profile.label + " · " + profile.configurationRoot.path)
                    }
                }
                if !inventory.projects.isEmpty {
                    Section("已添加项目（移除只撤销扫描范围）") {
                        ForEach(inventory.projects) { project in
                            HStack {
                                Text(project.directory.path).textSelection(.enabled)
                                Spacer()
                                Button("移除项目") { inventory.removeProject(id: project.id) }
                            }
                        }
                    }
                }
                if !inventory.historyManifestURLs.isEmpty {
                    Section("历史安装清单（只关联无歧义的授权入口；不证明账户归属）") {
                        ForEach(inventory.historyManifestURLs, id: \.self) { url in
                            HStack {
                                Text(url.path).textSelection(.enabled)
                                Spacer()
                                Button("撤销清单授权") { inventory.removeHistoryManifest(url) }
                            }
                        }
                    }
                }
                if !inventory.additionalReadRoots.isEmpty {
                    Section("额外授权的链接目标") {
                        ForEach(inventory.additionalReadRoots, id: \.self) { url in
                            HStack {
                                Text(url.path).textSelection(.enabled)
                                Spacer()
                                Button("撤销授权") { inventory.revokeReadRoot(url) }
                            }
                        }
                    }
                }
            }.listStyle(.inset)
            HStack {
                Text("已选择 \(approved.intersection(Set(inventory.roots.map(\.id))).count) 个入口；运行状态始终需要独立验证。")
                    .font(.caption).foregroundStyle(palette.secondaryText)
                Spacer()
                Button("保存并刷新") {
                    inventory.authorize(rootIDs: approved); dismiss()
                    Task { await inventory.refresh() }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(minWidth: 760, idealWidth: 900, minHeight: 570, idealHeight: 750)
            .onAppear { approved = inventory.authorizedRootIDs }
            .onChange(of: inventory.roots.map(\.id)) { oldIDs, newIDs in
                approved.formUnion(Set(newIDs).subtracting(oldIDs).intersection(inventory.authorizedRootIDs))
                approved.formIntersection(newIDs)
            }
    }

    private func chooseManifest() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true; panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false; panel.showsHiddenFiles = true
        panel.canCreateDirectories = false; panel.prompt = "只读关联历史清单"
        if panel.runModal() == .OK, let file = panel.url { inventory.addHistoryManifest(file) }
    }
    private func chooseDirectory(_ action: @escaping (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false; panel.showsHiddenFiles = true
        panel.canCreateDirectories = false
        panel.prompt = "选择只读范围"
        if panel.runModal() == .OK, let url = panel.url { action(url) }
    }
    private func formatTitle(_ format: InventoryFormat) -> String {
        switch format {
        case .skills: "Skill 包目录"
        case .commands: "原生 Command 目录"
        case .rules: "Rule 目录"
        case .codexPresets: "原生 Preset 配置槽"
        case .antigravityManifest: "Skill Manifest 入口"
        case .grokConfiguration: "兼容读取配置"
        }
    }
}
