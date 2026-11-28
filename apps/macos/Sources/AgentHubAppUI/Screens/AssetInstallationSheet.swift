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
        return submitted && model.installations.failure != nil ? "重试安装" : "立即安装"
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
                        Text("选择目标 Agent")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.secondaryText)
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                            ForEach(LocalAgentProduct.allCases, id: \.self) { agent in
                                agentChoiceCard(agent)
                            }
                        }
                    }
                    .disabled(model.installations.isBusy)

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
                    .disabled(model.installations.isBusy)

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
                    .disabled(model.installations.isBusy)

                    // Target path preview
                    if let location = previewURL {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: "folder.badge.gearshape")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.accent)
                                Text("将写入本机位置")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(palette.secondaryText)
                            }
                            Text(abbreviatedHomePath(location.path))
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(palette.text)
                                .textSelection(.enabled)
                                .help(location.path)
                            if product == .codex || product == .grok {
                                Text("提示：\(product.displayName) 使用共享 .agents/skills 入口，其他支持该标准的 Agent 也可能读取。")
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryText)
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
                        if model.installations.isBusy {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(model.installations.status)
                                    .font(.callout)
                                    .foregroundStyle(palette.text)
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
                    .disabled(model.installations.isBusy)
                HubAction(
                    title: actionTitle,
                    label: actionTitle,
                    enabled: !model.installations.isBusy && !(scope == "project" && projectPath.isEmpty),
                    systemImage: "arrow.down.to.line"
                ) {
                    if offersLegacyResolution {
                        confirmation = .legacySubscriptions
                    } else if offersInvocationRepair {
                        confirmation = .invocationRepair
                    } else {
                        submitted = true
                        Task {
                            await model.installations.install(
                                asset: asset,
                                product: product,
                                projectDirectory: projectDirectory,
                                automaticUpdates: automaticUpdates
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
        .frame(width: 560, height: 610)
        .background(palette.background)
        .interactiveDismissDisabled(model.installations.isBusy)
        .confirmationDialog(
            confirmation == .legacySubscriptions ? "解除这台 Mac 的旧安装设置？" : "按 SKILL.md 声明修正调用方式？",
            isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
            titleVisibility: .visible
        ) {
            if confirmation == .legacySubscriptions {
                Button("解除旧设置并安装") {
                    submitted = true
                    Task {
                        await model.installations.resolveLegacySubscriptionsAndInstall(
                            asset: asset, product: product,
                            projectDirectory: projectDirectory, automaticUpdates: automaticUpdates
                        )
                        finishOperation()
                    }
                }
                .disabled(model.installations.isBusy)
            } else {
                Button("保存修正版本并安装") {
                    submitted = true
                    Task {
                        await model.installations.repairInvocationAndInstall(
                            asset: asset, product: product,
                            projectDirectory: projectDirectory, automaticUpdates: automaticUpdates
                        )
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
                try? ManagedInstallationAuthorization(
                    home: FileManager.default.homeDirectoryForCurrentUser,
                    product: selectedProduct,
                    projectDirectory: selectedProject
                ).rootURL.appendingPathComponent(slug)
            }.value
            guard !Task.isCancelled else { return }
            previewURL = location
        }
    }

    private func agentChoiceCard(_ agent: LocalAgentProduct) -> some View {
        let selected = product == agent
        let tint = palette.agentTint(agent)
        return Button {
            product = agent
        } label: {
            HStack(spacing: 10) {
                HubAgentIconTile(product: agent, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(agent.displayName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.text)
                    Text(agentDirectoryHint(agent))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(palette.tertiaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(tint)
                }
            }
            .padding(10)
            .background(
                selected ? tint.opacity(palette.isDark ? 0.14 : 0.08) : palette.surface,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(selected ? tint.opacity(0.6) : palette.separator, lineWidth: selected ? 1.5 : 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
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

    private func agentDirectoryHint(_ agent: LocalAgentProduct) -> String {
        switch agent {
        case .claude: ".claude/skills"
        case .codex: ".agents/skills"
        case .grok: ".agents/skills"
        case .antigravity: ".gemini/config"
        default: SkillAgentCatalog.directoryHint(agent)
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
