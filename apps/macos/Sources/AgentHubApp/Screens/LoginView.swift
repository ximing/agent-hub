import AgentHubUI
import SwiftUI

/// The first-run connection window. Password handling intentionally remains
/// environment-only; this view never stores or renders the password.
struct LoginView: View {
    @Environment(\.hubPalette) private var palette
    @FocusState private var focus: HubFieldFocus?
    var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HubBrandMark(size: 64)
                    .padding(.bottom, 2)

                VStack(alignment: .leading, spacing: 8) {
                    Text("连接到你的 Agent Hub")
                        .font(.largeTitle.weight(.semibold))
                        .foregroundStyle(palette.text)
                        .accessibilityAddTraits(.isHeader)
                    Text("统一管理 Command、Skill、Prompt 和 Rule，并按明确授权部署到每台 Mac。")
                        .foregroundStyle(palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                LabeledContent("服务地址") {
                    Text(HubEndpoint.baseURL().absoluteString)
                        .font(.body.monospaced())
                        .foregroundStyle(palette.text)
                        .textSelection(.enabled)
                        .multilineTextAlignment(.trailing)
                }
                Text("地址来自 AGENT_HUB_BASE_URL。当前会话不会修改服务配置。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)

                HubField(
                    title: "显示名",
                    text: Bindable(model.session).displayName,
                    focus: $focus,
                    target: .displayName
                )
                .onSubmit(signIn)

                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: HubEndpoint.password.isEmpty ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(HubEndpoint.password.isEmpty ? palette.warning : palette.success)
                        .accessibilityHidden(true)
                    Text(
                        HubEndpoint.password.isEmpty
                            ? "未设置 AGENT_HUB_PASSWORD。登录不会发送。"
                            : "已从环境变量读取密码；密码不会显示、保存在此窗口或写入仓库。"
                    )
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)

                if let failure = model.session.failure {
                    HubErrorBanner(failure: failure)
                }

                HubAction(
                    title: model.session.phase == .loading ? "正在连接并准备设备凭据…" : "连接并登录",
                    label: "使用环境变量密码连接并登录",
                    enabled: model.session.phase != .loading,
                    systemImage: "arrow.right"
                ) {
                    signIn()
                }
                .keyboardShortcut(.defaultAction)
                .frame(maxWidth: .infinity, alignment: .trailing)

                VStack(spacing: 6) {
                    Text("需要服务管理员预先创建账户 · 不提供公开注册")
                    Text("登录后将按现有流程签发此设备的访问令牌；Keychain 持久化尚未接入。")
                }
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.top, 4)
            }
            .padding(32)
        }
        .background(palette.background)
        .onAppear { focus = .displayName }
    }

    private func signIn() {
        guard model.session.phase != .loading else { return }
        Task {
            await model.session.signIn(
                displayName: model.session.displayName,
                password: HubEndpoint.password
            )
        }
    }
}
