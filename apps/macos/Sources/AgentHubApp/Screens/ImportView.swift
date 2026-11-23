import AppKit
import AgentHubCore
import AgentHubUI
import SwiftUI

/// Explicit, user-initiated local discovery. Choosing a directory never scans it,
/// and a DiscoveryReport is never presented as uploaded assets or Revisions.
struct ImportView: View {
    @Environment(\.hubPalette) private var palette

    @State private var selectedRoot: URL?
    @State private var report: DiscoveryReport?
    @State private var scannedRoot: URL?
    @State private var scannedAt: Date?
    @State private var isScanning = false
    @State private var failure: PresentedFailure?

    private let model: AppModel

    init(model: AppModel) {
        self.model = model
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    workflowSection
                    authorizationSection
                    if let failure {
                        HubErrorBanner(failure: failure)
                    }
                    resultsSection
                    uploadSection
                }
                .padding(20)
            }
        }
        .background(palette.background)
        .navigationTitle("发现与导入")
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("发现本机资产")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(palette.text)
                Text("先显式选择目录，再按需扫描；发现、上传、Revision 发布和运行验证互不等同。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
            Spacer()
            HubAction(
                title: "选择目录…",
                label: "通过 NSOpenPanel 显式授权一个目录，不会立即扫描",
                enabled: !isScanning,
                role: .secondary,
                systemImage: "folder"
            ) {
                chooseDirectory()
            }
            .accessibilityHint("选择后仍需点击扫描")
            HubAction(
                title: isScanning ? "正在扫描" : "扫描所选目录",
                label: "只扫描用户实际选择的目录，不上传",
                enabled: selectedRoot != nil && !isScanning,
                role: .secondary,
                systemImage: "arrow.clockwise"
            ) {
                scanSelectedDirectory()
            }
            .accessibilityHint("只有此操作会调用 AgentDiscovery")
            HubAction(
                title: "上传与发布（待接）",
                label: "上传会话与 Revision 发布封装尚未接入",
                enabled: false,
                systemImage: "arrow.up.circle"
            ) {}
            .accessibilityHint("不会创建上传、Job 或 Revision")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(palette.surface)
    }

    private var workflowSection: some View {
        HubSection(title: "导入流程", label: "授权发现与显式上传流程") {
            HubDeliveryTrack(steps: workflowSteps)
        }
    }

    private var workflowSteps: [HubDeliveryStep] {
        let hasSelection = selectedRoot != nil
        let hasReport = report != nil && scannedRoot == selectedRoot
        return [
            HubDeliveryStep(
                id: "scope",
                title: "选择授权目录",
                detail: hasSelection
                    ? "已记录用户选择的 URL；未持久化安全作用域书签。"
                    : "必须通过 NSOpenPanel 选择，不使用默认仓库或 Home。",
                state: hasSelection ? .completed : .current
            ),
            HubDeliveryStep(
                id: "scan",
                title: "按需执行 Core 发现",
                detail: isScanning
                    ? "AgentDiscovery 正在读取已选目录；这不是上传进度。"
                    : hasReport ? "本地扫描已返回；未发起网络请求。" : "只有点击扫描按钮才读取目录内容。",
                state: isScanning ? .current : hasReport ? .completed : hasSelection ? .current : .pending
            ),
            HubDeliveryStep(
                id: "preview",
                title: "预览真实 Discovery 节点",
                detail: hasReport
                    ? "仅展示 logicalRoot、relativePath、kind、digest 与 symlink 文本；不推断可导入资产。"
                    : "扫描后才能预览；不生成示例扫描结果。",
                state: hasReport ? .current : .pending
            ),
            HubDeliveryStep(
                id: "upload",
                title: "上传与发布（待接）",
                detail: "当前没有上传会话、PUT、Finalize、验证 Job 或 Revision 发布封装。",
                state: .pending
            ),
        ]
    }

    private var authorizationSection: some View {
        HubSection(title: "授权范围", label: "用户显式选择的本机目录") {
            if let selectedRoot {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "folder.fill")
                        .foregroundStyle(palette.accent)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(selectedRoot.lastPathComponent)
                            .font(.headline)
                            .foregroundStyle(palette.text)
                        LabeledContent("实际 URL") {
                            Text(selectedRoot.absoluteString)
                                .font(.caption.monospaced())
                                .foregroundStyle(palette.text)
                                .textSelection(.enabled)
                                .multilineTextAlignment(.trailing)
                        }
                        LabeledContent("文件路径") {
                            Text(selectedRoot.path)
                                .font(.caption.monospaced())
                                .foregroundStyle(palette.text)
                                .textSelection(.enabled)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    Spacer()
                    HubBadge(title: "本次已选择", tone: .success, systemImage: "checkmark.circle")
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("用户选择的目录 \(selectedRoot.path)")

                Text("选择目录只保存此 Screen 生命周期内的 URL。扫描时临时使用 security-scoped 访问；未创建持久授权书签，也未读取其他目录。")
                    .importSupportingText(palette)
                Text("现有 AgentDiscovery 同时接收 projectRoot 与 homeRoot。为不越过用户选择范围，两者都使用上面同一个 URL；因此锚点重合时，同一文件可能出现在不同逻辑根下，这不是重复资产判断。")
                    .importSupportingText(palette)
                Text("Core 安全门会拒绝真实 macOS Home、真实 ~/.claude、~/.codex、~/.grok、~/.gemini、~/.agents 及符号链接根。本页保留拒绝原因，不绕过安全门。")
                    .font(.caption)
                    .foregroundStyle(palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HubEmptyState(
                    systemImage: "folder.badge.questionmark",
                    title: "尚未选择目录",
                    message: "没有默认扫描范围，也没有读取当前仓库或 Home。请先通过 NSOpenPanel 明确选择一个目录。"
                ) {
                    HubAction(
                        title: "选择目录…",
                        label: "打开 macOS 目录选择器",
                        role: .secondary,
                        systemImage: "folder"
                    ) {
                        chooseDirectory()
                    }
                }
            }
        }
    }

    private var resultsSection: some View {
        HubSection(title: "本地发现结果", label: "AgentDiscovery 实际返回的节点") {
            if isScanning {
                HStack(spacing: 9) {
                    ProgressView()
                        .controlSize(.small)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("正在扫描已选目录")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(palette.text)
                        Text("这是本地只读发现，不是上传、验证 Job 或发布进度。")
                            .importSupportingText(palette)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("正在执行本地目录扫描，没有上传")
            } else if let report, let scannedRoot, scannedRoot == selectedRoot {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        HubBadge(
                            title: "\(report.nodes.count) 个 Core 节点",
                            tone: .info,
                            systemImage: "list.bullet"
                        )
                        HubBadge(title: "未上传", tone: .neutral, systemImage: "arrow.up.circle")
                        if let scannedAt {
                            Text(scannedAt.formatted(date: .abbreviated, time: .standard))
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                    Text("扫描 URL：\(scannedRoot.absoluteString)")
                        .font(.caption.monospaced())
                        .foregroundStyle(palette.secondaryText)
                        .textSelection(.enabled)
                    Text("rootIdentityDigest：\(report.rootIdentityDigest)")
                        .font(.caption.monospaced())
                        .foregroundStyle(palette.secondaryText)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("文件 \(fileCount(in: report)) · 目录 \(directoryCount(in: report)) · 符号链接 \(symlinkCount(in: report))。这些计数来自 DiscoveryReport，不是可上传资产数。")
                        .importSupportingText(palette)

                    if report.nodes.isEmpty {
                        HubEmptyState(
                            systemImage: "tray",
                            title: "扫描完成，没有发现节点",
                            message: "Core 已成功返回空 nodes。所选目录中可能没有受支持的逻辑根内容；这不是上传结果或资产库查重结果。"
                        )
                    } else {
                        Table(discoveredRows(from: report)) {
                            TableColumn("逻辑根") { row in
                                Text(row.node.logicalRoot)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(palette.text)
                                    .textSelection(.enabled)
                            }
                            TableColumn("相对路径") { row in
                                Text(row.node.relativePath)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(palette.text)
                                    .textSelection(.enabled)
                            }
                            TableColumn("类型") { row in
                                Text(row.node.kind)
                                    .font(.caption)
                                    .foregroundStyle(palette.text)
                            }
                            TableColumn("Digest / Link") { row in
                                Text(digestOrLink(row.node))
                                    .font(.caption.monospaced())
                                    .foregroundStyle(palette.secondaryText)
                                    .textSelection(.enabled)
                            }
                        }
                        .frame(minHeight: min(520, CGFloat(110 + report.nodes.count * 30)))
                        .accessibilityLabel("本次 Core 扫描发现的 \(report.nodes.count) 个节点，尚未上传")
                    }
                }
            } else if selectedRoot != nil {
                HubEmptyState(
                    systemImage: "magnifyingglass",
                    title: "尚未扫描此目录",
                    message: "目录选择本身不会读取资产。点击“扫描所选目录”后才调用 AgentDiscovery；此前没有结果、进度或上传。"
                ) {
                    HubAction(
                        title: "扫描所选目录",
                        label: "扫描当前已选 URL，不上传",
                        role: .secondary,
                        systemImage: "arrow.clockwise"
                    ) {
                        scanSelectedDirectory()
                    }
                }
            } else {
                HubEmptyState(
                    systemImage: "tray",
                    title: "没有扫描结果",
                    message: "尚未选择目录，也没有执行 Core 发现。"
                )
            }
        }
    }

    private var uploadSection: some View {
        HubSection(title: "上传与发布", label: "尚未接入的上传与 Revision 发布") {
            ProjectsImportNotice(
                systemImage: "lock.fill",
                title: "上传封装尚未接入",
                message: model.session.authenticated
                    ? "当前虽已登录，但 AppModel/HubAPI 没有上传会话、对象存储 PUT、Finalize、上传验证或发布 Revision 的界面封装。扫描节点也没有被判定为可导入资产，因此不能提供选择上传或进度。"
                    : "当前未登录，且 AppModel/HubAPI 也没有上传会话、对象存储 PUT、Finalize、上传验证或发布 Revision 的界面封装。扫描只保留本地结果。"
            )
            Text("发现节点不推导标题、slug、资产类型、重复项、依赖、额外读取者或兼容性。上传完成、Revision 发布、编译成功与 Agent 运行验证是不同状态，本页均不伪造。")
                .importSupportingText(palette)
            HStack {
                Spacer()
                HubAction(
                    title: "上传并创建 Revision（待接）",
                    label: "上传和 Revision 发布接口尚未接入",
                    enabled: false,
                    systemImage: "arrow.up.doc"
                ) {}
                .accessibilityHint("扫描结果不会自动上传")
            }
        }
    }

    private func chooseDirectory() {
        guard !isScanning else { return }
        failure = nil

        let panel = NSOpenPanel()
        panel.title = "选择要授权发现的目录"
        panel.message = "只记录你选择的目录 URL。点击“扫描所选目录”后才读取内容；不会自动上传。"
        panel.prompt = "选择目录"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false

        guard panel.runModal() == .OK else { return }
        guard panel.urls.count == 1, let url = panel.urls.first else {
            failure = PresentedFailure(
                code: "DIRECTORY_SELECTION_FAILED",
                message: "目录选择器没有返回唯一 URL。未改变扫描范围，也未执行扫描。",
                status: nil
            )
            return
        }

        selectedRoot = url.standardizedFileURL
        report = nil
        scannedRoot = nil
        scannedAt = nil
        failure = nil
    }

    private func scanSelectedDirectory() {
        guard let selectedRoot, !isScanning else { return }
        isScanning = true
        failure = nil
        report = nil
        scannedRoot = nil
        scannedAt = nil

        let layout = DiscoveryLayout(projectRoot: selectedRoot, homeRoot: selectedRoot)
        Task { @MainActor in
            defer { isScanning = false }
            guard selectedRoot.startAccessingSecurityScopedResource() else {
                failure = PresentedFailure(
                    code: "DIRECTORY_AUTHORIZATION_FAILED",
                    message: "无法取得所选目录的 security-scoped 访问权限。未执行扫描，请重新通过 NSOpenPanel 选择目录。实际 URL：\(selectedRoot.absoluteString)",
                    status: nil
                )
                return
            }
            defer { selectedRoot.stopAccessingSecurityScopedResource() }

            do {
                let discovered = try await Task.detached(priority: .userInitiated) {
                    try AgentDiscovery(layout: layout).discover()
                }.value
                report = discovered
                scannedRoot = selectedRoot
                scannedAt = Date()
            } catch {
                failure = Self.discoveryFailure(error, root: selectedRoot)
            }
        }
    }

    private static func discoveryFailure(_ error: Error, root: URL) -> PresentedFailure {
        if let pathError = error as? DeploymentPathError {
            switch pathError {
            case .refusingRealHome:
                return PresentedFailure(
                    code: "DISCOVERY_REFUSED_REAL_HOME",
                    message: "Core 拒绝扫描真实 macOS Home：\(root.path)。请选择更具体的项目目录；本页不会绕过安全门。",
                    status: nil
                )
            case .refusingRealAgentDirectory(let path):
                return PresentedFailure(
                    code: "DISCOVERY_REFUSED_REAL_AGENT_DIRECTORY",
                    message: "Core 拒绝读取真实 Agent 配置目录 \(path)。现有安全发现不支持此范围，未上传或修改任何文件。",
                    status: nil
                )
            case .symlinkRoot(let name):
                return PresentedFailure(
                    code: "DISCOVERY_SYMLINK_ROOT",
                    message: "Core 拒绝符号链接根 \(name)。请通过 NSOpenPanel 选择实际目录；未执行上传。",
                    status: nil
                )
            case .io(let message):
                return PresentedFailure(
                    code: "DISCOVERY_IO",
                    message: "本地扫描失败：\(message)。请检查目录权限与文件变化；没有上传或创建 Revision。",
                    status: nil
                )
            }
        }
        return PresentedFailure(
            code: "DISCOVERY_FAILED",
            message: "本地扫描失败：\(String(describing: error))。没有上传、Job 或 Revision 结果。",
            status: nil
        )
    }

    private func discoveredRows(from report: DiscoveryReport) -> [ImportDiscoveredRow] {
        report.nodes.map { node in
            ImportDiscoveredRow(
                id: "\(node.logicalRoot)\u{1F}\(node.relativePath)\u{1F}\(node.device):\(node.inode)",
                node: node
            )
        }
    }

    private func digestOrLink(_ node: DiscoveredNode) -> String {
        if let linkTarget = node.linkTarget {
            return "→ \(linkTarget)"
        }
        return node.sha256 ?? "—"
    }

    private func fileCount(in report: DiscoveryReport) -> Int {
        report.nodes.count { $0.kind == "file" }
    }

    private func directoryCount(in report: DiscoveryReport) -> Int {
        report.nodes.count { $0.kind == "directory" }
    }

    private func symlinkCount(in report: DiscoveryReport) -> Int {
        report.nodes.count { $0.kind == "symlink" }
    }
}

private struct ImportDiscoveredRow: Identifiable {
    let id: String
    let node: DiscoveredNode
}

private struct ProjectsImportNotice: View {
    @Environment(\.hubPalette) private var palette

    let systemImage: String
    let title: String
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: systemImage)
                .foregroundStyle(palette.warning)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(palette.text)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.warningSurface, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }
}

private extension View {
    func importSupportingText(_ palette: HubPalette) -> some View {
        font(.caption)
            .foregroundStyle(palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}
