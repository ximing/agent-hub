import AgentHubContract
import AgentHubCore
import Darwin
import Foundation

struct LogoutReport: Encodable { var remoteRevoke: Bool }
struct RevokeReport: Encodable { var deviceID: String; var remoteRevoke: Bool }
struct OidcStatusReport: Encodable { var enabled: Bool; var route: String }

struct PersistedSessionReport: Encodable {
    var accountID: String
    var deviceID: String
    var serviceURL: String
    var persistence: String
    var keychainNamespace: String
    var sharesHubLoginWithApp: Bool
}

struct AuthStatusReport: Encodable {
    var authenticated: Bool
    var origin: String
    var accountID: String?
    var deviceID: String?
    var serviceURL: String
    var persistence: String
    var keychainNamespace: String
    var sharesHubLoginWithApp: Bool
    var diagnostic: String?
}

func resolveCLIServiceURL(_ invocation: Invocation) throws -> URL {
    let paths = invocation.runtime?.paths ?? StatePaths.resolving(environment: invocation.environment)
    let configuration: CLIConfiguration?
    do {
        configuration = try CLIConfigurationStore.load(from: paths.cliConfigurationFile)
    } catch {
        throw configurationFailure(error)
    }
    do {
        return try ServiceURLPrecedence.resolve(
            flag: invocation.flags["base-url"],
            environment: invocation.environment["AGENT_HUB_BASE_URL"],
            configuration: configuration?.serviceURL
        )
    } catch {
        throw CLIFailure.usage("base URL must be http or https")
    }
}

func configurationFailure(_ error: Error) -> CLIFailure {
    guard let error = error as? CLIConfigurationError else {
        return .usage("CLI configuration cannot be read")
    }
    switch error {
    case .corrupt:
        return .usage("CLI configuration is corrupt")
    case .unknownSchema:
        return .usage("CLI configuration schema is not supported")
    case .secretField:
        return .usage("CLI configuration must not contain a secret")
    case .unknownField:
        return .usage("CLI configuration contains an unknown field")
    case .invalidServiceURL:
        return .usage("base URL must be http or https")
    case .unsafeLocation:
        return .usage("CLI configuration location is not a regular file")
    case .unsafePermissions:
        return .usage("CLI configuration permissions are too open")
    case .unreadable:
        return .usage("CLI configuration cannot be read")
    }
}

func accountSelectionFailure(_ error: Error) -> CLIFailure {
    guard error is CLIConfigurationError else {
        return .usage("account selection cannot be read")
    }
    return .usage("account selection cannot be read")
}

func cliFailure(_ failure: AuthenticationFailure) -> CLIFailure {
    let code = failure.code
    let exit: Int32
    if failure.status == 401 || code == "UNAUTHENTICATED" {
        exit = 3
    } else if failure.status == 409 || code == "CONFLICT" || code == "IDEMPOTENCY_REPLAY" {
        exit = 4
    } else if failure.status == 403 || code.hasPrefix("KEYCHAIN_") || code == "CREDENTIAL_NOT_SAVED"
        || code == "CREDENTIAL_CLEANUP_INCOMPLETE" || code == "FORBIDDEN" {
        exit = 8
    } else if code == "TRANSPORT" || code == "NETWORK" || (failure.status ?? 0) >= 500 {
        exit = 6
    } else if code == "OIDC_UNAVAILABLE" {
        exit = 7
    } else {
        exit = 2
    }
    return CLIFailure(exitCode: exit, errorCode: code, message: OidcSecretText.redact(failure.message), details: .null)
}

func credentialReadFailure(_ error: Error) -> CLIFailure {
    guard let error = error as? CredentialStoreError else {
        return CLIFailure(exitCode: 8, errorCode: "KEYCHAIN_UNAVAILABLE", message: "无法读取已保存的凭据。", details: .null)
    }
    switch error {
    case let .system(detail):
        return CLIFailure(
            exitCode: 8,
            errorCode: "KEYCHAIN_" + detail.category.rawValue.uppercased(),
            message: detail.recoveryMessage.replacingOccurrences(of: "重试保存", with: "重试恢复"),
            details: .null
        )
    case .locked:
        return CLIFailure(exitCode: 8, errorCode: "KEYCHAIN_LOCKED", message: "钥匙串暂不可用。解锁后重试恢复。", details: .null)
    case .denied:
        return CLIFailure(exitCode: 8, errorCode: "KEYCHAIN_DENIED", message: "钥匙串访问被拒绝。允许访问后重试恢复。", details: .null)
    default:
        return CLIFailure(exitCode: 8, errorCode: "KEYCHAIN_UNAVAILABLE", message: "无法读取已保存的凭据。可重试或显式登录。", details: .null)
    }
}

/// Flag and `AGENT_HUB_BASE_URL` stay ahead of the CLI config file. A missing file keeps the parser default.
/// A corrupt, loose, or secret-bearing file fails the command instead of falling through to that default.
func applyConfiguredServiceURL(_ invocation: inout Invocation) throws {
    if invocation.flags["base-url"] != nil { return }
    if let environment = invocation.environment["AGENT_HUB_BASE_URL"], !environment.isEmpty { return }
    guard let runtime = invocation.runtime else { return }
    let configuration: CLIConfiguration?
    do {
        configuration = try CLIConfigurationStore.load(from: runtime.paths.cliConfigurationFile)
    } catch {
        throw configurationFailure(error)
    }
    guard let raw = configuration?.serviceURL else { return }
    guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
        throw CLIFailure.usage("base URL must be http or https")
    }
    invocation.baseURL = url
}

func shouldAdoptPersistedHubCredential(_ command: any CLICommand) -> Bool {
    switch command {
    case is LoginCommand, is AuthRegisterCommand, is AuthOidcStatusCommand, is AuthOidcLoginCommand,
        is AuthStatusCommand, is AuthRestoreCommand, is AuthLogoutCommand, is AuthRevokeDeviceCommand,
        is DevicesListCommand, is DevicesRegisterCommand, is ConfigGetCommand, is ConfigSetCommand, is ConfigResetCommand:
        return false
    default:
        return true
    }
}

func adoptPersistedHubCredential(_ invocation: inout Invocation) async throws {
    guard invocation.explicitToken == nil, invocation.token == nil, let runtime = invocation.runtime else { return }
    let service: String
    do {
        service = try CredentialKey.normalizedService(invocation.baseURL)
    } catch {
        return
    }
    let accountID: String?
    do {
        accountID = try await MainActor.run {
            try FileAccountSelectionStore(file: runtime.paths.accountSelectionFile).lastAccountID(service: service)
        }
        guard let accountID else { return }
        let credentialKey = try CredentialKey(serviceURL: invocation.baseURL, accountID: accountID)
        let disabled = try await MainActor.run {
            try FileAccountSelectionStore(file: runtime.paths.accountSelectionFile).isAutomaticRestoreDisabled(credentialKey)
        }
        if disabled { return }
        if let stored = try await runtime.credentials.read(credentialKey) {
            invocation.token = stored.token
        }
    } catch let error as CLIConfigurationError {
        throw accountSelectionFailure(error)
    } catch {
        throw credentialReadFailure(error)
    }
}

@MainActor
func makeAuthenticationEngine(invocation: Invocation, serviceURL: URL, session: URLSession) throws -> AuthenticationEngine {
    guard let runtime = invocation.runtime else {
        throw CLIFailure.usage("CLI runtime is not configured")
    }
    let context = try AuthenticationCredentialContext(
        serviceURL: serviceURL,
        store: runtime.credentials,
        preferences: FileAccountSelectionStore(file: runtime.paths.accountSelectionFile)
    )
    let makeClient = runtime.makeClient
    return AuthenticationEngine(
        context: context,
        installationStore: LocalInstallationStore(directory: runtime.paths.deviceLedgerDirectory),
        accessTokenLabel: AuthenticationTokenLabel.cli,
        idempotencyKey: { UUID().uuidString },
        makeAPI: { token in
            HubAuthenticationClient(client: makeClient(serviceURL, token, session))
        }
    )
}

@MainActor
func persistedLogin(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
    if invocation.password.isEmpty {
        throw CLIFailure.unauthenticated("AGENT_HUB_PASSWORD is not set")
    }
    let displayName = (optionalFlag(invocation, "display-name") ?? invocation.displayNameFromEnvironment)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let serviceURL = try resolveCLIServiceURL(invocation)
    let engine = try makeAuthenticationEngine(invocation: invocation, serviceURL: serviceURL, session: session)
    await engine.signIn(displayName: displayName, password: invocation.password)
    return try await persistedResult(invocation, engine: engine, serviceURL: serviceURL)
}

@MainActor
func persistedRegister(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
    let password = try registerPassword(invocation)
    let displayName = (optionalFlag(invocation, "display-name") ?? invocation.displayNameFromEnvironment)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let serviceURL = try resolveCLIServiceURL(invocation)
    let engine = try makeAuthenticationEngine(invocation: invocation, serviceURL: serviceURL, session: session)
    await engine.register(displayName: displayName, password: password)
    return try await persistedResult(invocation, engine: engine, serviceURL: serviceURL)
}

func registerPassword(_ invocation: Invocation) throws -> String {
    if !invocation.password.isEmpty { return invocation.password }
    if let runtime = invocation.runtime {
        return try runtime.readPasswordLine()
    }
    return try CLISecretInput.readLine()
}

@MainActor
private func persistedResult(_ invocation: Invocation, engine: AuthenticationEngine, serviceURL: URL) async throws -> CLIResult {
    if engine.persistence != .persisted {
        let revokeProblem = await engine.revokeUnsavedIssuedCredential()
        if var failure = engine.failure {
            if revokeProblem != nil {
                failure.message += " 未保存的设备凭据未能吊销。"
            }
            throw cliFailure(failure)
        }
        if let revokeProblem {
            throw cliFailure(revokeProblem)
        }
        throw CLIFailure.usage("登录没有完成")
    }
    if engine.phase != .ready || engine.failure != nil {
        if let failure = engine.failure { throw cliFailure(failure) }
        throw CLIFailure.usage("登录没有完成")
    }
    guard let accountID = engine.accountID, let deviceID = engine.thisDeviceID else {
        throw CLIFailure.usage("登录没有完成")
    }
    let report = PersistedSessionReport(
        accountID: accountID,
        deviceID: deviceID,
        serviceURL: serviceURL.absoluteString,
        persistence: "persisted",
        keychainNamespace: CLIKeychainNamespace.hub,
        sharesHubLoginWithApp: CLIKeychainNamespace.sharesHubLoginWithApp
    )
    let text = """
    accountID: \(report.accountID)
    deviceID: \(report.deviceID)
    serviceURL: \(report.serviceURL)
    persistence: \(report.persistence)
    keychainNamespace: \(report.keychainNamespace)
    sharesHubLoginWithApp: \(report.sharesHubLoginWithApp)
    """
    return try finish(invocation, value: report, text: text)
}

@MainActor
func authStatus(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
    let serviceURL = try resolveCLIServiceURL(invocation)
    let diagnostics = (invocation.command as? AuthStatusCommand)?.diagnostics == true
    if let explicit = invocation.explicitToken {
        return try await explicitStatus(invocation, serviceURL: serviceURL, token: explicit, session: session, diagnostics: diagnostics)
    }
    let engine = try makeAuthenticationEngine(invocation: invocation, serviceURL: serviceURL, session: session)
    await engine.restore()
    if let failure = engine.failure, engine.phase == .failed {
        throw cliFailure(failure)
    }
    let deviceID = try ledgerDeviceID(invocation, serviceURL: serviceURL, accountID: engine.accountID)
    return try statusResult(
        invocation,
        authenticated: engine.authenticated,
        origin: engine.authenticated ? "persisted" : "absent",
        accountID: engine.accountID,
        deviceID: deviceID,
        serviceURL: serviceURL,
        persistence: persistenceName(engine.persistence),
        diagnostic: diagnostics ? engine.credentialFailureDetail?.diagnosticText : nil
    )
}

@MainActor
func authRestore(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
    let serviceURL = try resolveCLIServiceURL(invocation)
    if let explicit = invocation.explicitToken {
        let client = hubClient(invocation, serviceURL: serviceURL, token: explicit, session: session)
        let profile: Me
        do { profile = try await client.me() } catch let error as HubClientError { throw mapClientError(error, deploy: false) }
        let deviceID = try ledgerDeviceID(invocation, serviceURL: serviceURL, accountID: profile.account.id.raw)
        return try statusResult(
            invocation, authenticated: true, origin: "explicit", accountID: profile.account.id.raw,
            deviceID: deviceID, serviceURL: serviceURL, persistence: "memoryOnly", diagnostic: nil
        )
    }
    let engine = try makeAuthenticationEngine(invocation: invocation, serviceURL: serviceURL, session: session)
    await engine.restore()
    guard engine.authenticated, engine.phase == .ready, engine.failure == nil else {
        if let failure = engine.failure { throw cliFailure(failure) }
        throw CLIFailure.unauthenticated("没有可恢复的登录")
    }
    return try statusResult(
        invocation, authenticated: true, origin: "persisted", accountID: engine.accountID,
        deviceID: engine.thisDeviceID, serviceURL: serviceURL, persistence: persistenceName(engine.persistence), diagnostic: nil
    )
}

@MainActor
func authLogout(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
    let serviceURL = try resolveCLIServiceURL(invocation)
    if let explicit = invocation.explicitToken {
        let client = hubClient(invocation, serviceURL: serviceURL, token: explicit, session: session)
        let profile: Me
        do { profile = try await client.me() } catch let error as HubClientError { throw mapClientError(error, deploy: false) }
        if try await storedAccountID(invocation, serviceURL: serviceURL) == profile.account.id.raw {
            try await logoutStored(invocation, serviceURL: serviceURL, session: session)
        }
        return try finish(invocation, value: LogoutReport(remoteRevoke: false), text: "已完成本地退出。这不是远端吊销。")
    }
    try await logoutStored(invocation, serviceURL: serviceURL, session: session)
    return try finish(invocation, value: LogoutReport(remoteRevoke: false), text: "已完成本地退出。这不是远端吊销。")
}

@MainActor
func authRevokeDevice(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
    let serviceURL = try resolveCLIServiceURL(invocation)
    if let explicit = invocation.explicitToken {
        let client = hubClient(invocation, serviceURL: serviceURL, token: explicit, session: session)
        let profile: Me
        do { profile = try await client.me() } catch let error as HubClientError { throw mapClientError(error, deploy: false) }
        guard let deviceID = try ledgerDeviceID(invocation, serviceURL: serviceURL, accountID: profile.account.id.raw),
              profile.devices.contains(where: { $0.id.raw == deviceID }) else {
            throw CLIFailure.usage("register this Mac with: agent-hub devices register")
        }
        do {
            _ = try await client.revokeDeviceCredential(deviceId: deviceID)
        } catch let error as HubClientError {
            throw mapClientError(error, deploy: false)
        }
        if try await storedAccountID(invocation, serviceURL: serviceURL) == profile.account.id.raw {
            try await logoutStored(invocation, serviceURL: serviceURL, session: session)
        }
        return try finish(invocation, value: RevokeReport(deviceID: deviceID, remoteRevoke: true), text: "已吊销本机设备凭据。")
    }
    let engine = try makeAuthenticationEngine(invocation: invocation, serviceURL: serviceURL, session: session)
    await engine.restore()
    guard engine.authenticated, engine.phase == .ready else {
        if let failure = engine.failure { throw cliFailure(failure) }
        throw CLIFailure.unauthenticated("没有可恢复的登录")
    }
    guard let deviceID = engine.thisDeviceID else {
        throw CLIFailure.usage("register this Mac with: agent-hub devices register")
    }
    await engine.revokeThisDeviceCredential()
    if let failure = engine.failure { throw cliFailure(failure) }
    return try finish(invocation, value: RevokeReport(deviceID: deviceID, remoteRevoke: true), text: "已吊销本机设备凭据，并完成本地退出。")
}

func oidcStatus(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
    let serviceURL = try resolveCLIServiceURL(invocation)
    let client = hubClient(invocation, serviceURL: serviceURL, token: nil, session: session)
    do {
        let status = try await client.oidcStatus()
        return try finish(invocation, value: OidcStatusReport(enabled: status.enabled, route: "present"), text: "enabled: \(status.enabled)")
    } catch let error as HubClientError {
        if case let .http(server) = error, server.status == 404 {
            return try finish(invocation, value: OidcStatusReport(enabled: false, route: "missing"), text: "enabled: false")
        }
        if case .malformedHTTP(404) = error {
            return try finish(invocation, value: OidcStatusReport(enabled: false, route: "missing"), text: "enabled: false")
        }
        throw mapClientError(error, deploy: false)
    } catch {
        throw mapTransportFailure(error) ?? CLIFailure.network("Network request failed; the server outcome is unknown.")
    }
}

@MainActor
func oidcLogin(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
    let serviceURL = try resolveCLIServiceURL(invocation)
    guard let runtime = invocation.runtime else { throw CLIFailure.usage("CLI runtime is not configured") }
    let engine = try makeAuthenticationEngine(invocation: invocation, serviceURL: serviceURL, session: session)
    let flow = OidcLoginFlow(
        browser: runtime.oidcBrowser,
        baseURL: serviceURL,
        deadline: Date().addingTimeInterval(5 * 60)
    )
    let api = HubAuthenticationClient(client: hubClient(invocation, serviceURL: serviceURL, token: nil, session: session))
    let result = await flow.start(api: api) { code in
        await engine.signInWithOidc(code: code)
        if engine.phase == .ready, engine.persistence == .persisted, engine.failure == nil {
            return .completed
        }
        if let failure = engine.failure { return .failed(failure) }
        return .failed(AuthenticationFailure(code: "OIDC_UNAVAILABLE", message: OidcLoginMessage.text(for: "OIDC_UNAVAILABLE"), status: nil))
    }
    switch result {
    case .disabled, .unavailable:
        throw CLIFailure(exitCode: 7, errorCode: "OIDC_UNAVAILABLE", message: OidcLoginMessage.text(for: "OIDC_UNAVAILABLE"), details: .null)
    case .cancelled:
        throw CLIFailure(exitCode: 2, errorCode: "OIDC_CANCELLED", message: OidcLoginMessage.text(for: "OIDC_CANCELLED"), details: .null)
    case let .failed(failure):
        throw cliFailure(failure)
    case .completed:
        return try await persistedResult(invocation, engine: engine, serviceURL: serviceURL)
    }
}

func resolvedHubToken(_ invocation: Invocation, serviceURL: URL) async throws -> String {
    if let explicit = invocation.explicitToken { return explicit }
    guard let accountID = try await storedAccountID(invocation, serviceURL: serviceURL) else {
        throw CLIFailure.unauthenticated("a PAT is required; set AGENT_HUB_TOKEN or pass --token")
    }
    guard let runtime = invocation.runtime else { throw CLIFailure.usage("CLI runtime is not configured") }
    let key = try CredentialKey(serviceURL: serviceURL, accountID: accountID)
    let disabled = try await MainActor.run {
        try FileAccountSelectionStore(file: runtime.paths.accountSelectionFile).isAutomaticRestoreDisabled(key)
    }
    if disabled {
        throw CLIFailure.unauthenticated("a PAT is required; set AGENT_HUB_TOKEN or pass --token")
    }
    do {
        guard let stored = try await runtime.credentials.read(key) else {
            throw CLIFailure.unauthenticated("a PAT is required; set AGENT_HUB_TOKEN or pass --token")
        }
        return stored.token
    } catch let failure as CLIFailure {
        throw failure
    } catch {
        throw credentialReadFailure(error)
    }
}

private func explicitStatus(
    _ invocation: Invocation,
    serviceURL: URL,
    token: String,
    session: URLSession,
    diagnostics: Bool
) async throws -> CLIResult {
    let client = hubClient(invocation, serviceURL: serviceURL, token: token, session: session)
    let profile: Me
    do { profile = try await client.me() } catch let error as HubClientError { throw mapClientError(error, deploy: false) }
    let deviceID = try ledgerDeviceID(invocation, serviceURL: serviceURL, accountID: profile.account.id.raw)
    return try statusResult(
        invocation, authenticated: true, origin: "explicit", accountID: profile.account.id.raw,
        deviceID: deviceID, serviceURL: serviceURL, persistence: "memoryOnly",
        diagnostic: diagnostics ? nil : nil
    )
}

private func statusResult(
    _ invocation: Invocation,
    authenticated: Bool,
    origin: String,
    accountID: String?,
    deviceID: String?,
    serviceURL: URL,
    persistence: String,
    diagnostic: String?
) throws -> CLIResult {
    let report = AuthStatusReport(
        authenticated: authenticated,
        origin: origin,
        accountID: accountID,
        deviceID: deviceID,
        serviceURL: serviceURL.absoluteString,
        persistence: persistence,
        keychainNamespace: CLIKeychainNamespace.hub,
        sharesHubLoginWithApp: CLIKeychainNamespace.sharesHubLoginWithApp,
        diagnostic: diagnostic
    )
    var lines = [
        "authenticated: \(authenticated)",
        "origin: \(origin)",
        "serviceURL: \(report.serviceURL)",
        "persistence: \(persistence)",
        "keychainNamespace: \(report.keychainNamespace)",
        "sharesHubLoginWithApp: \(report.sharesHubLoginWithApp)",
    ]
    if let accountID { lines.append("accountID: \(accountID)") }
    if let deviceID { lines.append("deviceID: \(deviceID)") }
    if let diagnostic { lines.append("diagnostic: \(diagnostic)") }
    return try finish(invocation, value: report, text: lines.joined(separator: "\n"))
}

@MainActor
private func logoutStored(_ invocation: Invocation, serviceURL: URL, session: URLSession) async throws {
    let engine = try makeAuthenticationEngine(invocation: invocation, serviceURL: serviceURL, session: session)
    await engine.logout()
    if engine.persistence == .cleanupIncomplete || engine.failure?.code == "CREDENTIAL_CLEANUP_INCOMPLETE" {
        if let failure = engine.failure { throw cliFailure(failure) }
        throw CLIFailure(exitCode: 8, errorCode: "CREDENTIAL_CLEANUP_INCOMPLETE", message: "已本地退出，但钥匙串清理未完成。残留凭据不会自动恢复；这不是远端吊销。", details: .null)
    }
}

private func storedAccountID(_ invocation: Invocation, serviceURL: URL) async throws -> String? {
    guard let runtime = invocation.runtime else { return nil }
    let service = try CredentialKey.normalizedService(serviceURL)
    do {
        return try await MainActor.run {
            try FileAccountSelectionStore(file: runtime.paths.accountSelectionFile).lastAccountID(service: service)
        }
    } catch {
        throw accountSelectionFailure(error)
    }
}

private func ledgerDeviceID(_ invocation: Invocation, serviceURL: URL, accountID: String?) throws -> String? {
    guard let accountID, let runtime = invocation.runtime else { return nil }
    return try LocalInstallationStore(directory: runtime.paths.deviceLedgerDirectory)
        .deviceID(serviceURL: serviceURL.absoluteString, accountID: accountID)
}

private func hubClient(_ invocation: Invocation, serviceURL: URL, token: String?, session: URLSession) -> HubAPIClient {
    let makeClient = invocation.runtime?.makeClient ?? CLIRuntime.defaultMakeClient
    return makeClient(serviceURL, token, session)
}

private func persistenceName(_ state: CredentialPersistenceState) -> String {
    switch state {
    case .memoryOnly: "memoryOnly"
    case .persisted: "persisted"
    case .notPersisted: "notPersisted"
    case .cleanupIncomplete: "cleanupIncomplete"
    }
}

enum CLISecretInput {
    static func readLine() throws -> String {
        var previous = termios()
        let terminal = tcgetattr(STDIN_FILENO, &previous) == 0
        if terminal {
            var hidden = previous
            hidden.c_lflag &= ~tcflag_t(ECHO)
            _ = tcsetattr(STDIN_FILENO, TCSANOW, &hidden)
        }
        defer { if terminal { _ = tcsetattr(STDIN_FILENO, TCSANOW, &previous) } }
        var bytes = Data()
        while true {
            let next = FileHandle.standardInput.readData(ofLength: 1)
            if next.isEmpty || next.first == 10 { break }
            guard bytes.count < 262_144 else { throw CLIFailure.usage("secret stdin exceeds its limit") }
            bytes.append(next)
        }
        if bytes.last == 13 { bytes.removeLast() }
        guard let value = String(data: bytes, encoding: .utf8), !value.contains("\0") else {
            throw CLIFailure.usage("secret stdin must be UTF-8 text")
        }
        return value
    }
}
