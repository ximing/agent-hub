import AgentHubContract
import AgentHubUI
import Foundation
import SwiftUI

/// Deployment UI for the binding and debug-only capabilities in the current models.
///
/// The existing `DeployModel.attempt(asset:)` combines plan, begin, download and
/// sandbox writes. This view makes that limitation explicit and inserts a separate
/// local review and confirmation step instead of pretending those operations are
/// independently controllable.
struct DeploymentView: View {
    @Environment(\.hubPalette) private var palette
    @FocusState private var fieldFocus: HubFieldFocus?
    @State private var showsExecutionReview = false
    @State private var isExecuting = false
    @State private var hasConfirmedExecution = false
    @State private var isSubmittingBinding = false

    private let model: AppModel
    private let shell: HubShellState

    init(model: AppModel, shell: HubShellState) {
        self.model = model
        self.shell = shell
    }

    var body: some View {
        VStack(spacing: 0) {
            deploymentBoundary
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    pageHeader
                    assetSection
                    bindingSection
                    planSection
                    sandboxSection
                    receiptSection
                }
                .padding(20)
            }
        }
        .background(palette.background)
        .navigationTitle("部署与同步")
        .onAppear {
            Task { await model.projects.refreshProjects() }
        }
        .sheet(isPresented: $showsExecutionReview) {
            executionReview
        }
    }

    private var deploymentBoundary: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(palette.success)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("技能落盘已开放")
                            .font(.headline)
                            .foregroundStyle(palette.text)
                        HubBadge(
                            title: model.deploy.localGateTitle,
                            tone: .success,
                            systemImage: "checkmark.circle"
                        )
                        HubBadge(title: "运行验证：尚未验证", tone: .neutral)
                    }
                    Text(model.deploy.localGateMessage)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 3) {
                    Text("当前本地结果")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                    Text(model.deploy.statusTitle)
                        .font(.headline)
                        .foregroundStyle(palette.text)
                        .accessibilityLabel("部署状态 \(model.deploy.statusTitle)")
                }
            }

            HStack(alignment: .top, spacing: 6) {
                Text("调试沙盒")
                    .foregroundStyle(palette.secondaryText)
                Text(debugSandboxRoot)
                    .font(.caption.monospaced())
                    .foregroundStyle(palette.text)
                    .textSelection(.enabled)
                Spacer(minLength: 8)
                Text(model.deploy.sandboxPath.isEmpty ? "本次写入路径：尚未返回" : "本次写入路径：\(model.deploy.sandboxPath)")
                    .foregroundStyle(palette.secondaryText)
                    .textSelection(.enabled)
                    .multilineTextAlignment(.trailing)
            }
            .font(.caption)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(palette.infoSurface)
        .accessibilityElement(children: .contain)
    }

    private var pageHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("部署与同步")
                .font(.largeTitle.weight(.semibold))
                .foregroundStyle(palette.text)
            Text("绑定、计划、文件写入、回执和运行验证是不同状态。当前只能执行明确确认后的调试沙盒流程，不能安装到真实 Agent 配置。")
                .font(.callout)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var assetSection: some View {
        HubSection(title: "交付资产", label: "选择交付资产") {
            LabeledContent("资产") {
                HubSelect(title: "资产", selection: SwiftUI.Binding(
                    get: { model.browser.selectedID },
                    set: { if let id = $0 { proposeSharedAssetSelection(id, model: model, shell: shell) } }
                ),
                    options: [("请选择资产", String?.none)] + model.browser.assets.map { ("\($0.title) · \($0.kind.raw)", Optional($0.id.raw)) }, showsTitle: false)
                .labelsHidden()
                .frame(maxWidth: 360)
                .accessibilityLabel("交付资产")
            }

            if let asset = selectedAsset {
                VStack(alignment: .leading, spacing: 4) {
                    Text(asset.slug)
                        .font(.body.monospaced())
                        .foregroundStyle(palette.text)
                        .textSelection(.enabled)
                    Text("Asset ID \(asset.id.raw) · Head \(asset.headRevisionId?.raw ?? "无")")
                        .font(.caption.monospaced())
                        .foregroundStyle(palette.secondaryText)
                        .textSelection(.enabled)
                }
                if selectedIsPrompt {
                    capabilityNotice(
                        title: "Prompt 不可部署",
                        detail: "Prompt 只支持正文填写与复制，不生成伪原生安装文件，也不能写入调试沙盒。可以单独建立 prompt-copy 管理绑定，但调试执行入口保持不可用。",
                        tone: .warning
                    )
                } else if !selectedKindIsKnown {
                    capabilityNotice(
                        title: "未知资产类型不可部署",
                        detail: "当前模型没有该类型的安装文件映射，不会猜测目标路径。",
                        tone: .warning
                    )
                }
            } else {
                Text(model.browser.assets.isEmpty ? "当前列表没有资产。可读取现有资产列表；空列表不代表服务端没有资产。" : "请从当前已加载的资产中选择一项。")
                    .supportingText(palette)
            }

            HStack {
                Spacer()
                HubAction(
                    title: model.browser.phase == .loading ? "正在读取" : "刷新资产列表",
                    label: "刷新当前类型资产列表",
                    enabled: model.browser.phase != .loading,
                    role: .secondary,
                    systemImage: "arrow.clockwise"
                ) {
                    Task { await model.browser.load() }
                }
            }
            if let failure = model.browser.failure {
                HubErrorBanner(failure: failure)
            }
        }
    }

    private var bindingSection: some View {
        HubSection(title: "1. 创建绑定与订阅", label: "创建绑定与订阅") {
            Text("选择资产、全局或一个项目，以及 Claude 或 Grok。应用填写 ID 和 nativeEntry，并订阅这台 Mac。这不是安装。Prompt 只复制正文。")
                .supportingText(palette)

            LabeledContent("目标产品") {
                HubSelect(title: "目标产品", selection: Bindable(model.binding).product,
                    options: [("Claude Code", "claude"), ("Grok Build", "grok"), ("Codex", "codex"), ("Antigravity", "antigravity")], showsTitle: false)
                .labelsHidden()
                .frame(maxWidth: 260)
                .accessibilityLabel("绑定目标产品")
            }

            LabeledContent("范围") {
                HubSegmentedControl(title: "范围", selection: Bindable(model.binding).scope,
                    options: [("项目级", "project"), ("用户级", "user")])
                .labelsHidden()
                .frame(maxWidth: 260)
                .accessibilityLabel("绑定范围")
            }

            if model.binding.scope == "project" {
                HubSelect(
                    title: "项目",
                    selection: Bindable(model.binding).projectID,
                    options: [("选择项目", "")] + model.projects.projects.map { ("\($0.name)", $0.id.raw) }
                )
                .accessibilityLabel("绑定项目")
            }
            Text(plannedInstallText)
                .supportingText(palette)
            if let bindingBlockedReason {
                Text(bindingBlockedReason)
                    .supportingText(palette)
            }

            LabeledContent("版本策略") {
                HubRadioGroup(title: "版本策略", selection: Bindable(model.binding).revisionMode,
                    options: [("Pinned（默认）", .pinned), ("FollowLatest", .followLatest)])
                .labelsHidden()
                .frame(maxWidth: 300)
                .accessibilityLabel("绑定版本策略")
            }
            if model.binding.revisionMode == .pinned {
                HubInput(
                    "固定 Revision ID（留空使用当前 Head）",
                    text: SwiftUI.Binding(
                        get: { model.binding.pinnedRevisionID ?? "" },
                        set: { model.binding.pinnedRevisionID = $0.isEmpty ? nil : $0 }
                    )
                )
                .textFieldStyle(HubInputStyle())
                .accessibilityLabel("固定 Revision ID，留空使用资产当前 Head")
            }
            Text(model.binding.revisionMode == .pinned
                ? "Pinned 只固定版本，不安装。留空时优先使用所选资产当前 Head，并通过真实读取补全；不会伪造 Revision。"
                : "FollowLatest 绑定随后续 Head 推进；它仍只是管理关系，不等于安装或运行验证。")
                .supportingText(palette)

            if model.binding.accepted, let bindingID = model.binding.bindingID {
                VStack(alignment: .leading, spacing: 5) {
                    HubBadge(title: "Bound · 管理关系已建立", tone: .success, systemImage: "link")
                    Text(bindingID)
                        .font(.caption.monospaced())
                        .foregroundStyle(palette.text)
                        .textSelection(.enabled)
                    Text("本机安装状态：\(model.binding.statusTitle)。绑定成功不是安装、文件写入或运行验证。")
                        .supportingText(palette)
                }
            } else if model.binding.attempted {
                Text("本次绑定未被确认；本机安装状态：\(model.binding.statusTitle)。创建请求结果不明时不要盲目重试。")
                    .supportingText(palette)
            }
            if let failure = model.binding.failure {
                HubErrorBanner(failure: failure)
            }

            if let subscriptionID = model.binding.subscriptionID {
                Text(subscriptionID)
                    .font(.caption.monospaced())
                    .foregroundStyle(palette.text)
                    .textSelection(.enabled)
            }
            if !model.binding.subscriptionStatus.isEmpty {
                Text(model.binding.subscriptionStatus).supportingText(palette)
            }
            HStack {
                Spacer()
                HubAction(
                    title: isSubmittingBinding ? "正在处理云端关系" : (selectedAsset.map { model.binding.canRetrySubscription(for: $0) } == true ? "重试此 Mac 订阅" : "创建绑定并订阅此 Mac"),
                    label: selectedAsset.map { model.binding.canRetrySubscription(for: $0) } == true ? "保留已有绑定，仅重试此 Mac 订阅" : "创建绑定并订阅此 Mac，不写入 Agent 目录",
                    enabled: bindingBlockedReason == nil && !isSubmittingBinding,
                    systemImage: "link"
                ) {
                    guard let asset = selectedAsset else { return }
                    isSubmittingBinding = true
                    Task {
                        await model.binding.submitAndSubscribe(asset: asset)
                        isSubmittingBinding = false
                    }
                }
            }
        }
    }

    private var plannedInstallText: String {
        guard let asset = selectedAsset else {
            return "先选择资产。这里只显示计划路径，不会写入。"
        }
        guard case .known(.skill) = asset.kind else {
            if case .known(.prompt) = asset.kind {
                return "Prompt 只复制正文，没有安装路径。"
            }
            return "命令和规则仍关闭，这里不会写入 Agent 目录。"
        }
        if model.binding.scope == "user" {
            return "逻辑根 agentsUserSkills / \(asset.slug)。技能门已开放。这个界面仍不会写入该目录。"
        }
        let projectID = model.binding.projectID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !projectID.isEmpty, let directory = model.projects.rememberedDirectory(projectID: projectID) else {
            return "这台 Mac 还没有记下该项目的目录。技能门已开放。这个界面仍不会写入。"
        }
        return "计划路径 \(directory)/.agents/skills/\(asset.slug)。技能门已开放。这个界面仍不会写入该目录。"
    }

    private var bindingBlockedReason: String? {
        guard let asset = selectedAsset else { return "先选择一个资产。" }
        guard case let .known(kind) = asset.kind else {
            return "这个类型还不能安装到所选 Agent。Prompt 只复制正文。"
        }
        guard BindingModel.installEntry(kind: kind, product: model.binding.product) != nil else {
            return "这个类型还不能安装到所选 Agent。Prompt 只复制正文。"
        }
        if model.binding.scope == "project", model.binding.projectID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "先选择一个项目。"
        }
        return nil
    }

    private var planSection: some View {
        HubSection(title: "2. 生成计划 / Begin", label: "生成计划与 Begin 状态") {
            Text("先进行本机条件检查并打开独立审阅 Sheet。该检查不请求服务端、不生成 DeploymentPlan，也不代表计划已冻结或批准。")
                .supportingText(palette)

            LabeledContent("Plan 请求") {
                Text(planAttemptTitle)
                    .foregroundStyle(palette.text)
            }
            LabeledContent("Begin 请求") {
                Text(beginAttemptTitle)
                    .foregroundStyle(palette.text)
            }
            Text(HubClientGap.deploymentPlanBody)
                .supportingText(palette)
            if let plan = model.deploy.reviewedPlan {
                LabeledContent("planDigest") {
                    Text(plan.planDigest.raw)
                        .font(.caption.monospaced())
                        .foregroundStyle(palette.text)
                        .textSelection(.enabled)
                }
                LabeledContent("owners") {
                    Text("\(plan.ownerSet.count)")
                        .foregroundStyle(palette.text)
                }
                LabeledContent("operations") {
                    Text("\(plan.operations.count)")
                        .foregroundStyle(palette.text)
                }
                ForEach(Array(plan.operations.enumerated()), id: \.offset) { _, operation in
                    Text("\(operation.kind.raw) \(operation.logicalPath.root.raw)/\(operation.logicalPath.relativePath)")
                        .font(.caption.monospaced())
                        .foregroundStyle(palette.secondaryText)
                        .textSelection(.enabled)
                }
                Text("计划已返回。Begin 尚未执行，这不是批准，也不是安装。")
                    .supportingText(palette)
            } else {
                Text("只生成计划不会 Begin，不会下载，也不会写调试沙盒里的产物。")
                    .supportingText(palette)
            }

            HStack {
                HubAction(
                    title: "只生成计划",
                    label: "只调用 createDeploymentPlan，不 Begin",
                    enabled: !isExecuting && model.deploy.phase != .loading,
                    role: .secondary,
                    systemImage: "list.bullet.rectangle"
                ) {
                    let asset = selectedAsset
                    Task { await model.deploy.previewPlan(asset: asset) }
                }
                HubAction(
                    title: "Begin 已审阅的计划",
                    label: "Begin 刚才生成的计划，不是安装",
                    enabled: model.deploy.reviewedPlan != nil && !isExecuting && model.deploy.phase != .loading,
                    role: .secondary,
                    systemImage: "arrow.forward.circle"
                ) {
                    Task { await model.deploy.beginReviewedPlan() }
                }
                Spacer()
                HubAction(
                    title: "检查条件并审阅",
                    label: "检查本机条件并审阅调试执行边界",
                    enabled: !isExecuting && model.deploy.phase != .loading,
                    role: .secondary,
                    systemImage: "checklist"
                ) {
                    presentExecutionReview()
                }
            }
        }
    }

    private var sandboxSection: some View {
        HubSection(title: "3. 下载 / 写入调试沙盒", label: "下载并写入调试沙盒") {
            LabeledContent("写入环境") {
                HubBadge(title: "仅调试沙盒", tone: .info, systemImage: "shippingbox")
            }
            LabeledContent("目标根目录") {
                Text(debugSandboxRoot)
                    .font(.caption.monospaced())
                    .foregroundStyle(palette.text)
                    .textSelection(.enabled)
                    .multilineTextAlignment(.trailing)
            }
            LabeledContent("当前本地结果") {
                Text(model.deploy.statusTitle)
                    .foregroundStyle(palette.text)
            }
            if !model.deploy.sandboxPath.isEmpty {
                LabeledContent("本次写入路径") {
                    Text(model.deploy.sandboxPath)
                        .font(.caption.monospaced())
                        .foregroundStyle(palette.text)
                        .textSelection(.enabled)
                        .multilineTextAlignment(.trailing)
                }
            }
            Text("只有用户在审阅 Sheet 中再次确认后，才调用现有 attempt(asset:)。该调用会下载构件并可能写入沙盒；不会写真实 Agent 配置，也不会改称为正式安装。")
                .supportingText(palette)

            HStack {
                if isExecuting || model.deploy.phase == .loading {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在执行完整调试链")
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer()
                HubAction(
                    title: "审阅并确认调试执行",
                    label: "审阅并确认完整调试沙盒执行",
                    enabled: !isExecuting && model.deploy.phase != .loading,
                    role: .secondary,
                    systemImage: "arrow.down.doc"
                ) {
                    presentExecutionReview()
                }
            }
        }
    }

    private var receiptSection: some View {
        HubSection(title: "4. 回执 / 运行验证", label: "回执与运行验证") {
            LabeledContent("运行状态") {
                HubBadge(title: "Not verified", tone: .neutral, systemImage: "questionmark.circle")
            }
            LabeledContent("独立回执查询 / 上报") {
                HubBadge(title: "待接", tone: .neutral, systemImage: "minus.circle")
            }
            Text("当前只展示 DeployModel 暴露的本次 attempt 结果，不据此创建 Receipt ID、历史记录或 Agent 加载结论。文件写入后依然未做运行验证。")
                .supportingText(palette)
            if let code = model.deploy.serverCode {
                LabeledContent("本次结果码") {
                    Text(code)
                        .font(.body.monospaced())
                        .foregroundStyle(model.deploy.phase == .refused ? palette.error : palette.text)
                        .textSelection(.enabled)
                }
            }
            if !model.deploy.serverMessage.isEmpty {
                Text(model.deploy.serverMessage)
                    .font(.callout)
                    .foregroundStyle(palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            } else {
                Text("尚无本次执行结果。")
                    .supportingText(palette)
            }
        }
    }

    private var executionReview: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("检查并确认调试执行")
                                .font(.title2.weight(.semibold))
                                .foregroundStyle(palette.text)
                            Spacer()
                            HubBadge(title: "非正式安装", tone: .warning, systemImage: "lock.fill")
                        }
                        Text("第一步是本机条件预检；第二步由你明确确认。确认前不会调用 DeployModel.attempt，也不会生成计划或写文件。")
                            .font(.callout)
                            .foregroundStyle(palette.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    GroupBox("执行对象") {
                        VStack(alignment: .leading, spacing: 8) {
                            if let asset = selectedAsset {
                                LabeledContent("资产") {
                                    Text("\(asset.title) · \(asset.kind.raw)")
                                        .foregroundStyle(palette.text)
                                }
                                LabeledContent("Asset ID") {
                                    Text(asset.id.raw)
                                        .font(.caption.monospaced())
                                        .textSelection(.enabled)
                                }
                            } else {
                                Text("未选择资产。")
                                    .foregroundStyle(palette.error)
                            }
                            LabeledContent("调试目标") {
                                Text("Claude · user（DeployModel 固定）")
                                    .foregroundStyle(palette.text)
                            }
                            LabeledContent("独立绑定表单版本") {
                                Text(model.binding.revisionMode == .pinned ? "Pinned（默认）" : "FollowLatest")
                                    .foregroundStyle(palette.text)
                            }
                            LabeledContent("调试 attempt 内部版本") {
                                Text("FollowLatest（DeployModel 固定，不读取上方表单）")
                                    .foregroundStyle(palette.text)
                            }
                            Text("绑定表单中的产品、项目范围、项目 ID 和 nativeEntry 只用于上方的独立绑定请求；当前调试 attempt 不读取这些表单值。")
                                .supportingText(palette)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    GroupBox("本机条件预检 · 不是服务端 Plan") {
                        VStack(alignment: .leading, spacing: 10) {
                            DeploymentCheckRow(
                                title: "已选择可调试资产",
                                passed: hasDeployableAsset,
                                detail: selectedIsPrompt ? "Prompt 明确不可部署，只支持复制。" : "Command、Skill 或 Rule 使用现有调试映射；未知类型不支持。"
                            )
                            DeploymentCheckRow(
                                title: "实时会话与设备可用",
                                passed: model.session.authenticated && model.session.api is LiveHubAPI && !model.session.devices.isEmpty,
                                detail: "attempt(asset:) 要求 LiveHubAPI，并使用 /me 返回的第一台设备；没有设备时不会执行。"
                            )
                            DeploymentCheckRow(
                                title: "写入边界为调试沙盒",
                                passed: true,
                                detail: debugSandboxRoot
                            )
                            DeploymentCheckRow(
                                title: "此确认不写真实 Agent 配置",
                                passed: true,
                                detail: "确认后的写入只进入调试沙盒。\(model.deploy.localGateMessage)"
                            )
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    capabilityNotice(
                        title: "计划检查能力的真实边界",
                        detail: "目前没有独立生成并保留 Plan 的模型接口。确认后，同一次 attempt 会依次创建内部绑定与订阅、编译、请求 Plan / Begin、下载并写入。因而这里不能声称服务端计划已经生成、冻结或核验；若需逐步计划审批，必须先扩展 ViewModel。",
                        tone: .warning
                    )

                    GroupBox("持续安全边界") {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("技能编译门已开放。此确认只写入调试沙盒。")
                                .foregroundStyle(palette.text)
                            Text("沙盒：\(debugSandboxRoot)")
                                .font(.caption.monospaced())
                                .foregroundStyle(palette.text)
                                .textSelection(.enabled)
                            Text("结果状态：\(model.deploy.statusTitle) · 运行验证：Not verified")
                                .foregroundStyle(palette.text)
                        }
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if hasConfirmedExecution {
                        Text(isExecuting ? "正在执行。关闭 Sheet 不会取消服务端任务或已经开始的本地操作。" : "本次 attempt 已结束。请关闭 Sheet 后查看真实结果；不要在结果不明时盲目重试。")
                            .supportingText(palette)
                    }
                }
                .padding(22)
            }

            Divider()
            HStack(spacing: 10) {
                Text("确认不是 Plan 审批；运行验证仍待接")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                Spacer()
                HubAction(
                    title: isExecuting ? "关闭（不取消）" : "关闭",
                    label: isExecuting ? "关闭审阅，不取消任务" : "关闭审阅",
                    role: .secondary
                ) {
                    showsExecutionReview = false
                }
                HubAction(
                    title: isExecuting ? "正在执行完整调试链" : (hasConfirmedExecution ? "本次已确认执行" : "确认执行完整调试链"),
                    label: "确认调用调试部署并写入沙盒，不是正式安装",
                    enabled: canExecute && !isExecuting && !hasConfirmedExecution && model.deploy.phase != .loading,
                    systemImage: "play.fill"
                ) {
                    startDebugAttempt()
                }
            }
            .padding(14)
            .background(palette.surface)
        }
        .frame(minWidth: 660, idealWidth: 700, minHeight: 650, idealHeight: 700)
        .background(palette.background)
    }

    private var selectedAsset: Asset? {
        guard let selectedID = model.browser.selectedID else { return nil }
        return model.browser.assets.first { $0.id.raw == selectedID }
    }

    private var selectedIsPrompt: Bool {
        guard let asset = selectedAsset, case .known(.prompt) = asset.kind else { return false }
        return true
    }

    private var selectedKindIsKnown: Bool {
        guard let asset = selectedAsset else { return false }
        if case .known = asset.kind { return true }
        return false
    }

    private var hasDeployableAsset: Bool {
        guard let asset = selectedAsset, case let .known(kind) = asset.kind else { return false }
        return kind != .prompt
    }

    private var canExecute: Bool {
        hasDeployableAsset
            && model.session.authenticated
            && model.session.api is LiveHubAPI
            && !model.session.devices.isEmpty
    }

    private var debugSandboxRoot: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AgentHub/debug-sandbox", isDirectory: true)
            .path
    }

    private var planAttemptTitle: String {
        if model.deploy.beginAttempted { return "已返回 Plan，并已发起 Begin" }
        if model.deploy.planAttempted, model.deploy.phase == .loading { return "正在请求 Plan" }
        if model.deploy.planAttempted { return "已尝试；未进入 Begin，不能确认 Plan 成功" }
        return "尚未发起"
    }

    private var beginAttemptTitle: String {
        if model.deploy.phase == .notExecuted { return "Begin 已返回；正式本地执行仍未接通" }
        if model.deploy.beginAttempted, model.deploy.phase == .loading { return "已发起 Begin；后续下载或写入仍在进行" }
        if model.deploy.beginAttempted { return "已发起；后续结果未完成，详见本次结果" }
        return "尚未发起"
    }

    private func presentExecutionReview() {
        guard !isExecuting else { return }
        hasConfirmedExecution = false
        showsExecutionReview = true
    }

    private func startDebugAttempt() {
        guard canExecute, !isExecuting, !hasConfirmedExecution, let asset = selectedAsset else { return }
        hasConfirmedExecution = true
        isExecuting = true
        Task {
            await model.deploy.attempt(asset: asset)
            isExecuting = false
        }
    }

    private func capabilityNotice(title: String, detail: String, tone: HubBadgeTone) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: tone == .warning ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .foregroundStyle(tone == .warning ? palette.warning : palette.info)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(palette.text)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tone == .warning ? palette.warningSurface : palette.infoSurface, in: RoundedRectangle(cornerRadius: 7))
        .accessibilityElement(children: .combine)
    }
}

private struct DeploymentCheckRow: View {
    @Environment(\.hubPalette) private var palette

    let title: String
    let passed: Bool
    let detail: String
    var unavailableIsExpected = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: passed ? "checkmark.circle.fill" : (unavailableIsExpected ? "lock.fill" : "xmark.circle.fill"))
                .foregroundStyle(passed ? palette.success : (unavailableIsExpected ? palette.warning : palette.error))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(palette.text)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private extension View {
    func supportingText(_ palette: HubPalette) -> some View {
        font(.caption)
            .foregroundStyle(palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}
