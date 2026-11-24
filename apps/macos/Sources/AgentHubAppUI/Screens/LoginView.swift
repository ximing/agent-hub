import AgentHubUI
import SwiftUI

/// Account login and registration. Passwords stay in this view for one request.
struct LoginView: View {
    private enum Mode {
        case login
        case register
    }

    @Environment(\.hubPalette) private var palette
    @FocusState private var focus: HubFieldFocus?
    @State private var mode = Mode.login
    @State private var password = ""
    @State private var confirmPassword = ""
    @State private var formError: PresentedFailure?
    var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HubBrandMark(size: 44)

            VStack(alignment: .leading, spacing: 6) {
                Text(mode == .login ? "登录" : "注册")
                    .font(.title.weight(.semibold))
                    .foregroundStyle(palette.text)
                    .accessibilityAddTraits(.isHeader)
                Text(HubEndpoint.baseURL().absoluteString)
                    .font(.caption.monospaced())
                    .foregroundStyle(palette.secondaryText)
                    .textSelection(.enabled)
                    .lineLimit(2)
            }

            HubField(
                title: "显示名",
                text: Bindable(model.session).displayName,
                focus: $focus,
                target: .displayName
            )
            HubSecureField(
                title: "密码",
                text: $password,
                focus: $focus,
                target: .password
            )
            if mode == .register {
                HubSecureField(
                    title: "确认密码",
                    text: $confirmPassword,
                    focus: $focus,
                    target: .confirmPassword
                )
            }

            if let failure = formError ?? model.session.failure {
                HubErrorBanner(failure: failure)
            }

            HStack {
                Button(mode == .login ? "注册新账户" : "返回登录") {
                    switchMode()
                }
                .buttonStyle(.borderless)
                .disabled(model.session.isBusy)
                Spacer()
                HubAction(
                    title: submitTitle,
                    label: mode == .login ? "使用显示名和密码登录" : "注册账户并进入",
                    enabled: !model.session.isBusy,
                    systemImage: "arrow.right"
                ) {
                    submit()
                }
                .keyboardShortcut(.defaultAction)
            }

            Text(mode == .login
                ? "密码只用于这一次登录，不写入设置。成功后进入主界面。"
                : "密码至少 8 位。注册成功后直接进入主界面，访问令牌保存在钥匙串。")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .preference(key: AuthPanelHeightKey.self, value: mode == .register ? 470 : 400)
        .background(palette.background)
        .onSubmit(submit)
        .onAppear { focus = model.session.displayName.isEmpty ? .displayName : .password }
        .onChange(of: model.session.authenticated) { _, loggedIn in
            if loggedIn {
                password = ""
                confirmPassword = ""
            }
        }
    }

    private var submitTitle: String {
        if model.session.isBusy { return mode == .login ? "正在登录…" : "正在注册…" }
        return mode == .login ? "登录" : "注册并进入"
    }

    private func switchMode() {
        mode = mode == .login ? .register : .login
        password = ""
        confirmPassword = ""
        formError = nil
        focus = .password
    }

    private func submit() {
        guard !model.session.isBusy else { return }
        formError = nil
        let entered = password
        if mode == .register {
            if entered.count < 8 {
                formError = PresentedFailure(code: "INVALID_REQUEST", message: "密码至少 8 位。", status: nil)
                return
            }
            if entered != confirmPassword {
                formError = PresentedFailure(code: "INVALID_REQUEST", message: "两次输入的密码不一致。", status: nil)
                return
            }
            Task { await model.session.register(displayName: model.session.displayName, password: entered) }
        } else {
            Task { await model.session.signIn(displayName: model.session.displayName, password: entered) }
        }
    }
}
