import AppKit
import AgentHubContract
import AgentHubCore
import AgentHubUI
import Darwin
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
    @State private var isUploading = false
    @State private var isImportingSkill = false
    @State private var assetIDText = ""
    @State private var contentJSON = ""
    @State private var uploadNotice = ""
    @State private var failure: PresentedFailure?

    private let model: AppModel
    private let showsInspector: Bool
    private let onToggleInspector: (() -> Void)?

    init(
        model: AppModel,
        showsInspector: Bool = false,
        onToggleInspector: (() -> Void)? = nil
    ) {
        self.model = model
        self.showsInspector = showsInspector
        self.onToggleInspector = onToggleInspector
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            HubDivider()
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
        .onAppear {
            if assetIDText.isEmpty, let selected = model.browser.selectedID {
                assetIDText = selected
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 1.5) {
                Text("发现本机资产")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
                Text("先显式选择目录，再按需扫描；发现、上传、Revision 发布和运行验证互不等同。")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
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
                title: isImportingSkill ? "正在导入" : "导入为技能",
                label: "把所选目录创建为技能资产和版本，不是安装",
                enabled: canImportSkill,
                systemImage: "square.and.arrow.down"
            ) {
                importSkillDirectory()
            }
            .accessibilityHint("创建资产和版本。不会安装，也不会部署。")
            HubAction(
                title: isUploading ? "正在提交校验" : "上传并提交校验",
                label: "把扫描到的普通文件上传并提交校验，不是部署",
                enabled: canUpload,
                systemImage: "arrow.up.circle"
            ) {
                uploadScannedPackage()
            }
            .accessibilityHint("提交上传校验。扫描本身不会上传。")
            if let onToggleInspector {
                Button(action: onToggleInspector) {
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 13.5, weight: .medium))
                }
                .buttonStyle(HubToolbarButtonStyle())
                .help(showsInspector ? "隐藏检查器" : "显示检查器")
                .accessibilityLabel(showsInspector ? "隐藏检查器" : "显示检查器")
            }
        }
        .padding(.leading, 20)
        .padding(.trailing, 14)
        .frame(height: HubLayout.topBarHeight)
        .background {
            ZStack {
                palette.surface
                HubWindowDragArea()
            }
        }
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
                title: "上传并提交校验",
                detail: uploadNotice.isEmpty
                    ? "填写已有资产 ID 和 Revision content JSON 后，才上传发现到的普通文件。"
                    : uploadNotice,
                state: uploadNotice.isEmpty ? .pending : .completed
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

    private var canImportSkill: Bool {
        model.session.authenticated && selectedRoot != nil && !isImportingSkill && !isUploading
    }

    private var canUpload: Bool {
        model.session.authenticated && scannedRoot != nil && scannedRoot == selectedRoot && report != nil
            && !assetIDText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !contentJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !isUploading && !isScanning
    }

    private var uploadSection: some View {
        HubSection(title: "上传与校验", label: "显式上传发现到的普通文件") {
            Text(model.session.authenticated
                ? "扫描不会上传。填写已有资产 ID，并粘贴与该资产类型匹配的 Revision content JSON。只打包 kind 为 file 的发现节点。"
                : "当前未登录。扫描只保留本地结果，不会上传。")
                .importSupportingText(palette)
            HubInput("资产 ID", text: $assetIDText)
                .textFieldStyle(HubInputStyle())
                .accessibilityLabel("上传目标资产 ID")
            TextEditor(text: $contentJSON)
                .font(.caption.monospaced())
                .frame(minHeight: 88)
                .accessibilityLabel("Revision content JSON")
            if !uploadNotice.isEmpty {
                Text(uploadNotice)
                    .font(.caption.monospaced())
                    .foregroundStyle(palette.text)
                    .textSelection(.enabled)
            }
            Text("「导入为技能」读取所选目录里的 SKILL.md，创建资产和官方版本。这还不是安装。上传路径仍要求粘贴 content JSON，并且不会部署。")
                .importSupportingText(palette)
            Text("Finalize 只提交校验 Job。Job 未成功之前不是已发布，也不是已部署。")
                .importSupportingText(palette)
            HStack {
                Spacer()
                HubAction(
                    title: isUploading ? "正在提交校验" : "上传并提交校验",
                    label: "上传扫描到的普通文件并提交校验",
                    enabled: canUpload,
                    systemImage: "arrow.up.doc"
                ) {
                    uploadScannedPackage()
                }
                .accessibilityHint("不会把扫描说成已发布或已部署")
            }
        }
    }

    private func chooseDirectory() {
        guard !isScanning else { return }
        do {
            guard let urls = try DirectorySelectionService().select(.init(
                purpose: .discoveryRoot,
                selection: .single,
                initialDirectory: selectedRoot,
                prompt: "选择目录"
            )), let url = urls.first else { return }
            selectedRoot = url
            report = nil
            scannedRoot = nil
            scannedAt = nil
            failure = nil
        } catch {
            failure = PresentedFailure(
                code: "DIRECTORY_SELECTION_FAILED",
                message: error.localizedDescription,
                status: nil
            )
        }
    }

    private func importSkillDirectory() {
        guard canImportSkill, let root = selectedRoot else { return }
        isImportingSkill = true
        failure = nil
        uploadNotice = ""
        Task { @MainActor in
            defer { isImportingSkill = false }
            do {
                let draft: SkillPackageDraft
                do {
                    draft = try AccessScope().withAccess(to: [root]) {
                        try LiveSkillPackageImporter().readLocalDirectory(url: root)
                    }
                } catch {
                    throw HubClientError.invalidRequest(SkillPackageEditing.intakeMessage(error))
                }
                guard let slug = Self.skillSlug(draft: draft, directory: root) else {
                    throw HubClientError.invalidRequest("目录名和 SKILL.md 的 name 都不是合法 slug。")
                }
                let issues = SkillPackageEditing.issues(files: draft.files, slug: slug)
                if !issues.isEmpty {
                    throw HubClientError.invalidRequest(issues.joined(separator: "\n"))
                }
                let content = try SkillRevisionContent.json(from: draft)
                guard let api = model.session.api else {
                    throw HubClientError.invalidRequest("未登录。")
                }
                let markdown = draft.files.first { $0.relativePath == "SKILL.md" }?.text ?? ""
                let parsed = SkillFrontmatterParser.parse(markdown)
                let title = parsed.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                    ? parsed.name!.trimmingCharacters(in: .whitespacesAndNewlines)
                    : slug
                let description = parsed.description?.trimmingCharacters(in: .whitespacesAndNewlines)
                let asset = try await api.createAsset(
                    CreateAssetRequest(
                        kind: "skill",
                        slug: slug,
                        title: title,
                        description: description?.isEmpty == false ? description : nil,
                        tags: [],
                        favorite: false,
                        source: nil
                    ),
                    idempotencyKey: model.session.runtime.idempotencyKey()
                )
                let revision = try await api.createRevision(
                    assetId: asset.id.raw,
                    request: CreateRevisionRequest(baseRevisionId: nil, content: content),
                    idempotencyKey: model.session.runtime.idempotencyKey()
                )
                uploadNotice = "已创建资产 \(asset.id.raw)，版本 \(revision.id.raw)。这还不是安装。"
            } catch {
                failure = HubFailureMap.present(error)
            }
        }
    }

    private static func skillSlug(draft: SkillPackageDraft, directory: URL) -> String? {
        let markdown = draft.files.first { $0.relativePath == "SKILL.md" || $0.relativePath.hasSuffix("/SKILL.md") }?.text ?? ""
        let parsed = SkillFrontmatterParser.parse(markdown)
        if let name = parsed.name {
            let fromName = slugify(name)
            if isSlug(fromName) { return fromName }
        }
        let fromDirectory = slugify(directory.lastPathComponent)
        return isSlug(fromDirectory) ? fromDirectory : nil
    }

    private static func slugify(_ raw: String) -> String {
        var result = ""
        var pendingHyphen = false
        for scalar in raw.lowercased().unicodeScalars {
            let code = scalar.value
            let isAlpha = (97...122).contains(code)
            let isDigit = (48...57).contains(code)
            if isAlpha || isDigit {
                if pendingHyphen, !result.isEmpty { result.append("-") }
                pendingHyphen = false
                result.unicodeScalars.append(scalar)
            } else if scalar == " " || scalar == "-" || scalar == "_" {
                pendingHyphen = true
            }
        }
        return result
    }

    private static func isSlug(_ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        var sawCharacter = false
        var pendingHyphen = false
        for scalar in value.unicodeScalars {
            if scalar == "-" {
                if !sawCharacter || pendingHyphen { return false }
                pendingHyphen = true
                continue
            }
            let code = scalar.value
            guard (97...122).contains(code) || (48...57).contains(code) else { return false }
            sawCharacter = true
            pendingHyphen = false
        }
        return sawCharacter && !pendingHyphen
    }

    private func uploadScannedPackage() {
        guard canUpload, let root = selectedRoot, let report, scannedRoot == root else { return }
        let assetID = assetIDText.trimmingCharacters(in: .whitespacesAndNewlines)
        let json = contentJSON
        isUploading = true
        failure = nil
        uploadNotice = ""
        let layout = DiscoveryLayout(projectRoot: root, homeRoot: root)
        Task { @MainActor in
            defer { isUploading = false }
            do {
                guard let content = try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)) else {
                    throw HubClientError.invalidRequest("content JSON 无法解析。")
                }
                let files = try AccessScope().withAccess(to: [root]) {
                    try packageFiles(report: report, layout: layout, root: root)
                }
                guard let api = model.session.api else {
                    throw HubClientError.invalidRequest("未登录。")
                }
                let archive = try UstarArchive.encode(files: files)
                let created = try await api.createUpload(
                    CreateUploadRequest(
                        assetId: assetID,
                        baseRevisionId: nil,
                        contentDigest: HubDigest.sha256Hex(archive),
                        byteLength: archive.count,
                        fileCount: files.count,
                        content: content
                    ),
                    idempotencyKey: model.session.runtime.idempotencyKey()
                )
                try await api.putUploadBytes(archive, to: created.put.url)
                let job = try await api.finalizeUpload(
                    id: created.upload.id.raw,
                    idempotencyKey: model.session.runtime.idempotencyKey()
                )
                uploadNotice = "upload \(created.upload.id.raw)\njob \(job.id.raw) \(job.type.raw)\n已提交校验，不是已发布，也不是已部署。"
            } catch {
                failure = HubFailureMap.present(error)
            }
        }
    }

    private func packageFiles(report: DiscoveryReport, layout: DiscoveryLayout, root: URL) throws -> [UstarArchive.File] {
        var digests: [String: String] = [:]
        var files: [UstarArchive.File] = []
        for node in report.nodes where node.kind == "file" {
            guard let logicalRoot = LogicalRoot(rawValue: node.logicalRoot) else {
                throw HubClientError.invalidRequest("发现节点的逻辑根无法识别。")
            }
            if let previous = digests[node.relativePath] {
                if previous != node.sha256 {
                    throw HubClientError.invalidRequest("同一相对路径有冲突的摘要。")
                }
                continue
            }
            digests[node.relativePath] = node.sha256
            let fileURL = layout.anchorDirectory(for: logicalRoot).appending(path: node.relativePath)
            let rootPath = root.standardizedFileURL.path
            let path = fileURL.standardizedFileURL.path
            let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
            guard path == rootPath || path.hasPrefix(prefix) else {
                throw HubClientError.invalidRequest("文件超出所选目录。")
            }
            let fd = Darwin.open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            if fd < 0 { throw HubClientError.invalidRequest("无法读取普通文件 \(node.relativePath)。") }
            defer { _ = Darwin.close(fd) }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while true {
                let count = Darwin.read(fd, &buffer, buffer.count)
                if count == 0 { break }
                if count < 0 { throw HubClientError.invalidRequest("读取 \(node.relativePath) 失败。") }
                data.append(buffer, count: count)
            }
            files.append(UstarArchive.File(path: node.relativePath, bytes: data))
        }
        if files.isEmpty { throw HubClientError.invalidRequest("这次扫描没有可上传的普通文件。") }
        return files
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
            do {
                let discovered = try await AccessScope().withAccess(to: [selectedRoot]) {
                    try Task.checkCancellation()
                    let scan = Task.detached(priority: .userInitiated) {
                        try Task.checkCancellation()
                        return try AgentDiscovery(layout: layout).discover()
                    }
                    let result = try await withTaskCancellationHandler {
                        try await scan.value
                    } onCancel: {
                        scan.cancel()
                    }
                    try Task.checkCancellation()
                    return result
                }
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
