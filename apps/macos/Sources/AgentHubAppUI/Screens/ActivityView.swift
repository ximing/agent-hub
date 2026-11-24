import AgentHubContract
import AgentHubUI
import SwiftUI

/// In-memory events recorded by the real models, plus explicit individual Job lookups.
/// No server history, Job list, or cancellation behavior is synthesized by this screen.
struct ActivityView: View {
    @Environment(\.hubPalette) private var palette
    @State private var showsJobLookup = false
    @State private var jobID = ""
    @State private var selectedJobID: String?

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
                    evidenceNotice
                    localActivitySection
                    stateAxesSection
                    jobResultSection
                    recoverySection
                }
                .padding(20)
            }
        }
        .background(palette.background)
        .navigationTitle("活动与恢复")
        .sheet(isPresented: $showsJobLookup) {
            jobLookupSheet
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("活动与恢复")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(palette.text)
                Text("本机事件来自 ActivityModel；Job 只能按已有 ID 单独查询。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
            Spacer()
            if model.activity.isLookingUpJob {
                ProgressView()
                    .controlSize(.small)
            }
            HubAction(
                title: "按 Job ID 查询",
                label: "按现有 Job ID 向服务端查询",
                role: .secondary,
                systemImage: "magnifyingglass"
            ) {
                if let currentJob {
                    jobID = currentJob.id.raw
                }
                showsJobLookup = true
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(palette.surface)
    }

    private var evidenceNotice: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(palette.info)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("本机内存事件，不是服务端历史")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(palette.text)
                Text("资产列表、Prompt / Revision 创建、编辑器读取与保存、Binding、项目 / 设备 / 映射 / Profile 和 Job 查询都会由各自模型记录真实事件。应用重启后不会保留这些事件；当前没有活动时间线、Job 列表、Plan 列表或 Receipt 列表 API。技能编译门已开放，命令、提示词和规则仍关闭。本机 apply 入口仍返回 \(model.deploy.localGateCode)。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.infoSurface, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }

    private var localActivitySection: some View {
        HubSection(title: "当前会话的本机事件", label: "ActivityModel 记录的真实本机事件") {
            if orderedEvents.isEmpty {
                HubEmptyState(
                    systemImage: "tray",
                    title: "尚无本机事件",
                    message: "当前 ActivityModel.events 为空。执行真实资产、Revision、编辑器、Binding、项目或 Job 操作后，事件才会出现；这不是服务端历史查询结果。"
                ) {
                    HubAction(
                        title: "按 Job ID 查询",
                        label: "输入已有 Job ID 查询服务端",
                        role: .secondary,
                        systemImage: "magnifyingglass"
                    ) {
                        showsJobLookup = true
                    }
                }
            } else {
                Table(orderedEvents) {
                    TableColumn("时间") { event in
                        Text(event.date.formatted(date: .omitted, time: .standard))
                            .font(.caption.monospaced())
                            .foregroundStyle(palette.secondaryText)
                    }
                    .width(min: 82, ideal: 92, max: 110)
                    TableColumn("活动") { event in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(event.action)
                                .font(.callout.monospaced().weight(.semibold))
                                .foregroundStyle(palette.text)
                            Text(event.summary)
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                            if let failure = event.failure {
                                Text("\(failure.code)：\(failure.message)")
                                    .font(.caption)
                                    .foregroundStyle(palette.error)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    TableColumn("资源 ID") { event in
                        Text(event.resourceID ?? "未提供")
                            .font(.caption.monospaced())
                            .foregroundStyle(palette.text)
                            .textSelection(.enabled)
                    }
                    TableColumn("结果") { event in
                        HubBadge(
                            title: activityOutcomeTitle(event.outcome),
                            tone: activityOutcomeTone(event.outcome),
                            systemImage: activityOutcomeImage(event.outcome)
                        )
                    }
                    .width(min: 70, ideal: 80, max: 100)
                }
                .frame(minHeight: CGFloat(110 + (orderedEvents.count * 54)))
                .accessibilityLabel("当前会话本机事件，不是服务端历史列表")
                Text("共 \(orderedEvents.count) 条内存事件，按本机记录时间倒序显示。action、summary、resourceID、outcome 与 failure 均直接来自 ActivityModel。")
                    .activitySupportingText(palette)
            }
        }
    }

    private var stateAxesSection: some View {
        HubSection(title: "三个独立状态轴", label: "管理关系、文件结果和运行状态") {
            LabeledContent("管理关系") {
                Text(bindingAxisTitle)
                    .foregroundStyle(palette.text)
            }
            LabeledContent("文件结果") {
                VStack(alignment: .trailing, spacing: 3) {
                    Text(model.deploy.statusTitle)
                        .foregroundStyle(palette.text)
                    if model.deploy.installed {
                        Text("仅调试目录，不是正式安装")
                            .font(.caption)
                            .foregroundStyle(palette.warning)
                    }
                }
            }
            LabeledContent("运行状态") {
                HubBadge(title: "Not verified · 未接入", tone: .neutral, systemImage: "questionmark.circle")
            }
            if !model.deploy.sandboxPath.isEmpty {
                LabeledContent("调试写入路径") {
                    Text(model.deploy.sandboxPath)
                        .font(.caption.monospaced())
                        .foregroundStyle(palette.text)
                        .textSelection(.enabled)
                        .multilineTextAlignment(.trailing)
                }
            }
            if let code = model.deploy.serverCode {
                LabeledContent("部署结果码") {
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
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("绑定、文件写入与 Agent 实际加载互不替代。即使调试文件已写入，也不能标记为已安装或运行已验证。")
                .activitySupportingText(palette)
        }
    }

    private var jobResultSection: some View {
        HubSection(title: "单个 Job 查询结果", label: "ActivityModel 按 Job ID 查询并保存的服务端结果") {
            if let currentJob {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(currentJob.type.raw)
                            .font(.headline)
                            .foregroundStyle(palette.text)
                        Spacer()
                        HubBadge(
                            title: currentJob.status.raw,
                            tone: jobStatusTone(currentJob),
                            systemImage: jobStatusImage(currentJob)
                        )
                    }
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 18, verticalSpacing: 7) {
                        GridRow {
                            Text("Job ID").foregroundStyle(palette.secondaryText)
                            Text(currentJob.id.raw)
                                .font(.caption.monospaced())
                                .foregroundStyle(palette.text)
                                .textSelection(.enabled)
                        }
                        GridRow {
                            Text("Attempts").foregroundStyle(palette.secondaryText)
                            Text("\(currentJob.attempts)").foregroundStyle(palette.text)
                        }
                        GridRow {
                            Text("runAt").foregroundStyle(palette.secondaryText)
                            Text(currentJob.runAt.raw)
                                .font(.caption.monospaced())
                                .foregroundStyle(palette.text)
                                .textSelection(.enabled)
                        }
                        GridRow {
                            Text("updatedAt").foregroundStyle(palette.secondaryText)
                            Text(currentJob.updatedAt.raw)
                                .font(.caption.monospaced())
                                .foregroundStyle(palette.text)
                                .textSelection(.enabled)
                        }
                        GridRow {
                            Text("createdAt").foregroundStyle(palette.secondaryText)
                            Text(currentJob.createdAt.raw)
                                .font(.caption.monospaced())
                                .foregroundStyle(palette.text)
                                .textSelection(.enabled)
                        }
                    }
                    .font(.caption)

                    if let leaseID = currentJob.leaseId?.raw {
                        LabeledContent("Lease ID") {
                            Text(leaseID)
                                .font(.caption.monospaced())
                                .foregroundStyle(palette.text)
                                .textSelection(.enabled)
                        }
                    }
                    if let lastError = currentJob.lastError, !lastError.isEmpty {
                        Text(lastError)
                            .font(.callout)
                            .foregroundStyle(palette.error)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    Text("这是 ActivityModel.lookedUpJobs 中 ID 为 \(currentJob.id.raw) 的单个真实响应，不是 Job 列表。刷新失败时旧结果保留，错误单独显示。")
                        .activitySupportingText(palette)
                }
            } else if !model.activity.isLookingUpJob {
                Text("尚未查询 Job。请输入已经存在的 Job ID；当前没有 Job 列表接口，也不会猜测或枚举 ID。")
                    .activitySupportingText(palette)
            }

            if model.activity.isLookingUpJob {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在按 Job ID 查询：\(model.activity.pendingJobIDs.sorted().joined(separator: ", "))。关闭页面不会取消服务端任务。")
                        .activitySupportingText(palette)
                }
            }
            if let failure = model.activity.failure {
                HubErrorBanner(failure: failure)
            }

            HStack {
                Spacer()
                HubAction(
                    title: currentJob == nil ? "输入 Job ID" : "刷新此 Job / 查询其他 ID",
                    label: "按 Job ID 调用 ActivityModel.lookupJob",
                    enabled: !model.activity.isLookingUpJob,
                    role: .secondary,
                    systemImage: "arrow.clockwise"
                ) {
                    if let currentJob {
                        jobID = currentJob.id.raw
                    }
                    showsJobLookup = true
                }
            }
        }
    }

    private var recoverySection: some View {
        HubSection(title: "冲突与恢复", label: "真实失败事件与恢复能力状态") {
            if conflictEvents.isEmpty {
                Text("当前本机事件中没有 409 或冲突错误。这不等于证明本机或服务端没有冲突。")
                    .activitySupportingText(palette)
            } else {
                ForEach(conflictEvents) { event in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(event.action)
                                .font(.callout.monospaced().weight(.semibold))
                                .foregroundStyle(palette.text)
                            Spacer()
                            HubBadge(title: event.failure?.code ?? "CONFLICT", tone: .error)
                        }
                        Text(event.summary)
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                        if let failure = event.failure {
                            Text("\(failure.code)：\(failure.message)")
                                .font(.caption)
                                .foregroundStyle(palette.error)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let resourceID = event.resourceID {
                            Text("资源：\(resourceID)")
                                .font(.caption.monospaced())
                                .foregroundStyle(palette.secondaryText)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(9)
                    .background(palette.errorSurface, in: RoundedRectangle(cornerRadius: 7))
                }
                Text("这些冲突来自真实失败事件。模型没有自动重试或覆盖；请回到对应资源处理。")
                    .activitySupportingText(palette)
            }
            Text("当前模型没有 Manifest / Journal 检查结果或恢复记录接口，因此不提供保留本地、覆盖文件、恢复服务器版本或取消任务按钮。")
                .activitySupportingText(palette)
        }
    }

    private var jobLookupSheet: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("按 Job ID 查询")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(palette.text)
                Text("调用 ActivityModel.lookupJob(id:) 查询一个已知 ID。关闭 Sheet 或离开此页不会取消服务端 Job。")
                    .font(.callout)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Job ID")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                HubInput("例如服务端返回的 Job UUID", text: $jobID)
                    .textFieldStyle(HubInputStyle())
                    .font(.body.monospaced())
                    .disabled(model.activity.isLookingUpJob)
                    .accessibilityLabel("Job ID")
                    .onSubmit(refreshJob)
            }

            if model.session.api == nil {
                Text("当前未登录。提交后 ActivityModel 会记录真实 MISSING_CREDENTIAL 失败事件。")
                    .font(.caption)
                    .foregroundStyle(palette.warning)
            }

            if let failure = model.activity.failure {
                HubErrorBanner(failure: failure)
            }
            if model.activity.isLookingUpJob {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在查询 \(jobID.trimmingCharacters(in: .whitespacesAndNewlines))")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
            }

            Spacer(minLength: 0)
            Divider()
            HStack {
                Text("没有 Job 列表或取消操作")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                Spacer()
                HubAction(
                    title: model.activity.isLookingUpJob ? "关闭（不取消）" : "关闭",
                    label: "关闭 Job 查询，不取消服务端任务",
                    role: .secondary
                ) {
                    showsJobLookup = false
                }
                HubAction(
                    title: model.activity.isLookingUpJob ? "正在查询" : "查询 Job",
                    label: "通过 ActivityModel 查询输入的 Job ID",
                    enabled: !model.activity.isLookingUpJob,
                    systemImage: "arrow.clockwise"
                ) {
                    refreshJob()
                }
            }
        }
        .padding(22)
        .frame(minWidth: 540, idealWidth: 580, minHeight: 330)
        .background(palette.background)
    }

    private var orderedEvents: [ActivityEvent] {
        model.activity.events.sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date > rhs.date }
            return lhs.id > rhs.id
        }
    }

    private var conflictEvents: [ActivityEvent] {
        orderedEvents.filter { event in
            guard event.outcome == .failed, let failure = event.failure else { return false }
            return failure.status == 409 || failure.code.uppercased().contains("CONFLICT")
        }
    }

    private var currentJob: Job? {
        if let selectedJobID, let selected = model.activity.lookedUpJobs[selectedJobID] {
            return selected
        }
        return model.activity.jobs.first
    }

    private var bindingAxisTitle: String {
        if model.binding.accepted { return "Bound · 仅当前 Binding 回执已确认" }
        if model.binding.attempted { return "本次创建未确认 · 不推断 unbound" }
        return "未创建 / 未查询"
    }

    private func activityOutcomeTitle(_ outcome: ActivityOutcome) -> String {
        switch outcome {
        case .info: return "信息"
        case .succeeded: return "已确认"
        case .failed: return "失败"
        }
    }

    private func activityOutcomeTone(_ outcome: ActivityOutcome) -> HubBadgeTone {
        switch outcome {
        case .info: return .neutral
        case .succeeded: return .success
        case .failed: return .error
        }
    }

    private func activityOutcomeImage(_ outcome: ActivityOutcome) -> String {
        switch outcome {
        case .info: return "info.circle"
        case .succeeded: return "checkmark.circle.fill"
        case .failed: return "xmark.circle.fill"
        }
    }

    private func jobStatusTone(_ job: Job) -> HubBadgeTone {
        switch job.status {
        case .known(.succeeded): return .success
        case .known(.failed): return .error
        case .known(.running), .known(.pending): return .info
        case .unknown: return .neutral
        }
    }

    private func jobStatusImage(_ job: Job) -> String {
        switch job.status {
        case .known(.succeeded): return "checkmark.circle.fill"
        case .known(.failed): return "xmark.circle.fill"
        case .known(.running): return "arrow.triangle.2.circlepath"
        case .known(.pending): return "clock"
        case .unknown: return "questionmark.circle"
        }
    }

    private func refreshJob() {
        guard !model.activity.isLookingUpJob else { return }
        let requestedID = jobID
        Task {
            let job = await model.activity.lookupJob(id: requestedID)
            guard let job else { return }
            selectedJobID = job.id.raw
            jobID = job.id.raw
            showsJobLookup = false
        }
    }
}

private extension View {
    func activitySupportingText(_ palette: HubPalette) -> some View {
        font(.caption)
            .foregroundStyle(palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}
