import AgentHubCore
import ArgumentParser
import Foundation

struct AuthRegisterCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "register", abstract: "创建账户并保存本机设备 PAT。密码来自环境变量或 stdin，成功输出不含令牌。")
    @OptionGroup var globals: GlobalOptions
    @Option(help: "默认 AGENT_HUB_DISPLAY_NAME。") var displayName: String?
    var values: [String: String] { ["display-name": displayName].compactMapValues { $0 } }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await persistedRegister(invocation, session: session)
    }
}

struct AuthOidcStatusCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "oidc-status", abstract: "查询统一登录是否启用。不打开浏览器。")
    @OptionGroup var globals: GlobalOptions
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await oidcStatus(invocation, session: session)
    }
}

struct AuthOidcLoginCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "oidc-login", abstract: "用临时浏览器认证会话接收回调并交换授权码。不依赖共享浏览器 cookie，可能需要重新登录。不接受 code 参数。")
    @OptionGroup var globals: GlobalOptions
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await oidcLogin(invocation, session: session)
    }
}

struct AuthStatusCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "status", abstract: "查看 CLI 登录状态。输出不含令牌。")
    @OptionGroup var globals: GlobalOptions
    @Flag(name: .customLong("diagnostics"), help: "附加不含令牌的钥匙串诊断。") var diagnostics = false
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await authStatus(invocation, session: session)
    }
}

struct AuthRestoreCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "restore", abstract: "用已保存的 PAT 调用 me。不注册设备，不签发新 PAT。")
    @OptionGroup var globals: GlobalOptions
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await authRestore(invocation, session: session)
    }
}

struct AuthLogoutCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "logout", abstract: "删除本地 CLI 登录。不吊销服务端 PAT。")
    @OptionGroup var globals: GlobalOptions
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await authLogout(invocation, session: session)
    }
}

struct AuthRevokeDeviceCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "revoke-device", abstract: "吊销本机设备凭据，并在账户匹配时本地退出。")
    @OptionGroup var globals: GlobalOptions
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await authRevokeDevice(invocation, session: session)
    }
}
