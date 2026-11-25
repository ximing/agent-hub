import AgentHubContract
import AgentHubUI
import SwiftUI

struct BindingManagementView: View {
    let model: AppModel
    var assetID: String? = nil
    @State private var pendingAction: PendingAction?
    @State private var revisionID = ""
    @State private var revisionItem: BindingManagementItem?

    private struct PendingAction: Identifiable {
        let id = UUID()
        let item: BindingManagementItem
        let targetIndex: Int?
    }

    var body: some View {
        @Bindable var management = model.bindingManagement
        VStack(alignment: .leading, spacing: 12) {
            Text("云端绑定设置").font(.title3.weight(.semibold))
            Text("绑定与此 Mac 订阅表示分发意图。这里的操作不安装、卸载或修改本机文件，也不改变本机已发现数量。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField("搜索标题或 slug", text: $management.search)
                    .onSubmit { Task { await management.refresh(assetID: assetID) } }
                Picker("范围", selection: $management.scope) {
                    Text("所有范围").tag(String?.none)
                    Text("全局").tag(String?.some("user"))
                    Text("项目").tag(String?.some("project"))
                }.frame(width: 140)
                Toggle("含已解除", isOn: $management.includeDeleted)
                Button("刷新") { Task { await management.refresh(assetID: assetID) } }
                    .disabled(management.isLoading)
            }
            .onChange(of: management.scope) { _, _ in Task { await management.refresh(assetID: assetID) } }
            .onChange(of: management.includeDeleted) { _, _ in Task { await management.refresh(assetID: assetID) } }
            if let failure = management.failure {
                Text("\(failure.message) [\(failure.code)]").foregroundStyle(.red).textSelection(.enabled)
            }
            if !management.status.isEmpty { Text(management.status).foregroundStyle(.secondary) }
            if management.isLoading { ProgressView().controlSize(.small) }
            if management.items.isEmpty, !management.isLoading, management.failure == nil {
                Text("没有符合条件的云端绑定。本机清单独立于此列表。").foregroundStyle(.secondary)
            }
            ForEach(management.items, id: \.binding.id.raw) { item in row(item) }
            if management.nextCursor != nil {
                Button("加载更多（已读取 \(management.items.count) / \(management.total)）") {
                    Task { await management.loadMore() }
                }.disabled(management.isLoading)
            }
        }
        .disabled(management.isMutating)
        .task(id: assetID) { await management.refresh(assetID: assetID) }
        .confirmationDialog("确认更改以下全部目标的云端关系", isPresented: Binding(
            get: { pendingAction != nil }, set: { if !$0 { pendingAction = nil } }
        ), titleVisibility: .visible) {
            if let action = pendingAction {
                Button(action.targetIndex == nil ? "解除整条云端绑定" : "移除此目标", role: .destructive) {
                    pendingAction = nil
                    Task {
                        if let index = action.targetIndex { await management.removeTarget(action.item, index: index) }
                        else { await management.remove(action.item) }
                    }
                }
                Button("取消", role: .cancel) { pendingAction = nil }
            }
        } message: {
            if let action = pendingAction {
                Text(action.item.binding.targets.map { "\($0.product.raw) / \($0.surface.raw) / \($0.nativeEntry)" }.joined(separator: "\n") + "\n只更改云端关系，不删除本机文件。")
            }
        }
        .sheet(isPresented: Binding(get: { revisionItem != nil }, set: { if !$0 { revisionItem = nil } })) {
            VStack(alignment: .leading, spacing: 16) {
                Text("固定到指定版本").font(.headline)
                Text("输入属于这份资产的 Revision ID。将先读取验证，再使用当前 generation 条件修改。")
                TextField("Revision ID", text: $revisionID)
                HStack {
                    Button("取消") { revisionItem = nil }
                    Button("固定版本") {
                        if let item = revisionItem {
                            let id = revisionID.trimmingCharacters(in: .whitespacesAndNewlines)
                            revisionItem = nil
                            Task { await management.setRevision(item, pinnedRevisionID: id) }
                        }
                    }.disabled(revisionID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }.padding(24).frame(width: 520)
        }
    }

    @ViewBuilder private func row(_ item: BindingManagementItem) -> some View {
        let binding = item.binding
        let management = model.bindingManagement
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(item.asset?.title ?? "资产元数据不可用").font(.headline)
                Text(item.asset?.kind.raw ?? "未知类型").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(item.tombstonedAt != nil ? "已解除" : binding.enabled ? "启用" : "停用")
            }
            Text("\(binding.scope.raw == "user" ? "全局" : "项目 \(binding.projectId?.raw ?? "未知")") · \(binding.revisionSelector.kind.raw) · generation \(binding.generation.raw)")
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            Text("绑定 \(binding.id.raw)").font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
            if let resolved = item.resolvedRevisionId { Text("解析版本 \(resolved.raw)").font(.caption).textSelection(.enabled) }
            ForEach(Array(binding.targets.enumerated()), id: \.offset) { index, target in
                HStack {
                    Text("\(target.product.raw) · \(target.surface.raw) · \(target.nativeEntry)").textSelection(.enabled)
                    Spacer()
                    if item.tombstonedAt == nil, BindingManagementModel.canEditTargets(item) {
                        Button("移除目标", role: .destructive) { pendingAction = PendingAction(item: item, targetIndex: index) }
                    }
                }
            }
            if !BindingManagementModel.canEditTargets(item) {
                Text("含未知目标或版本策略，保留原始值；仅提供停用与条件解除。").font(.caption).foregroundStyle(.secondary)
            }
            if item.tombstonedAt == nil {
                HStack {
                    if !binding.enabled, BindingManagementModel.canEditTargets(item) {
                        Button("启用") { Task { await management.setEnabled(item, enabled: true) } }
                    } else if binding.enabled {
                        Button("停用") { Task { await management.setEnabled(item, enabled: false) } }
                    }
                    if BindingManagementModel.canEditTargets(item) {
                        if binding.revisionSelector.kind.raw != "followLatest" {
                            Button("跟随最新") { Task { await management.setRevision(item, pinnedRevisionID: nil) } }
                        }
                        Button("固定版本…") { revisionID = item.resolvedRevisionId?.raw ?? ""; revisionItem = item }
                    }
                    Spacer()
                    Button("解除绑定…", role: .destructive) { pendingAction = PendingAction(item: item, targetIndex: nil) }
                }
            }
            Divider()
            if model.session.thisDeviceID == nil {
                Text("当前没有确认的此 Mac 设备记录，订阅状态不适用。").font(.caption).foregroundStyle(.secondary)
            } else if item.subscription?.tombstonedAt != nil {
                Text("此 Mac 订阅已终止，不能自动恢复。").font(.caption).foregroundStyle(.secondary)
            } else {
                HStack {
                    Text(item.subscription == nil ? "此 Mac 未订阅" : item.subscription!.enabled ? "此 Mac 已订阅" : "此 Mac 订阅已暂停")
                    Spacer()
                    if item.tombstonedAt == nil {
                        Button(item.subscription == nil ? "加入此 Mac" : item.subscription!.enabled ? "暂停此 Mac" : "恢复此 Mac") {
                            Task { await management.setSubscription(item, enabled: !(item.subscription?.enabled ?? false)) }
                        }
                    }
                }
            }
        }.padding(12).background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }
}
