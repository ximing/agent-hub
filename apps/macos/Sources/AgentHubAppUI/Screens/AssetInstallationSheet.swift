import AgentHubCore
import AgentHubContract
import AgentHubUI
import AppKit
import SwiftUI

/// One target choice. Technical device, profile and binding creation stays in the model.
struct AssetInstallationSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.hubPalette) private var palette
    let model: AppModel
    let inventory: LocalInventoryModel
    let asset: Asset
    var didInstall: () -> Void

    @State private var product = LocalAgentProduct.claude
    @State private var scope = "global"
    @State private var projectPath = ""
    @State private var automaticUpdates = true
    @State private var previewURL: URL?
    @State private var submitted = false
    private enum Confirmation: Equatable { case invocationRepair, legacySubscriptions }
    @State private var confirmation: Confirmation?

    private var projectDirectory: URL? {
        scope == "project" && !projectPath.isEmpty ? URL(fileURLWithPath: projectPath, isDirectory: true) : nil
    }

    private var offersInvocationRepair: Bool { submitted && model.installations.canRepairInvocation }
    private var offersLegacyResolution: Bool { submitted && model.installations.canResolveLegacySubscriptions }
    private var legacyAgentNames: String {
        Set(model.installations.legacySubscriptionConflicts.flatMap(\.products)).sorted()
            .map { LocalAgentProduct(rawValue: $0)?.displayName ?? "未知 Agent" }.joined(separator: "、")
    }
    private var actionTitle: String {
        if offersLegacyResolution { return "解除旧设置并安装…" }
        if offersInvocationRepair { return "修正并安装…" }
        return submitted && model.installations.failure != nil ? "重试安装" : "安装"
    }

    private func finishOperation() {
        if model.installations.phase == .installed { didInstall(); dismiss() }
        else if model.installations.canResolveLegacySubscriptions { confirmation = .legacySubscriptions }
        else if model.installations.canRepairInvocation { confirmation = .invocationRepair }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("安装 \(asset.title)").font(.title2.weight(.semibold))
            Form {
                Picker("Agent", selection: $product) {
                    ForEach(LocalAgentProduct.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                Picker("安装范围", selection: $scope) {
                    Text("全局").tag("global")
                    Text("项目").tag("project")
                }.pickerStyle(.segmented)
                if scope == "project" {
                    Picker("项目", selection: $projectPath) {
                        Text("选择项目").tag("")
                        ForEach(inventory.projects) { Text($0.name).tag($0.directory.path) }
                    }
                    Button("选择其他项目目录…", action: chooseProject)
                }
                Toggle("自动更新", isOn: $automaticUpdates)
                Text(automaticUpdates ? "服务端有新版本时，应用运行期间自动更新此安装。" : "保持本次安装的版本，可随时重新开启自动更新。")
                    .font(.caption).foregroundStyle(palette.secondaryText)
            }.disabled(model.installations.isBusy)
            if let location = previewURL {
                VStack(alignment: .leading, spacing: 5) {
                    Text("安装位置").font(.caption).foregroundStyle(palette.secondaryText)
                    Text(location.path).font(.callout).textSelection(.enabled)
                }
            }
            if product == .codex || product == .grok {
                Text("此 Agent 使用共享 .agents/skills 入口，其他支持该入口的 Agent 也可能读取。")
                    .font(.caption).foregroundStyle(palette.secondaryText)
            }
            if submitted {
                if model.installations.isBusy {
                    HStack { ProgressView().controlSize(.small); Text(model.installations.status) }
                }
                if let failure = model.installations.failure { HubErrorBanner(failure: failure) }
                if model.installations.canRepairInvocation {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("需要修正旧版本记录").font(.headline)
                        Text("此版本保存的调用方式与 SKILL.md 不一致。确认后会保存修正版本并安装，文件内容保持不变。")
                            .font(.callout).foregroundStyle(palette.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if model.installations.canResolveLegacySubscriptions {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("发现 \(model.installations.legacySubscriptionConflicts.count) 条旧共享安装设置").font(.headline)
                        Text(legacyAgentNames).font(.callout)
                        Text("这些旧设置与当前安装要求冲突。确认后，仅在这台 Mac 的当前范围停用这些旧设置，再继续安装；其他电脑和现有文件保留。")
                            .font(.callout).foregroundStyle(palette.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                    .disabled(model.installations.isBusy)
                Button(actionTitle) {
                    if offersLegacyResolution {
                        confirmation = .legacySubscriptions
                    } else if offersInvocationRepair {
                        confirmation = .invocationRepair
                    } else {
                        submitted = true
                        Task {
                            await model.installations.install(asset: asset, product: product,
                                projectDirectory: projectDirectory, automaticUpdates: automaticUpdates)
                            finishOperation()
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(HubActionButtonStyle(role: .primary))
                .disabled(model.installations.isBusy || (scope == "project" && projectPath.isEmpty))
            }
        }
        .padding(24).frame(width: 540)
        .background(palette.background)
        .interactiveDismissDisabled(model.installations.isBusy)
        .confirmationDialog(confirmation == .legacySubscriptions ? "解除这台 Mac 的旧安装设置？" : "按 SKILL.md 声明修正调用方式？",
            isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }), titleVisibility: .visible) {
            if confirmation == .legacySubscriptions {
                Button("解除旧设置并安装") {
                    submitted = true
                    Task {
                        await model.installations.resolveLegacySubscriptionsAndInstall(asset: asset, product: product,
                            projectDirectory: projectDirectory, automaticUpdates: automaticUpdates)
                        finishOperation()
                    }
                }
                .disabled(model.installations.isBusy)
            } else {
                Button("保存修正版本并安装") {
                    submitted = true
                    Task {
                        await model.installations.repairInvocationAndInstall(asset: asset, product: product,
                            projectDirectory: projectDirectory, automaticUpdates: automaticUpdates)
                        finishOperation()
                    }
                }
                .disabled(model.installations.isBusy)
            }
            Button("取消", role: .cancel) {}
        } message: {
            if confirmation == .legacySubscriptions {
                Text("将仅停用这台 Mac 当前范围的 \(model.installations.legacySubscriptionConflicts.count) 条旧设置（\(legacyAgentNames)），然后继续安装。其他电脑的设置和现有文件保留。")
            } else {
                Text("修正后将允许 Agent 自动选用这份 Skill，并在服务端保存为新版本。文件内容和旧版本会保留；跟随最新版本的安装会收到该修正，固定版本不变。")
            }
        }
        .onChange(of: "\(product.rawValue)|\(scope)|\(projectPath)|\(automaticUpdates)") { _, _ in
            submitted = false; confirmation = nil
        }
        .onAppear { projectPath = inventory.projects.first?.directory.path ?? "" }
        .task(id: "\(product.rawValue)|\(scope)|\(projectPath)") {
            guard scope != "project" || projectDirectory != nil else { previewURL = nil; return }
            let selectedProduct = product, selectedProject = projectDirectory, slug = asset.slug
            let location = await Task.detached(priority: .userInitiated) {
                try? ManagedInstallationAuthorization(home: FileManager.default.homeDirectoryForCurrentUser,
                    product: selectedProduct, projectDirectory: selectedProject).rootURL.appendingPathComponent(slug)
            }.value
            guard !Task.isCancelled else { return }
            previewURL = location
        }
    }

    private func chooseProject() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false; panel.prompt = "使用此项目"
        panel.message = "仅在所选项目的 Agent 资产目录内安装。"
        panel.begin { response in
            guard response == .OK, let directory = panel.url else { return }
            inventory.addProject(directory); projectPath = directory.path
        }
    }
}
