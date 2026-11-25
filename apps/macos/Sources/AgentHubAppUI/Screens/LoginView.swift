import AgentHubUI
import AuthenticationServices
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
    @State private var openingOidc = false
    @State private var oidcBrowser = OidcBrowser()
    var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                HubBrandMark(size: 46)
                VStack(alignment: .leading, spacing: 3) {
                    Text(mode == .login ? "登录 Agent Hub" : "创建新账户")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(palette.text)
                        .accessibilityAddTraits(.isHeader)
                    HStack(spacing: 5) {
                        Circle()
                            .fill(palette.accent)
                            .frame(width: 6, height: 6)
                        Text(HubEndpoint.baseURL().absoluteString)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(palette.secondaryText)
                            .textSelection(.enabled)
                            .lineLimit(1)
                    }
                }
            }

            Divider().overlay(palette.separator)

            VStack(alignment: .leading, spacing: 12) {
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
            }

            if let failure = formError ?? model.session.failure {
                HubErrorBanner(failure: failure)
            }

            HStack {
                Button(mode == .login ? "注册新账户" : "返回登录") {
                    switchMode()
                }
                .buttonStyle(.borderless)
                .foregroundStyle(palette.accent)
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

            if mode == .login, model.session.oidcEnabled {
                HubAction(
                    title: openingOidc || model.session.isBusy ? "正在打开统一登录…" : "使用统一账号登录",
                    label: "打开统一登录中心",
                    enabled: !model.session.isBusy && !openingOidc,
                    role: .secondary,
                    systemImage: "person.badge.key",
                    fillsWidth: true
                ) {
                    startUnifiedLogin()
                }
            }

            Text(mode == .login
                ? (model.session.oidcEnabled
                    ? "使用统一登录中心的账号。完成后进入该统一账号自己的 Hub 账户，不会并进当前显示名。"
                    : "密码不写入设置。登录成功后访问令牌保存在 macOS 钥匙串。")
                : "密码至少 8 位。注册成功后直接进入主界面，访问令牌保存在 macOS 钥匙串。")
                .font(.caption)
                .foregroundStyle(palette.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(26)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .preference(key: AuthPanelHeightKey.self, value: mode == .register ? 480 : (model.session.oidcEnabled ? 510 : 420))
        .onSubmit(submit)
        .onAppear { focus = model.session.displayName.isEmpty ? .displayName : .password }
        .task { await model.session.refreshOidcStatus() }
        .onChange(of: model.session.authenticated) { _, loggedIn in
            if loggedIn {
                password = ""
                confirmPassword = ""
            }
        }
    }

    private func startUnifiedLogin() {
        guard !model.session.isBusy, !openingOidc, let url = OidcStart.url(base: HubEndpoint.baseURL()) else { return }
        formError = nil
        openingOidc = true
        Task {
            defer { openingOidc = false }
            do {
                let callback = try await oidcBrowser.start(url: url)
                switch OidcCallback.parse(callback) {
                case .code(let code):
                    await model.session.signInWithOidc(code: code)
                case .failure(let code):
                    formError = PresentedFailure(code: code, message: OidcLoginMessage.text(for: code), status: nil)
                case .invalid:
                    formError = PresentedFailure(
                        code: "OIDC_UNAVAILABLE",
                        message: OidcLoginMessage.text(for: "OIDC_UNAVAILABLE"),
                        status: nil
                    )
                }
            } catch {
                let nsError = error as NSError
                let cancelled = nsError.domain == ASWebAuthenticationSessionError.errorDomain
                    && nsError.code == ASWebAuthenticationSessionError.canceledLogin.rawValue
                let code = cancelled ? "OIDC_CANCELLED" : "OIDC_UNAVAILABLE"
                formError = PresentedFailure(code: code, message: OidcLoginMessage.text(for: code), status: nil)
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
        }
        let isRegistering = mode == .register
        let session = model.session
        let submittedName = session.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let submittedService = HubEndpoint.baseURL()
        Task {
            let expectedEpoch = session.sessionEpoch &+ 1
            if isRegistering { await session.register(displayName: submittedName, password: entered) }
            else { await session.signIn(displayName: submittedName, password: entered) }
            guard session.sessionEpoch == expectedEpoch, session.authenticated else { return }
            let authorization = LoginPasswordAuthorization.trackingChanges {
                _ = session.sessionEpoch
                _ = session.displayName
            }
            await LoginPasswordKeychain.save(password: entered, serviceURL: submittedService,
                displayName: submittedName, authorization: authorization)
        }
    }
}
