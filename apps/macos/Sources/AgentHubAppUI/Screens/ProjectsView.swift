import AppKit
import AgentHubContract
import AgentHubCore
import AgentHubUI
import SwiftUI

/// Projects come from GET /api/v1/projects. Checkout folders stay on this Mac.
struct ProjectsView: View {
    @Environment(\.hubPalette) private var palette

    @State private var showsDeviceDraft = false
    @State private var showsProjectDraft = false
    @State private var showsMappingDraft = false
    @State private var showsCheckoutSheet = false
    @State private var showsProfileDraft = false
    @State private var checkoutProjectID = ""
    @State private var checkoutNewName = ""
    @State private var checkoutDirectory: URL?

    @State private var deviceName = ""
    @State private var projectName = ""
    @State private var repositoryHint = ""
    @State private var projectID = ""
    @State private var selectedDeviceID: String?
    @State private var worktrees: [ProjectWorktreeDraft] = []
    @State private var panelFailure: PresentedFailure?

    @State private var profileDeviceID: String?
    @State private var profileID = UUID().uuidString
    @State private var profileProduct = "claude"
    @State private var profileSurface = ""
    @State private var profileVersion = ""
    @State private var profileAdapterVersion = ""
    @State private var profileSupport = "unknown"
    @State private var profileEvidenceKind = ""
    @State private var profileEvidenceRef = ""
    @State private var profileEvidenceNote = ""
    @State private var profileRuntimeVerified = false
    @State private var profileCapabilitiesDigest = ""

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
                    availabilityNotice
                    if model.projects.isMutating {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("正在等待服务端确认；完成前不会把草稿标记为已保存。")
                                .projectsSupportingText(palette)
                        }
                    }
                    if let failure = model.projects.failure {
                        HubErrorBanner(failure: failure)
                        if failure.status == 409 {
                            ProjectsNotice(
                                systemImage: "exclamationmark.triangle.fill",
                                tone: .warning,
                                title: "服务端拒绝了过期 generation",
                                message: "本次写入未被确认，界面不会自动重试或覆盖。现有服务端回执保持不变；当前模型没有项目、映射或 Profile 的重新读取接口，因此不会伪造一份更新后的 generation。"
                            )
                        }
                    }
                    if let panelFailure {
                        HubErrorBanner(failure: panelFailure)
                    }
                    projectsSection
                    worktreesSection
                    mappingsSection
                    devicesSection
                    profilesSection
                }
                .padding(20)
            }
        }
        .background(palette.background)
        .navigationTitle("项目与 Agents")
        .sheet(isPresented: $showsDeviceDraft) {
            deviceDraftSheet
        }
        .sheet(isPresented: $showsProjectDraft) {
            projectDraftSheet
        }
        .sheet(isPresented: $showsMappingDraft) {
            mappingDraftSheet
        }
        .sheet(isPresented: $showsCheckoutSheet) {
            checkoutSheet
        }
        .onAppear {
            Task { await model.projects.refreshProjects() }
        }
        .sheet(isPresented: $showsProfileDraft) {
            profileDraftSheet
        }
        .onChange(of: model.projects.devices.map(\.id.raw)) { _, deviceIDs in
            if let selectedDeviceID, !deviceIDs.contains(selectedDeviceID) {
                self.selectedDeviceID = nil
            }
            if let profileDeviceID, !deviceIDs.contains(profileDeviceID) {
                self.profileDeviceID = nil
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("项目与 Agents")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(palette.text)
                Text("选择已有项目或输入名称，再选一个文件夹。应用生成 ID，路径只留在这台 Mac。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
            Spacer()
            HubAction(
                title: "注册设备",
                label: "调用真实设备创建接口",
                enabled: !model.projects.isMutating,
                role: .secondary,
                systemImage: "desktopcomputer"
            ) {
                showsDeviceDraft = true
            }
            HubAction(
                title: "创建项目",
                label: "调用真实项目创建接口",
                enabled: !model.projects.isMutating,
                role: .secondary,
                systemImage: "plus"
            ) {
                showsProjectDraft = true
            }
            HubAction(
                title: "添加本机目录…",
                label: "选择项目和文件夹，由应用生成映射 ID",
                enabled: !model.projects.isMutating,
                role: .secondary,
                systemImage: "folder"
            ) {
                showsCheckoutSheet = true
            }
            HubAction(
                title: "高级映射",
                label: "打开需要手填 ID 的映射表单",
                enabled: !model.projects.isMutating,
                role: .quiet,
                systemImage: "slider.horizontal.3"
            ) {
                showsMappingDraft = true
            }
            HubAction(
                title: "登记 Agent Profile",
                label: "显式填写并写入 Agent Profile，不执行本机探测",
                enabled: !model.projects.isMutating,
                role: .secondary,
                systemImage: "checklist"
            ) {
                showsProfileDraft = true
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(palette.surface)
    }

    private var availabilityNotice: some View {
        ProjectsNotice(
            systemImage: "info.circle.fill",
            tone: .info,
            title: "项目来自服务端列表，目录只记在这台 Mac",
            message: "项目来自 GET /api/v1/projects。本机目录只记在这台 Mac 上，不会上传。DeviceProject 和 AgentProfile 仍没有列表接口，只显示本次会话写入后的回执。部署门仍然关闭，这里不会写入 Agent 目录。"
        )
    }

    private var projectsSection: some View {
        HubSection(title: "项目", label: "GET /api/v1/projects 返回的项目") {
            if model.projects.projects.isEmpty {
                HubEmptyState(
                    systemImage: "folder",
                    title: "还没有项目",
                    message: "项目来自 GET /api/v1/projects。本机目录只在你选择文件夹之后记在这台 Mac 上。"
                ) {
                    HubAction(
                        title: "创建项目",
                        label: "填写并提交真实项目创建请求",
                        enabled: !model.projects.isMutating,
                        role: .secondary,
                        systemImage: "square.and.pencil"
                    ) {
                        showsProjectDraft = true
                    }
                }
            } else {
                ForEach(model.projects.projects, id: \.id.raw) { project in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(project.name)
                                .font(.headline)
                                .foregroundStyle(palette.text)
                            Spacer()
                            HubBadge(title: "服务端已确认", tone: .success, systemImage: "checkmark.circle.fill")
                        }
                        resourceLine("Project ID", project.id.raw)
                        resourceLine("Repository Hint", project.repositoryHint ?? "未提供")
                        resourceLine("本机目录", model.projects.rememberedDirectory(projectID: project.id.raw) ?? "这台 Mac 尚未记下")
                        resourceLine("创建时间", project.createdAt.raw)
                        resourceLine("更新时间", project.updatedAt.raw)
                        HubAction(
                            title: "选择本机目录…",
                            label: "为 \(project.name) 选择文件夹并生成映射",
                            role: .quiet,
                            systemImage: "folder"
                        ) {
                            checkoutProjectID = project.id.raw
                            checkoutNewName = ""
                            showsCheckoutSheet = true
                        }
                    }
                    .padding(.vertical, 6)
                    if project.id != model.projects.projects.last?.id {
                        Divider()
                    }
                }
            }
        }
    }

    private var worktreesSection: some View {
        HubSection(title: "本机目录与 worktree", label: "经 NSOpenPanel 授权的本机路径草稿") {
            Text("日常添加目录用上方的「添加本机目录…」。这里是高级草稿：路径仍不会上传，也不会被当成 localInstanceId。")
                .projectsSupportingText(palette)
            if worktrees.isEmpty {
                HubEmptyState(
                    systemImage: "externaldrive",
                    title: "没有高级路径草稿",
                    message: "选择项目和文件夹后，目录显示在项目卡片上，并且只保存在这台 Mac。高级表单仍可手填多个 worktree 的 ID。"
                ) {
                    HubAction(
                        title: "选择 worktree 目录…",
                        label: "通过 NSOpenPanel 显式选择一个或多个目录",
                        role: .secondary,
                        systemImage: "folder.badge.plus"
                    ) {
                        chooseWorktrees()
                    }
                }
            } else {
                ForEach($worktrees) { $worktree in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "folder")
                            .foregroundStyle(palette.secondaryText)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(worktree.url.lastPathComponent)
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(palette.text)
                            Text(worktree.url.path)
                                .font(.caption.monospaced())
                                .foregroundStyle(palette.text)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("DeviceProject ID：\(worktree.mappingID)")
                                .font(.caption.monospaced())
                                .foregroundStyle(palette.secondaryText)
                                .textSelection(.enabled)
                            Text("Local Instance ID：\(worktree.localInstanceID.isEmpty ? "待填写" : worktree.localInstanceID)")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                                .textSelection(.enabled)
                        }
                        Spacer(minLength: 8)
                        if let mapping = confirmedMapping(for: worktree) {
                            if mappingMatchesCurrentDraft(mapping, worktree: worktree) {
                                HubBadge(title: "当前字段已确认 · gen \(mapping.generation.raw)", tone: .success)
                            } else {
                                HubBadge(title: "已有回执 · 当前草稿未确认", tone: .warning)
                            }
                        } else {
                            HubBadge(title: "未提交", tone: .warning, systemImage: "link")
                        }
                        HubAction(
                            title: "移除",
                            label: "移除路径 \(worktree.url.path) 的本地草稿，不删除服务端资源",
                            role: .quiet,
                            systemImage: "minus.circle"
                        ) {
                            worktrees.removeAll { $0.id == worktree.id }
                        }
                    }
                    .padding(10)
                    .background(palette.subtleSurface, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityElement(children: .contain)
                }
                HStack {
                    HubAction(
                        title: "添加其他 worktree…",
                        label: "通过 NSOpenPanel 添加多个 worktree 路径",
                        role: .secondary,
                        systemImage: "plus"
                    ) {
                        chooseWorktrees()
                    }
                    Spacer()
                    HubAction(
                        title: "填写并保存映射",
                        label: "填写 DeviceProject 字段并调用真实 PUT 接口",
                        enabled: !model.projects.isMutating,
                        role: .secondary
                    ) {
                        showsMappingDraft = true
                    }
                }
            }
        }
    }

    private var mappingsSection: some View {
        HubSection(title: "DeviceProject 回执", label: "本次会话真实 PUT 返回的映射与 generation") {
            if model.projects.deviceProjects.isEmpty {
                Text("本次会话尚未返回 DeviceProject。没有列表 API；空状态不代表服务端没有映射。")
                    .projectsSupportingText(palette)
            } else {
                ForEach(model.projects.deviceProjects, id: \.id.raw) { mapping in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(mapping.id.raw)
                                .font(.callout.monospaced().weight(.semibold))
                                .foregroundStyle(palette.text)
                                .textSelection(.enabled)
                            Spacer()
                            HubBadge(title: "generation \(mapping.generation.raw)", tone: .info)
                        }
                        resourceLine("Device ID", mapping.deviceId.raw)
                        resourceLine("Project ID", mapping.projectId.raw)
                        resourceLine("Local Instance ID", mapping.localInstanceId.raw)
                        resourceLine("更新时间", mapping.updatedAt.raw)
                        Text("此资源不包含本机路径；generation 来自最近一次真实服务端响应，后续 PUT 由 ProjectModel 使用它作为 baseGeneration。")
                            .projectsSupportingText(palette)
                    }
                    .padding(.vertical, 6)
                    if mapping.id != model.projects.deviceProjects.last?.id {
                        Divider()
                    }
                }
            }
        }
    }

    private var devicesSection: some View {
        HubSection(title: "设备", label: "登录会话与真实创建接口返回的设备") {
            if model.projects.devices.isEmpty {
                Text(deviceEmptyMessage)
                    .projectsSupportingText(palette)
            } else {
                ForEach(model.projects.devices, id: \.id.raw) { device in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(device.name)
                                .font(.headline)
                                .foregroundStyle(palette.text)
                            Spacer()
                            HubBadge(
                                title: model.session.thisDeviceID == device.id.raw ? "此 Mac" : (model.session.devices.contains(where: { $0.id == device.id }) ? "来自 /me" : "本次创建"),
                                tone: model.session.thisDeviceID == device.id.raw ? .success : .info
                            )
                        }
                        resourceLine("Device ID", device.id.raw)
                        resourceLine("最近在线", device.lastSeenAt?.raw ?? "尚无记录")
                    }
                    .padding(.vertical, 5)
                    if device.id != model.projects.devices.last?.id {
                        Divider()
                    }
                }
                Text(model.session.thisDeviceID == nil
                     ? "尚未记录此 Mac 的 Device ID。登录时会注册一次并写入本机 Application Support。再点注册会新增另一条设备，不会替换此 Mac。"
                     : "标为「此 Mac」的设备来自本机记录。再注册会新增另一条服务端设备，不会替换此 Mac，也不包含项目路径。")
                    .projectsSupportingText(palette)
            }
            HubAction(
                title: "注册新设备",
                label: "打开真实设备创建表单",
                enabled: !model.projects.isMutating,
                role: .secondary,
                systemImage: "plus"
            ) {
                showsDeviceDraft = true
            }
            if let failure = model.session.failure {
                HubErrorBanner(failure: failure)
            }
        }
    }

    private var profilesSection: some View {
        HubSection(title: "Agent 环境与 Profile", label: "本次会话真实写入的 Agent Profile") {
            if model.projects.profiles.isEmpty {
                HubEmptyState(
                    systemImage: "desktopcomputer.trianglebadge.exclamationmark",
                    title: "本次会话尚未返回 Profile",
                    message: "没有 Profile 列表或本机检测接口。可以显式登记已知产品、版本、支持状态和证据；界面不会扫描文件后伪造检测结果。"
                ) {
                    HubAction(
                        title: "登记 Agent Profile",
                        label: "填写真实 Agent Profile 字段并提交 PUT",
                        enabled: !model.projects.isMutating,
                        role: .secondary,
                        systemImage: "checklist"
                    ) {
                        showsProfileDraft = true
                    }
                }
            } else {
                ForEach(Array(model.projects.profiles.enumerated()), id: \.offset) { index, profile in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("\(profile.product.raw) · \(profile.surface)")
                                .font(.headline)
                                .foregroundStyle(palette.text)
                            Spacer()
                            HubBadge(title: "support: \(profile.support.raw)", tone: .info)
                            HubBadge(
                                title: profile.runtimeVerified ? "运行已验证（按提交值）" : "运行未验证",
                                tone: profile.runtimeVerified ? .success : .warning
                            )
                        }
                        resourceLine("Profile ID", profile.id.raw)
                        resourceLine("Device ID", profile.deviceId.raw)
                        resourceLine("Generation", profile.generation.raw)
                        resourceLine("Version", profile.version)
                        resourceLine("Adapter Version", profile.adapterVersion)
                        resourceLine("Capabilities Digest", profile.capabilitiesDigest?.raw ?? "未提供")
                        if profile.evidence.isEmpty {
                            Text("Evidence：未提供")
                                .projectsSupportingText(palette)
                        } else {
                            ForEach(Array(profile.evidence.enumerated()), id: \.offset) { _, evidence in
                                Text("Evidence \(evidence.kind.raw)：\(evidence.ref ?? "无 ref") · \(evidence.note ?? "无 note")")
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryText)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Text("支持度与 runtimeVerified 均来自服务端返回的 Profile；目录授权、部署回执或文件可见性不会替代运行验证。")
                            .projectsSupportingText(palette)
                    }
                    .padding(.vertical, 6)
                    if index < model.projects.profiles.count - 1 {
                        Divider()
                    }
                }
            }
        }
    }

    private var deviceDraftSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("注册设备")
                .font(.title2.weight(.semibold))
                .foregroundStyle(palette.text)
            Text("这是额外设备，不会替换登录时记下的此 Mac。只有服务端返回 Device 后才加入列表。")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Form {
                HubInput("设备名称", text: $deviceName, prompt: Text("必填"))
                    .accessibilityLabel("设备名称，必填")
            }
            .formStyle(.grouped)
            if deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Label("需要非空设备名称。", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(palette.warning)
            }
            if let failure = model.projects.failure {
                HubErrorBanner(failure: failure)
            }
            Spacer()
            HStack {
                Spacer()
                HubAction(title: "关闭", label: "关闭设备创建表单", role: .secondary) {
                    showsDeviceDraft = false
                }
                HubAction(
                    title: model.projects.isMutating ? "正在创建" : "创建设备",
                    label: "提交真实设备创建请求",
                    enabled: !model.projects.isMutating && !deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    systemImage: "desktopcomputer"
                ) {
                    createDevice()
                }
            }
        }
        .padding(20)
        .frame(width: 520, height: 360)
        .background(palette.background)
    }

    private var projectDraftSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("创建项目")
                .font(.title2.weight(.semibold))
                .foregroundStyle(palette.text)
            Text("调用 ProjectModel.createProject(name:repositoryHint:)。Repository Hint 是显式元数据，不会自动填入本机目录。")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Form {
                HubInput("项目名称", text: $projectName, prompt: Text("必填"))
                    .accessibilityLabel("项目名称，必填")
                HubInput("Repository Hint", text: $repositoryHint, prompt: Text("可选；不自动填入本机路径"))
                    .accessibilityLabel("Repository Hint，可选")
            }
            .formStyle(.grouped)
            if projectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Label("需要非空项目名称。Repository Hint 可留空。", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(palette.warning)
            }
            if let failure = model.projects.failure {
                HubErrorBanner(failure: failure)
            }
            Spacer()
            HStack {
                Spacer()
                HubAction(title: "关闭", label: "关闭项目创建表单", role: .secondary) {
                    showsProjectDraft = false
                }
                HubAction(
                    title: model.projects.isMutating ? "正在创建" : "创建项目",
                    label: "提交真实项目创建请求",
                    enabled: !model.projects.isMutating && !projectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    systemImage: "plus"
                ) {
                    createProject()
                }
            }
        }
        .padding(20)
        .frame(width: 560, height: 390)
        .background(palette.background)
    }

    private var checkoutSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("添加本机目录")
                .font(.title2.weight(.semibold))
                .foregroundStyle(palette.text)
            Text("选择已有项目，或输入一个新名称。再选一个文件夹。应用生成 DeviceProject ID 和 Local Instance ID，路径只留在这台 Mac。")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            HubSelect(
                title: "项目",
                selection: $checkoutProjectID,
                options: [("新建项目", "")] + model.projects.projects.map { ("\($0.name)", $0.id.raw) }
            )
            .disabled(model.projects.isMutating)
            if checkoutProjectID.isEmpty {
                HubInput("新项目名称", text: $checkoutNewName, prompt: Text("必填；不会用文件夹路径充当名称"))
                    .accessibilityLabel("新项目名称")
            }
            HubAction(
                title: checkoutDirectory == nil ? "选择文件夹…" : "更换文件夹…",
                label: "选择一个本机目录",
                enabled: !model.projects.isMutating,
                role: .secondary,
                systemImage: "folder"
            ) {
                chooseCheckoutDirectory()
            }
            if let checkoutDirectory {
                Text(checkoutDirectory.path)
                    .font(.caption.monospaced())
                    .foregroundStyle(palette.text)
                    .textSelection(.enabled)
                Text("此路径不会出现在请求体里。")
                    .projectsSupportingText(palette)
            }
            if let failure = model.projects.failure {
                HubErrorBanner(failure: failure)
            }
            Spacer()
            HStack {
                Spacer()
                HubAction(title: "关闭", label: "关闭本机目录表单", role: .secondary) {
                    showsCheckoutSheet = false
                }
                HubAction(
                    title: model.projects.isMutating ? "正在保存" : "记在这台 Mac",
                    label: "创建项目映射并把目录记在本机",
                    enabled: canSaveCheckout,
                    systemImage: "folder.badge.plus"
                ) {
                    saveCheckout()
                }
            }
        }
        .padding(20)
        .frame(width: 560, height: 420)
        .background(palette.background)
    }

    private var canSaveCheckout: Bool {
        guard !model.projects.isMutating, checkoutDirectory != nil else { return false }
        if checkoutProjectID.isEmpty {
            return !checkoutNewName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return true
    }

    private var mappingDraftSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("DeviceProject 与本机路径")
                .font(.title2.weight(.semibold))
                .foregroundStyle(palette.text)
            Text("每个 worktree 使用独立且显式的 DeviceProject ID 与 Local Instance ID。首次写入由模型使用 baseGeneration 0；已返回的映射使用最后确认的 generation。")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HubSection(title: "共享映射字段", label: "真实 DeviceProject 的目标设备与项目") {
                        HubSelect(title: "设备", selection: $selectedDeviceID,
                            options: [("选择真实设备", String?.none)] + model.projects.devices.map { ("\($0.name) · \($0.id.raw)", Optional($0.id.raw)) })
                        .disabled(model.projects.isMutating)
                        .accessibilityLabel("映射目标设备")
                        if model.projects.devices.isEmpty {
                            Text("当前没有设备可选。可先注册设备或重新登录读取 /me；不会填占位 Device ID。")
                                .projectsSupportingText(palette)
                        }
                        if !model.projects.projects.isEmpty {
                            HubSelect(title: "从本次创建的项目填入", selection: $projectID,
                                options: [("保留手动 Project ID", "")] + model.projects.projects.map { ("\($0.name) · \($0.id.raw)", $0.id.raw) })
                            .disabled(model.projects.isMutating)
                        }
                        HubInput("Project ID", text: $projectID)
                            .textFieldStyle(HubInputStyle())
                            .disabled(model.projects.isMutating)
                            .accessibilityLabel("Project ID，必填")
                        Text("Project ID 可来自本次创建的真实响应，或由你显式提供；没有列表查询或自动发现。")
                            .projectsSupportingText(palette)
                    }

                    HubSection(title: "worktree 与实例 ID", label: "逐项提交的真实 DeviceProject 字段") {
                        HubAction(
                            title: "通过 NSOpenPanel 添加目录…",
                            label: "显式选择一个或多个 worktree 目录",
                            enabled: !model.projects.isMutating,
                            role: .secondary,
                            systemImage: "folder.badge.plus"
                        ) {
                            chooseWorktrees()
                        }
                        if worktrees.isEmpty {
                            Text("尚未选择目录。此处不会默认使用当前仓库、Home 或任何猜测路径。")
                                .projectsSupportingText(palette)
                        } else {
                            ForEach($worktrees) { $worktree in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(worktree.url.path)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(palette.text)
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text("仅本地草稿；此路径不会包含在 PUT 请求中。")
                                        .font(.caption)
                                        .foregroundStyle(palette.warning)
                                    HubInput("DeviceProject ID", text: $worktree.mappingID)
                                        .textFieldStyle(HubInputStyle())
                                        .disabled(model.projects.isMutating)
                                        .accessibilityLabel("路径 \(worktree.url.path) 的 DeviceProject ID")
                                    HubInput(
                                        "Local Instance ID",
                                        text: $worktree.localInstanceID,
                                        prompt: Text("此 worktree 的实例 ID")
                                    )
                                    .textFieldStyle(HubInputStyle())
                                    .disabled(model.projects.isMutating)
                                    .accessibilityLabel("路径 \(worktree.url.path) 的 Local Instance ID")
                                    if let mapping = confirmedMapping(for: worktree) {
                                        Label("上次服务端确认 generation \(mapping.generation.raw)；再次保存会使用它作为 baseGeneration。", systemImage: "checkmark.circle")
                                            .font(.caption)
                                            .foregroundStyle(palette.success)
                                    }
                                    HubAction(
                                        title: "移除此路径",
                                        label: "移除 \(worktree.url.path) 的本地草稿，不删除服务端资源",
                                        enabled: !model.projects.isMutating,
                                        role: .quiet,
                                        systemImage: "minus.circle"
                                    ) {
                                        worktrees.removeAll { $0.id == worktree.id }
                                    }
                                }
                                .padding(9)
                                .background(palette.subtleSurface, in: RoundedRectangle(cornerRadius: 7))
                            }
                        }
                    }

                    if !mappingValidationMessages.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(mappingValidationMessages, id: \.self) { message in
                                Label(message, systemImage: "info.circle")
                                    .font(.caption)
                                    .foregroundStyle(palette.warning)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if let failure = model.projects.failure {
                        HubErrorBanner(failure: failure)
                    }
                    ProjectsNotice(
                        systemImage: "info.circle",
                        tone: .info,
                        title: "逐项等待真实响应",
                        message: "保存会依次调用 putDeviceProject，遇到失败即停止。已成功的项目保留真实回执，其余仍是草稿；只有全部成功才关闭表单。发生冲突时不会自动重试。"
                    )
                }
            }

            HStack {
                Spacer()
                HubAction(title: "关闭", label: "关闭映射表单，不取消服务端任务", role: .secondary) {
                    showsMappingDraft = false
                }
                HubAction(
                    title: model.projects.isMutating ? "正在保存" : "保存全部映射",
                    label: "逐项调用真实 DeviceProject PUT 接口",
                    enabled: !model.projects.isMutating && mappingValidationMessages.isEmpty,
                    systemImage: "arrow.up.doc"
                ) {
                    saveMappings()
                }
            }
        }
        .padding(20)
        .frame(width: 700, height: 680)
        .background(palette.background)
    }

    private var profileDraftSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("登记 Agent Profile")
                .font(.title2.weight(.semibold))
                .foregroundStyle(palette.text)
            Text("此表单只提交你显式提供的声明，不执行版本、Home、能力或运行探测。首次使用 baseGeneration 0，同一 Device / Profile 再次写入使用最后回执 generation。")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HubSection(title: "身份与环境", label: "Agent Profile 标识与产品环境") {
                        HubSelect(title: "设备", selection: $profileDeviceID,
                            options: [("选择真实设备", String?.none)] + model.projects.devices.map { ("\($0.name) · \($0.id.raw)", Optional($0.id.raw)) })
                        .disabled(model.projects.isMutating)
                        HubInput("Profile ID", text: $profileID)
                            .textFieldStyle(HubInputStyle())
                            .disabled(model.projects.isMutating)
                        HubInput("Product", text: $profileProduct)
                            .textFieldStyle(HubInputStyle())
                            .disabled(model.projects.isMutating)
                        HubInput("Surface", text: $profileSurface, prompt: Text("例如 user 或 project；按实际声明填写"))
                            .textFieldStyle(HubInputStyle())
                            .disabled(model.projects.isMutating)
                        HubInput("Agent Version", text: $profileVersion)
                            .textFieldStyle(HubInputStyle())
                            .disabled(model.projects.isMutating)
                        HubInput("Adapter Version", text: $profileAdapterVersion)
                            .textFieldStyle(HubInputStyle())
                            .disabled(model.projects.isMutating)
                        HubInput("Support", text: $profileSupport, prompt: Text("按真实支持状态填写"))
                            .textFieldStyle(HubInputStyle())
                            .disabled(model.projects.isMutating)
                        if let generation = currentProfileGeneration {
                            Text("当前回执 generation：\(generation)，保存时由 ProjectModel 自动作为 baseGeneration。")
                                .projectsSupportingText(palette)
                        } else {
                            Text("当前 Device / Profile 没有本次会话回执，首次保存使用 baseGeneration 0。")
                                .projectsSupportingText(palette)
                        }
                    }

                    HubSection(title: "证据与运行验证", label: "显式提交的 Profile evidence 和 runtimeVerified") {
                        HubInput("Evidence Kind（可选）", text: $profileEvidenceKind)
                            .textFieldStyle(HubInputStyle())
                            .disabled(model.projects.isMutating)
                        HubInput("Evidence Ref（可选）", text: $profileEvidenceRef)
                            .textFieldStyle(HubInputStyle())
                            .disabled(model.projects.isMutating)
                        HubInput("Evidence Note（可选）", text: $profileEvidenceNote, axis: .vertical)
                            .textFieldStyle(HubInputStyle())
                            .disabled(model.projects.isMutating)
                        HubInput("Capabilities SHA-256 Digest（可选）", text: $profileCapabilitiesDigest)
                            .textFieldStyle(HubInputStyle())
                            .disabled(model.projects.isMutating)
                        Toggle("已有实际运行验证，提交 runtimeVerified = true", isOn: $profileRuntimeVerified)
                            .disabled(model.projects.isMutating)
                        Text("此开关不会运行验证，只控制请求中的布尔值。没有实际验证时请保持关闭；支持状态与运行验证是两个独立字段。")
                            .projectsSupportingText(palette)
                    }

                    if !profileValidationMessages.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(profileValidationMessages, id: \.self) { message in
                                Label(message, systemImage: "info.circle")
                                    .font(.caption)
                                    .foregroundStyle(palette.warning)
                            }
                        }
                    }
                    if let failure = model.projects.failure {
                        HubErrorBanner(failure: failure)
                    }
                }
            }

            HStack {
                Spacer()
                HubAction(title: "关闭", label: "关闭 Profile 表单", role: .secondary) {
                    showsProfileDraft = false
                }
                HubAction(
                    title: model.projects.isMutating ? "正在写入" : "写入 Agent Profile",
                    label: "提交真实 Agent Profile PUT，不执行本机检测",
                    enabled: !model.projects.isMutating && profileValidationMessages.isEmpty,
                    systemImage: "arrow.up.doc"
                ) {
                    saveProfile()
                }
            }
        }
        .padding(20)
        .frame(width: 680, height: 680)
        .background(palette.background)
    }

    private var mappingValidationMessages: [String] {
        var messages: [String] = []
        if projectID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            messages.append("需要真实 Project ID；没有项目列表时不能自动选择或编造。")
        }
        if selectedDeviceID == nil {
            messages.append("需要选择一个真实设备。")
        }
        if worktrees.isEmpty {
            messages.append("至少显式选择一个 worktree 目录。")
        }
        let mappingIDs = worktrees.map { $0.mappingID.trimmingCharacters(in: .whitespacesAndNewlines) }
        let instanceIDs = worktrees.map { $0.localInstanceID.trimmingCharacters(in: .whitespacesAndNewlines) }
        if mappingIDs.contains(where: \.isEmpty) {
            messages.append("每个 worktree 都需要显式 DeviceProject ID。")
        }
        if instanceIDs.contains(where: \.isEmpty) {
            messages.append("每个 worktree 都需要独立的 Local Instance ID。")
        }
        let nonEmptyMappingIDs = mappingIDs.filter { !$0.isEmpty }
        if Set(nonEmptyMappingIDs).count != nonEmptyMappingIDs.count {
            messages.append("多个 worktree 不能复用同一个 DeviceProject ID。")
        }
        let nonEmptyInstanceIDs = instanceIDs.filter { !$0.isEmpty }
        if Set(nonEmptyInstanceIDs).count != nonEmptyInstanceIDs.count {
            messages.append("多个 worktree 不能复用同一个 Local Instance ID。")
        }
        return messages
    }

    private var profileValidationMessages: [String] {
        var messages: [String] = []
        if profileDeviceID == nil {
            messages.append("需要选择一个真实设备。")
        }
        let requiredFields = [
            profileID, profileProduct, profileSurface, profileVersion, profileAdapterVersion, profileSupport,
        ]
        if requiredFields.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            messages.append("Profile ID、Product、Surface、Version、Adapter Version 和 Support 均不能为空。")
        }
        let evidenceKind = profileEvidenceKind.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasEvidenceValue = !profileEvidenceRef.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !profileEvidenceNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if evidenceKind.isEmpty && hasEvidenceValue {
            messages.append("填写 Evidence Ref 或 Note 时也需要 Evidence Kind。")
        }
        return messages
    }

    private var currentProfileGeneration: String? {
        guard let profileDeviceID else { return nil }
        return model.projects.profiles.first(where: {
            $0.deviceId.raw == profileDeviceID && $0.id.raw == profileID.trimmingCharacters(in: .whitespacesAndNewlines)
        })?.generation.raw
    }

    private var deviceEmptyMessage: String {
        switch model.session.phase {
        case .signedOut:
            return "尚未登录，当前没有设备数据。这里不是服务端空设备列表；仍可填写名称并由模型返回真实未登录错误。"
        case .loading, .readingCredential, .validatingMe:
            return "正在登录并读取账户与设备，尚无返回数据。"
        case .ready:
            return model.session.authenticated
                ? "/me 与本次创建均未返回设备。可显式注册设备，不会猜测当前 Mac 的 Device ID。"
                : "会话未认证，当前没有设备数据。"
        case .failed:
            return "登录或设备读取失败，当前 devices 为空；请查看下方真实错误。"
        }
    }

    private func resourceLine(_ title: String, _ value: String) -> some View {
        LabeledContent(title) {
            Text(value)
                .font(.caption.monospaced())
                .foregroundStyle(palette.secondaryText)
                .textSelection(.enabled)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func confirmedMapping(for worktree: ProjectWorktreeDraft) -> DeviceProject? {
        model.projects.deviceProjects.first { $0.id.raw == worktree.mappingID }
    }

    private func mappingMatchesCurrentDraft(_ mapping: DeviceProject, worktree: ProjectWorktreeDraft) -> Bool {
        mapping.deviceId.raw == selectedDeviceID
            && mapping.projectId.raw == projectID.trimmingCharacters(in: .whitespacesAndNewlines)
            && mapping.localInstanceId.raw == worktree.localInstanceID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func createDevice() {
        let name = deviceName
        Task {
            guard let device = await model.projects.createDevice(name: name) else { return }
            selectedDeviceID = device.id.raw
            profileDeviceID = device.id.raw
            deviceName = ""
            showsDeviceDraft = false
        }
    }

    private func createProject() {
        let name = projectName
        let hint = repositoryHint
        Task {
            guard let project = await model.projects.createProject(name: name, repositoryHint: hint) else { return }
            projectID = project.id.raw
            projectName = ""
            repositoryHint = ""
            showsProjectDraft = false
        }
    }

    private func saveMappings() {
        guard mappingValidationMessages.isEmpty, let deviceID = selectedDeviceID else { return }
        let projectID = projectID
        let drafts = worktrees
        Task {
            for draft in drafts {
                let result = await model.projects.putDeviceProject(
                    id: draft.mappingID,
                    deviceID: deviceID,
                    projectID: projectID,
                    localInstanceID: draft.localInstanceID
                )
                if result == nil { return }
            }
            showsMappingDraft = false
        }
    }

    private func saveProfile() {
        guard profileValidationMessages.isEmpty, let deviceID = profileDeviceID else { return }
        let kind = profileEvidenceKind.trimmingCharacters(in: .whitespacesAndNewlines)
        let ref = profileEvidenceRef.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = profileEvidenceNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let evidence = kind.isEmpty ? [] : [
            ProfileEvidenceBody(kind: kind, ref: ref.isEmpty ? nil : ref, note: note.isEmpty ? nil : note),
        ]
        let digest = profileCapabilitiesDigest.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            let profile = await model.projects.putAgentProfile(
                deviceID: deviceID,
                profileID: profileID,
                product: profileProduct,
                surface: profileSurface,
                version: profileVersion,
                adapterVersion: profileAdapterVersion,
                support: profileSupport,
                evidence: evidence,
                runtimeVerified: profileRuntimeVerified,
                capabilitiesDigest: digest.isEmpty ? nil : digest
            )
            if profile != nil {
                showsProfileDraft = false
            }
        }
    }

    private func saveCheckout() {
        guard canSaveCheckout, let directory = checkoutDirectory else { return }
        let choice = checkoutProjectID
        let name = checkoutNewName
        Task {
            let projectID: String
            if choice.isEmpty {
                guard let project = await model.projects.createProject(name: name) else { return }
                projectID = project.id.raw
                checkoutProjectID = projectID
            } else {
                projectID = choice
            }
            guard await model.projects.mapCheckout(projectID: projectID, directory: directory) != nil else { return }
            checkoutNewName = ""
            checkoutDirectory = nil
            showsCheckoutSheet = false
        }
    }

    private func chooseCheckoutDirectory() {
        do {
            guard let urls = try DirectorySelectionService().select(.init(
                purpose: .projectPathDraft,
                selection: .single,
                initialDirectory: checkoutDirectory,
                prompt: "选择本机目录"
            )), let url = urls.first else { return }
            checkoutDirectory = url.standardizedFileURL
            panelFailure = nil
        } catch {
            panelFailure = PresentedFailure(
                code: "DIRECTORY_SELECTION_FAILED",
                message: error.localizedDescription,
                status: nil
            )
        }
    }

    private func chooseWorktrees() {
        do {
            guard let urls = try DirectorySelectionService().select(.init(
                purpose: .projectPathDraft,
                selection: .multiple,
                initialDirectory: worktrees.last?.url,
                prompt: "添加路径草稿"
            )) else { return }
            // A path draft is not a read or an access grant. Existence and read
            // permissions are checked only if a later explicit operation needs them.
            for selectedURL in urls {
                let url = selectedURL.standardizedFileURL
                guard !worktrees.contains(where: { $0.url == url }) else { continue }
                worktrees.append(ProjectWorktreeDraft(url: url))
            }
            panelFailure = nil
        } catch {
            panelFailure = PresentedFailure(
                code: "DIRECTORY_SELECTION_FAILED",
                message: error.localizedDescription,
                status: nil
            )
        }
    }
}

private struct ProjectWorktreeDraft: Identifiable {
    let id = UUID()
    let url: URL
    var mappingID = UUID().uuidString
    var localInstanceID = ""
}

private enum ProjectsNoticeTone {
    case info
    case warning
}

private struct ProjectsNotice: View {
    @Environment(\.hubPalette) private var palette

    let systemImage: String
    let tone: ProjectsNoticeTone
    let title: String
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: systemImage)
                .foregroundStyle(foregroundColor)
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
        .background(backgroundColor, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }

    private var foregroundColor: Color {
        switch tone {
        case .info: palette.info
        case .warning: palette.warning
        }
    }

    private var backgroundColor: Color {
        switch tone {
        case .info: palette.infoSurface
        case .warning: palette.warningSurface
        }
    }
}

private extension View {
    func projectsSupportingText(_ palette: HubPalette) -> some View {
        font(.caption)
            .foregroundStyle(palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}
