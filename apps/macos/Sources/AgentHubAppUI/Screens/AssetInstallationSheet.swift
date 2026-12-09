import AgentHubCore
import AgentHubContract
import AgentHubUI
import AppKit
import SwiftUI

/// One or more agent targets. Technical device, profile and binding creation stays in the model.
struct AssetInstallationSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.hubPalette) private var palette
    let model: AppModel
    let inventory: LocalInventoryModel
    let asset: Asset
    var didInstall: () -> Void

    @State private var agentChoice = InstalledAgentChoiceSession()
    @State private var scope = "global"
    @State private var projectPath = ""
    @State private var automaticUpdates = true
    @State private var replaceSelectedDirectory = false
    @State private var submitted = false
    private enum Confirmation: Equatable { case invocationRepair, legacySubscriptions }
    @State private var confirmation: Confirmation?

    private var projectDirectory: URL? {
        scope == "project" && !projectPath.isEmpty ? URL(fileURLWithPath: projectPath, isDirectory: true) : nil
    }

    private var agentChoiceContext: String {
        switch agentChoiceScope {
        case .global: "global"
        case .needsProject: "project"
        case .project(let url): "project\n\(url.standardizedFileURL.path)"
        }
    }

    private var agentChoiceScope: AgentChoiceScope {
        if scope != "project" { return .global }
        guard let projectDirectory else { return .needsProject }
        return .project(projectDirectory)
    }

    private var installedAgentProducts: Set<LocalAgentProduct> {
        switch agentChoiceScope {
        case .needsProject:
            []
        case .global:
            InstalledAgentChoice.installedProducts(
                records: model.installations.records, localStates: model.installations.localStates,
                identity: .hubAsset(assetID: asset.id.raw), home: model.installations.homeDirectory, projectDirectory: nil)
        case .project(let url):
            InstalledAgentChoice.installedProducts(
                records: model.installations.records, localStates: model.installations.localStates,
                identity: .hubAsset(assetID: asset.id.raw), home: model.installations.homeDirectory, projectDirectory: url)
        }
    }

    private var products: Set<LocalAgentProduct> {
        agentChoice.products(proposed: InstalledAgentChoice.proposedProducts(installed: installedAgentProducts), context: agentChoiceContext)
    }

    private var productsBinding: SwiftUI.Binding<Set<LocalAgentProduct>> {
        SwiftUI.Binding(
            get: { products },
            set: { newValue in
                var choice = agentChoice
                choice.userEdited(newValue, context: agentChoiceContext)
                agentChoice = choice
            }
        )
    }

    private var orderedProducts: [LocalAgentProduct] {
        LocalAgentProduct.allCases.filter { products.contains($0) }
    }

    private var destinations: [InstallationAgentDestination] {
        guard scope != "project" || projectDirectory != nil else { return [] }
        return (try? InstallationAgentSelection.destinations(products: orderedProducts,
            home: model.installations.homeDirectory, projectDirectory: projectDirectory)) ?? []
    }

    private var selectionLocked: Bool {
        model.installations.isUserOperationInProgress || model.installations.installConfirmationProduct != nil
    }

    private var selectionKey: String {
        "\(orderedProducts.map(\.rawValue).joined(separator: ","))|\(scope)|\(projectPath)|\(automaticUpdates)|\(replaceSelectedDirectory)"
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
        if submitted && model.installations.failure != nil { return "重试安装" }
        return products.count > 1 ? "安装到 \(products.count) 个 Agent" : "立即安装"
    }

    private func finishOperation() {
        if model.installations.phase == .installed { didInstall(); dismiss() }
        else if model.installations.canResolveLegacySubscriptions { confirmation = .legacySubscriptions }
        else if model.installations.canRepairInvocation { confirmation = .invocationRepair }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Sheet Header
            HStack(spacing: 12) {
                HubKindIcon(kind: .skill, size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text("安装到 Agent")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(palette.text)
                    Text("\(asset.title) · \(asset.slug)")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer()
            }
            .padding(20)
            .background(palette.surface)

            Divider().overlay(palette.separator)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // Agent Selector Grid
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Text("选择目标 Agent")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(palette.secondaryText)
                            Text("可多选")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(palette.tertiaryText)
                            Spacer(minLength: 0)
                            Text(products.isEmpty ? "至少选择一个" : "已选 \(products.count) 个")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(products.isEmpty ? palette.warning : palette.secondaryText)
                        }
                        HubAgentChoiceGrid(products: productsBinding, installed: installedAgentProducts)
                    }
                    .disabled(selectionLocked)

                    // Scope Selection
                    VStack(alignment: .leading, spacing: 8) {
                        Text("安装范围")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.secondaryText)

                        HStack(spacing: 10) {
                            scopeChoiceCard(
                                title: "全局安装",
                                subtitle: "当前用户的全部会话可用",
                                systemImage: "globe",
                                value: "global"
                            )
                            scopeChoiceCard(
                                title: "项目安装",
                                subtitle: "仅写入所选项目目录",
                                systemImage: "folder.fill",
                                value: "project"
                            )
                        }

                        if scope == "project" {
                            HStack(spacing: 10) {
                                Picker("项目", selection: $projectPath) {
                                    Text("选择项目目录…").tag("")
                                    ForEach(inventory.projects) { Text($0.name).tag($0.directory.path) }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                                .buttonStyle(.automatic)
                                .frame(maxWidth: .infinity, alignment: .leading)

                                Button("选择目录…", action: chooseProject)
                            }
                            .padding(10)
                            .background(palette.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .stroke(palette.separator, lineWidth: 1)
                            }
                        }
                    }
                    .disabled(selectionLocked)

                    // Auto Update Card
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("跟随服务端自动更新")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(palette.text)
                            Text(automaticUpdates
                                 ? "服务端发布新版本时，应用运行期间自动更新此安装。"
                                 : "固定为当前安装版本，后续可随时在「已安装」重新开启。")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                        }
                        Spacer()
                        Toggle("自动更新", isOn: $automaticUpdates)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                    .padding(13)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(palette.separator, lineWidth: 1)
                    }
                    .disabled(selectionLocked)

                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("覆盖选定目录中已有的 Skill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(palette.text)
                            Text(replaceSelectedDirectory
                                 ? "用本次安装包替换每个选定位置的同名真实目录。共用目录只写一次。不跟随快捷方式，不影响其他 Skill。自动更新不会这样做。"
                                 : "已有同名目录或外部修改会停止，不会接管。")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                        }
                        Spacer()
                        Toggle("覆盖选定目录中已有的 Skill", isOn: $replaceSelectedDirectory)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                    .padding(13)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(palette.separator, lineWidth: 1)
                    }
                    .disabled(selectionLocked)

                    // Target path preview
                    if !destinations.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 6) {
                                Image(systemName: "folder.badge.gearshape")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.accent)
                                Text(destinations.count > 1 ? "将写入 \(destinations.count) 处本机位置" : "将写入本机位置")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(palette.secondaryText)
                            }
                            ForEach(destinations) { destination in
                                destinationPreview(destination)
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.field, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .stroke(palette.separator, lineWidth: 1)
                        }
                    }

                    if submitted {
                        if model.installations.isUserOperationInProgress || (!model.installations.status.isEmpty && model.installations.failure == nil) {
                            HStack(spacing: 8) {
                                if model.installations.isUserOperationInProgress { ProgressView().controlSize(.small) }
                                Text(model.installations.status)
                                    .font(.callout)
                                    .foregroundStyle(palette.text)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(palette.infoSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        if let failure = model.installations.failure { HubErrorBanner(failure: failure) }
                        if model.installations.canRepairInvocation {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("需要修正旧版本记录").font(.headline)
                                Text("此版本保存的调用方式与 SKILL.md 不一致。确认后会保存修正版本并安装，文件内容保持不变。")
                                    .font(.callout).foregroundStyle(palette.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(12)
                            .background(palette.warningSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        if model.installations.canResolveLegacySubscriptions {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("发现 \(model.installations.legacySubscriptionConflicts.count) 条旧共享安装设置").font(.headline)
                                Text(legacyAgentNames).font(.callout.weight(.medium))
                                Text("这些旧设置与当前安装要求冲突。确认后，仅在这台 Mac 的当前范围停用这些旧设置，再继续安装；其他电脑和现有文件保留。")
                                    .font(.callout).foregroundStyle(palette.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(12)
                            .background(palette.warningSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                    }
                }
                .padding(20)
            }

            Divider().overlay(palette.separator)

            // Footer Actions
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.installations.isUserOperationInProgress)
                HubAction(
                    title: actionTitle,
                    label: actionTitle,
                    enabled: !selectionLocked && !products.isEmpty && !(scope == "project" && projectPath.isEmpty),
                    systemImage: "arrow.down.to.line"
                ) {
                    if offersLegacyResolution {
                        confirmation = .legacySubscriptions
                    } else if offersInvocationRepair {
                        confirmation = .invocationRepair
                    } else {
                        submitted = true
                        var choice = agentChoice
                        choice.userEdited(products, context: agentChoiceContext)
                        agentChoice = choice
                        let selected = orderedProducts
                        Task {
                            await model.installations.install(
                                asset: asset,
                                products: selected,
                                projectDirectory: projectDirectory,
                                automaticUpdates: automaticUpdates,
                                replacePolicy: replaceSelectedDirectory ? .replaceSelectedDirectory : .preserveUnmanaged
                            )
                            finishOperation()
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(palette.surface)
        }
        .frame(width: 560, height: 680)
        .background(palette.background)
        .interactiveDismissDisabled(model.installations.isUserOperationInProgress)
        .confirmationDialog(
            confirmation == .legacySubscriptions ? "解除这台 Mac 的旧安装设置？" : "按 SKILL.md 声明修正调用方式？",
            isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
            titleVisibility: .visible
        ) {
            if confirmation == .legacySubscriptions {
                Button("解除旧设置并安装") {
                    guard let product = model.installations.installConfirmationProduct else { return }
                    submitted = true
                    Task {
                        await model.installations.resolveLegacySubscriptionsAndInstall(
                            asset: asset, product: product,
                            projectDirectory: projectDirectory, automaticUpdates: automaticUpdates,
                            replacePolicy: replaceSelectedDirectory ? .replaceSelectedDirectory : .preserveUnmanaged
                        )
                        finishOperation()
                    }
                }
                .disabled(model.installations.isUserOperationInProgress)
            } else {
                Button("保存修正版本并安装") {
                    guard let product = model.installations.installConfirmationProduct else { return }
                    submitted = true
                    Task {
                        await model.installations.repairInvocationAndInstall(
                            asset: asset, product: product,
                            projectDirectory: projectDirectory, automaticUpdates: automaticUpdates,
                            replacePolicy: replaceSelectedDirectory ? .replaceSelectedDirectory : .preserveUnmanaged
                        )
                        finishOperation()
                    }
                }
                .disabled(model.installations.isUserOperationInProgress)
            }
            Button("取消", role: .cancel) {}
        } message: {
            if confirmation == .legacySubscriptions {
                Text("将仅停用这台 Mac 当前范围的 \(model.installations.legacySubscriptionConflicts.count) 条旧设置（\(legacyAgentNames)），然后继续安装。其他电脑的设置和现有文件保留。")
            } else {
                Text("修正后将允许 Agent 自动选用这份 Skill，并在服务端保存为新版本。文件内容和旧版本会保留；跟随最新版本的安装会收到该修正，固定版本不变。")
            }
        }
        .onChange(of: selectionKey) { _, _ in
            submitted = false; confirmation = nil
        }
        .onChange(of: agentChoiceContext) { _, context in
            var choice = agentChoice
            choice.noteContext(context)
            agentChoice = choice
        }
        .onAppear { projectPath = inventory.projects.first?.directory.path ?? "" }
        .onDisappear {
            guard !model.installations.isUserOperationInProgress, model.installations.installConfirmationProduct != nil else { return }
            model.installations.cancelReadsOrOperations()
        }
    }

    private func destinationPreview(_ destination: InstallationAgentDestination) -> some View {
        let location = destination.rootURL.appendingPathComponent(asset.slug)
        return VStack(alignment: .leading, spacing: 3) {
            Text(destination.products.map(\.displayName).joined(separator: "、"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.text)
            Text(abbreviatedHomePath(location.path))
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(palette.text)
                .textSelection(.enabled)
                .help(location.path)
            if destination.products.count > 1 {
                Text("这些 Agent 共用此目录，只会写入一次。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            } else if destination.sharesAgentsSkills, let name = destination.installProduct?.displayName {
                Text("提示：\(name) 使用共享 .agents/skills 入口，其他支持该标准的 Agent 也可能读取。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
        }
    }

    private func scopeChoiceCard(title: String, subtitle: String, systemImage: String, value: String) -> some View {
        let selected = scope == value
        return Button {
            scope = value
        } label: {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(selected ? palette.accent : palette.secondaryText)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.text)
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(11)
            .background(
                selected ? palette.selection : palette.surface,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(selected ? palette.accent.opacity(0.55) : palette.separator, lineWidth: selected ? 1.5 : 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private enum AgentChoiceScope {
        case global
        case needsProject
        case project(URL)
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
