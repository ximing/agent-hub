import AgentHubContract
import Foundation

public enum AuthenticationPhase: Equatable, Sendable {
    case signedOut
    case loading
    case readingCredential
    case validatingMe
    case ready
    case failed
}

public struct AuthenticationFailure: Equatable, Sendable {
    public var code: String
    public var message: String
    public var status: Int?

    public init(code: String, message: String, status: Int?) {
        self.code = code
        self.message = message
        self.status = status
    }
}

public enum CredentialPersistenceState: Equatable, Sendable {
    case memoryOnly, persisted, notPersisted, cleanupIncomplete
}

public enum AuthenticationClientBinding: Equatable, Sendable {
    case unchanged
    case clear
    case latest
}

public struct AuthenticationCredentialContext {
    public let service: String
    public let serviceURL: URL
    public let store: any CredentialStore
    public let preferences: any AccountSelectionStore

    public init(serviceURL: URL, store: any CredentialStore, preferences: any AccountSelectionStore) throws {
        service = try CredentialKey.normalizedService(serviceURL)
        self.serviceURL = serviceURL
        self.store = store
        self.preferences = preferences
    }

    public init(service: String, serviceURL: URL, store: any CredentialStore, preferences: any AccountSelectionStore) {
        self.service = service
        self.serviceURL = serviceURL
        self.store = store
        self.preferences = preferences
    }
}

public struct AuthenticationSnapshot: Sendable {
    public var phase: AuthenticationPhase
    public var oidcEnabled: Bool
    public var authenticated: Bool
    public var failure: AuthenticationFailure?
    public var accountName: String?
    public var devices: [Device]
    public var lastLoginDisplayName: String?
    public var lastLoginFieldNames: [String]
    public var accountID: String?
    public var thisDeviceID: String?
    public var sessionEpoch: UInt64
    public var persistence: CredentialPersistenceState
    public var credentialFailureDetail: CredentialFailureDetail?
    public var isSavingCredential: Bool
    public var pendingSaveMatches: Bool
    public var displayNameUpdate: String?
    public var clientBinding: AuthenticationClientBinding
}

@MainActor
public protocol AuthenticationHooks: AnyObject {
    func apply(_ snapshot: AuthenticationSnapshot)
    func sessionWillChange()
}

/// The app session coordinator. The CLI uses the same adopt, restore, save, and revoke order.
@MainActor
public final class AuthenticationEngine {
    public let accessTokenLabel: String
    public let installationRepository: LocalInstallationRepository?
    public private(set) var installationAccess = LocalInstallationAccess()
    public private(set) var oidcEnabled = false
    public private(set) var phase: AuthenticationPhase = .signedOut
    public private(set) var authenticated = false
    public private(set) var failure: AuthenticationFailure?
    public private(set) var accountName: String?
    public private(set) var devices: [Device] = []
    public private(set) var lastLoginDisplayName: String?
    public private(set) var lastLoginFieldNames: [String] = []
    public private(set) var accountID: String?
    public private(set) var thisDeviceID: String?
    public private(set) var sessionEpoch: UInt64 = 0
    public private(set) var persistence: CredentialPersistenceState = .memoryOnly
    public private(set) var credentialFailureDetail: CredentialFailureDetail?
    public private(set) var isSavingCredential = false
    public weak var hooks: (any AuthenticationHooks)?

    public var canRetryCredentialSave: Bool {
        authenticated && persistence == .notPersisted && pendingPersistence?.epoch == sessionEpoch && !isSavingCredential
    }

    public var pendingSaveMatches: Bool { pendingPersistence?.epoch == sessionEpoch }

    private let context: AuthenticationCredentialContext?
    private let idempotencyKey: @MainActor () -> String
    private let deviceName: @MainActor () -> String
    private let makeAPI: @MainActor (String?) -> any AuthenticationAPI
    private let profileRead = AuthenticationReadSlot()
    private var currentCredential: (key: CredentialKey, version: ExpectedCredentialVersion)?
    private var didAttemptRestore = false
    private var pendingPersistence: PendingCredentialPersistence?
    private var clientBinding: AuthenticationClientBinding = .unchanged
    private var displayNameUpdate: String?
    /// Bearer for the published session. It is not copied into snapshots or command output.
    private var sessionToken: String?
    /// Id from the access token issued by this login. Compensation deletes this id only.
    private var unsavedIssuedAccessTokenID: String?
    private struct PendingCredentialPersistence {
        let key: CredentialKey
        let credential: StoredCredential
        let epoch: UInt64
        var expectedVersion: ExpectedCredentialVersion?
    }

    public init(
        context: AuthenticationCredentialContext?,
        installationStore: LocalInstallationStore?,
        accessTokenLabel: String,
        idempotencyKey: @escaping @MainActor () -> String,
        deviceName: @escaping @MainActor () -> String = { AuthenticationDeviceName.current() },
        makeAPI: @escaping @MainActor (String?) -> any AuthenticationAPI
    ) {
        self.context = context
        self.installationRepository = installationStore.map { LocalInstallationRepository(store: $0) }
        self.accessTokenLabel = accessTokenLabel
        self.idempotencyKey = idempotencyKey
        self.deviceName = deviceName
        self.makeAPI = makeAPI
    }

    public var isBusy: Bool { phase == .loading || phase == .readingCredential || phase == .validatingMe }

    public func restoreIfNeeded() async {
        guard !didAttemptRestore else { return }
        await restore()
    }

    /// A retry uses the same chosen account, never enumeration or PAT issuance.
    public func restore() async {
        didAttemptRestore = true
        let epoch = beginSessionChange()
        guard let context else { return }
        let id: String?
        do {
            id = try context.preferences.lastAccountID(service: context.service)
        } catch {
            guard isCurrent(epoch) else { return }
            fail(code: "ACCOUNT_SELECTION", message: "账户选择无法读取。")
            return
        }
        guard let id, let key = try? CredentialKey(serviceURL: context.serviceURL, accountID: id) else { return }
        let disabled: Bool
        do {
            disabled = try context.preferences.isAutomaticRestoreDisabled(key)
        } catch {
            guard isCurrent(epoch) else { return }
            fail(code: "ACCOUNT_SELECTION", message: "账户选择无法读取。")
            return
        }
        guard !disabled else { return }
        phase = .readingCredential
        touch()
        await context.store.activateEpoch(epoch)
        guard isCurrent(epoch) else { settleCancellation(epoch); return }
        var readVersion: UUID?
        do {
            let stored = try await context.store.read(key)
            try checkCurrent(epoch)
            guard let stored else {
                phase = .signedOut
                let legacy = (try? context.preferences.needsCredentialBackendLogin(service: context.service)) ?? false
                if legacy {
                    failure = AuthenticationFailure(code: "KEYCHAIN_BACKEND_LOGIN_REQUIRED", message: "此发行方式未找到已保存登录。请显式登录以保存到系统钥匙串；旧版凭据已原样保留。", status: nil)
                }
                touch()
                return
            }
            readVersion = stored.credentialVersion
            currentCredential = (key, .equals(stored.credentialVersion))
            phase = .validatingMe
            let client = makeAPI(stored.token)
            touch()
            let profile = try await readProfile(client, epoch: epoch)
            try checkCurrent(epoch)
            guard profile.account.id.raw == key.accountID else {
                try? context.preferences.disableAutomaticRestore(key)
                fail(code: "ACCOUNT_MISMATCH", message: "凭据所属账户与选择不符，已停止自动恢复。请显式登录。")
                return
            }
            if let installationRepository {
                let deviceID = try await installationRepository.deviceID(
                    serviceURL: context.serviceURL.absoluteString,
                    accountID: key.accountID,
                    access: installationAccess
                )
                try checkCurrent(epoch)
                thisDeviceID = deviceID
                touch()
            }
            persistence = .persisted
            publish(profile, token: stored.token)
        } catch {
            guard sessionEpoch == epoch else { return }
            if AuthenticationFailureMapper.isCancellation(error) || Task.isCancelled { settleCancellation(epoch); return }
            let presented = sessionFailure(error)
            if presented.status == 401, let readVersion {
                do {
                    let result = try await context.store.remove(key, epoch: epoch, expectedVersion: .equals(readVersion))
                    try checkCurrent(epoch)
                    if result == .superseded { phase = .signedOut; touch(); return }
                } catch {
                    guard isCurrent(epoch) else { settleCancellation(epoch); return }
                    persistence = .cleanupIncomplete
                }
                guard isCurrent(epoch) else { settleCancellation(epoch); return }
                try? context.preferences.disableAutomaticRestore(key)
            }
            failure = presented
            phase = .failed
            touch()
        }
    }

    public func signIn(displayName: String, password: String) async {
        await openSession(displayName: displayName, password: password, minimumPasswordLength: 1) { client, request in
            try await client.login(request)
        }
    }

    public func register(displayName: String, password: String) async {
        await openSession(displayName: displayName, password: password, minimumPasswordLength: 8) { client, request in
            try await client.register(request)
        }
    }

    public func signInWithOidc(code: String) async {
        didAttemptRestore = true
        let epoch = beginSessionChange()
        phase = .loading
        failure = nil
        authenticated = false
        clientBinding = .clear
        accountName = nil
        devices = []
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            phase = .failed
            failure = AuthenticationFailure(code: "INVALID_REQUEST", message: "统一登录没有返回授权码。", status: nil)
            touch()
            return
        }
        touch()
        if let context { await context.store.activateEpoch(epoch) }
        guard isCurrent(epoch) else { settleCancellation(epoch); return }
        do {
            let loggedIn = try await makeAPI(nil).exchangeOidc(code: trimmed)
            try await adoptLogin(loggedIn, epoch: epoch)
        } catch {
            guard self.sessionEpoch == epoch else { return }
            clientBinding = .clear
            authenticated = false
            failure = (AuthenticationFailureMapper.isCancellation(error) || Task.isCancelled) ? nil : sessionFailure(error)
            phase = failure == nil ? .signedOut : .failed
            touch()
        }
    }

    public func refreshOidcStatus() async {
        do {
            oidcEnabled = try await makeAPI(nil).oidcStatus().enabled
        } catch {
            oidcEnabled = false
        }
        touch()
    }

    public func retryCredentialSave() async {
        guard canRetryCredentialSave, let intent = pendingPersistence, sessionToken != nil else { return }
        let epoch = sessionEpoch
        isSavingCredential = true
        touch()
        defer {
            if sessionEpoch == epoch {
                isSavingCredential = false
                touch()
            }
        }
        do {
            let profile = try await makeAPI(intent.credential.token).me()
            try checkCurrent(epoch)
            guard profile.account.id.raw == intent.key.accountID else {
                try? context?.preferences.disableAutomaticRestore(intent.key)
                _ = beginSessionChange()
                failure = AuthenticationFailure(code: "ACCOUNT_MISMATCH", message: "账户已经变化，请显式登录。", status: nil)
                phase = .failed
                touch()
                return
            }
            await savePendingCredential(epoch: epoch)
        } catch {
            guard isCurrent(epoch) else { return }
            if AuthenticationFailureMapper.isCancellation(error) { return }
            let presented = sessionFailure(error)
            if presented.status == 401 {
                try? context?.preferences.disableAutomaticRestore(intent.key)
                _ = beginSessionChange()
                phase = .failed
            }
            failure = presented
            if sessionEpoch != epoch { touch() }
        }
    }

    public func cancelReads() {
        installationAccess.invalidate()
        installationAccess = LocalInstallationAccess()
        sessionEpoch += 1
        pendingPersistence = nil
        isSavingCredential = false
        profileRead.cancel()
        if isBusy { phase = .signedOut }
        touch()
        if let context {
            let epoch = sessionEpoch
            Task { await context.store.activateEpoch(epoch) }
        }
    }

    public func logout() async {
        let old = currentCredential
        let selected: CredentialKey?
        if let context {
            do {
                selected = try context.preferences.lastAccountID(service: context.service).flatMap {
                    try? CredentialKey(serviceURL: context.serviceURL, accountID: $0)
                }
            } catch {
                selected = old?.key
            }
        } else {
            selected = nil
        }
        let epoch = beginSessionChange()
        didAttemptRestore = true
        guard let context, let key = old?.key ?? selected else { return }
        do {
            try context.preferences.disableAutomaticRestore(key)
        } catch {
            guard isCurrent(epoch) else { return }
            cleanupFailed()
            return
        }
        await context.store.activateEpoch(epoch)
        guard isCurrent(epoch) else { settleCancellation(epoch); return }
        do {
            let expected: ExpectedCredentialVersion
            if let old { expected = old.version }
            else {
                let stored = try await context.store.read(key)
                try checkCurrent(epoch)
                expected = stored.map { .equals($0.credentialVersion) } ?? .absent
            }
            let result = try await context.store.remove(key, epoch: epoch, expectedVersion: expected)
            try checkCurrent(epoch)
            if result == .superseded { cleanupFailed(); return }
        } catch {
            guard isCurrent(epoch) else { settleCancellation(epoch); return }
            credentialFailureDetail = Self.credentialDetail(error)
            cleanupFailed()
        }
    }

    /// Revokes only the access token id issued by this unsaved login.
    /// The call is `DELETE /api/v1/auth/access-tokens/:id`. It does not ask the server which credential
    /// the device currently points at, so a concurrent login's replacement PAT stays valid.
    /// The server still keeps one PAT per device: a later successful login on that device revokes the
    /// previous PAT, including one the app already stored. Separate Keychain namespaces do not remove that limit.
    @discardableResult
    public func revokeUnsavedIssuedCredential() async -> AuthenticationFailure? {
        guard persistence != .persisted, let token = sessionToken, let tokenID = unsavedIssuedAccessTokenID else {
            sessionToken = nil
            unsavedIssuedAccessTokenID = nil
            return nil
        }
        sessionToken = nil
        unsavedIssuedAccessTokenID = nil
        do {
            _ = try await makeAPI(token).revokeAccessToken(id: tokenID)
            return nil
        } catch {
            return sessionFailure(error)
        }
    }

    public func revokeThisDeviceCredential() async {
        guard phase == .ready, let deviceID = thisDeviceID, let token = sessionToken else { return }
        do {
            _ = try await makeAPI(token).revokeDeviceCredential(deviceId: deviceID)
            await logout()
        } catch {
            guard !AuthenticationFailureMapper.isCancellation(error), !Task.isCancelled else { return }
            failure = sessionFailure(error)
            touch()
        }
    }

    public func registerCreatedDevice(_ device: Device) {
        devices.removeAll { $0.id == device.id }
        devices.append(device)
        touch()
    }

    private func openSession(
        displayName: String,
        password: String,
        minimumPasswordLength: Int,
        authenticate: (any AuthenticationAPI, LoginRequest) async throws -> LoginResponse
    ) async {
        didAttemptRestore = true
        let epoch = beginSessionChange()
        phase = .loading
        failure = nil
        authenticated = false
        clientBinding = .clear
        accountName = nil
        devices = []
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, password.count >= minimumPasswordLength else {
            phase = .failed
            failure = AuthenticationFailure(
                code: "INVALID_REQUEST",
                message: sessionInputMessage(displayName: trimmedName, password: password, minimumPasswordLength: minimumPasswordLength),
                status: nil
            )
            touch()
            return
        }
        touch()
        if let context { await context.store.activateEpoch(epoch) }
        guard isCurrent(epoch) else { settleCancellation(epoch); return }
        let request = LoginRequest(displayName: trimmedName, password: password)
        recordLoginFields(request)
        touch()
        do {
            let loggedIn = try await authenticate(makeAPI(nil), request)
            try await adoptLogin(loggedIn, epoch: epoch)
        } catch {
            guard self.sessionEpoch == epoch else { return }
            clientBinding = .clear
            authenticated = false
            failure = (AuthenticationFailureMapper.isCancellation(error) || Task.isCancelled) ? nil : sessionFailure(error)
            phase = failure == nil ? .signedOut : .failed
            touch()
        }
    }

    private func adoptLogin(_ loggedIn: LoginResponse, epoch: UInt64) async throws {
        try checkCurrent(epoch)
        let session = makeAPI(loggedIn.token)
        let issuedKey = idempotencyKey()
        let deviceID = try await resolveThisDevice(sessionClient: session, epoch: epoch)
        try checkCurrent(epoch)
        let issued = try await session.issueAccessToken(
            IssueAccessTokenBody(deviceId: deviceID, label: accessTokenLabel),
            idempotencyKey: issuedKey
        )
        unsavedIssuedAccessTokenID = issued.accessToken.id.raw
        try checkCurrent(epoch)
        let pat = makeAPI(issued.token)
        let profile = try await readProfile(pat, epoch: epoch)
        try checkCurrent(epoch)
        if let context {
            let key = try CredentialKey(serviceURL: context.serviceURL, accountID: profile.account.id.raw)
            pendingPersistence = PendingCredentialPersistence(key: key, credential: StoredCredential(token: issued.token), epoch: epoch)
            await savePendingCredential(epoch: epoch)
            try checkCurrent(epoch)
            try context.preferences.didSignIn(key)
        }
        try checkCurrent(epoch)
        if let name = profile.account.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            displayNameUpdate = name
        }
        publish(profile, token: issued.token)
    }

    private func savePendingCredential(epoch: UInt64) async {
        guard let context, var intent = pendingPersistence, intent.epoch == epoch, isCurrent(epoch) else { return }
        do {
            if intent.expectedVersion == nil {
                let existing = try await context.store.read(intent.key)
                try checkCurrent(epoch)
                intent.expectedVersion = existing.map { .equals($0.credentialVersion) } ?? .absent
                pendingPersistence = intent
                currentCredential = (intent.key, intent.expectedVersion!)
            }
            let result = try await context.store.save(
                intent.credential,
                for: intent.key,
                epoch: epoch,
                expectedVersion: intent.expectedVersion!
            )
            try checkCurrent(epoch)
            guard result == .applied else {
                pendingPersistence = nil
                persistence = .notPersisted
                failure = AuthenticationFailure(code: "CREDENTIAL_SUPERSEDED", message: "钥匙串凭据已被更新，已停止保存。请显式登录以确认账户。", status: nil)
                touch()
                return
            }
            currentCredential = (intent.key, .equals(intent.credential.credentialVersion))
            persistence = .persisted
            unsavedIssuedAccessTokenID = nil
            pendingPersistence = nil
            credentialFailureDetail = nil
            failure = nil
            touch()
        } catch {
            guard isCurrent(epoch) else { return }
            persistence = .notPersisted
            credentialFailureDetail = Self.credentialDetail(error)
            let recovery = credentialFailureDetail?.recoveryMessage ?? "请检查钥匙串访问权限后点击重试保存。"
            failure = AuthenticationFailure(code: "CREDENTIAL_NOT_SAVED", message: "本次登录可用，尚未保存登录状态。" + recovery, status: nil)
            touch()
        }
    }

    private func resolveThisDevice(sessionClient: any AuthenticationAPI, epoch: UInt64) async throws -> String? {
        guard let installationRepository, let context else { return nil }
        let access = installationAccess
        let profile = try await readProfile(sessionClient, epoch: epoch)
        try checkCurrent(epoch)
        let accountID = profile.account.id.raw
        let serviceURL = context.serviceURL.absoluteString
        let existing = try await installationRepository.deviceID(serviceURL: serviceURL, accountID: accountID, access: access)
        try checkCurrent(epoch)
        if let existing, profile.devices.contains(where: { $0.id.raw == existing }) {
            thisDeviceID = existing
            touch()
            return existing
        }
        let created = try await sessionClient.createDevice(
            CreateDeviceRequest(name: deviceName()),
            idempotencyKey: idempotencyKey()
        )
        try checkCurrent(epoch)
        try await installationRepository.record(serviceURL: serviceURL, accountID: accountID, deviceID: created.id.raw, access: access)
        try checkCurrent(epoch)
        thisDeviceID = created.id.raw
        touch()
        return created.id.raw
    }

    private func beginSessionChange() -> UInt64 {
        cancelReads()
        hooks?.sessionWillChange()
        sessionToken = nil
        unsavedIssuedAccessTokenID = nil
        clientBinding = .clear
        authenticated = false
        accountName = nil
        accountID = nil
        devices = []
        thisDeviceID = nil
        failure = nil
        currentCredential = nil
        persistence = .memoryOnly
        credentialFailureDetail = nil
        phase = .signedOut
        touch()
        return sessionEpoch
    }

    private func publish(_ profile: Me, token: String) {
        sessionToken = token
        clientBinding = .latest
        accountID = profile.account.id.raw
        accountName = profile.account.displayName
        devices = profile.devices
        authenticated = true
        phase = .ready
        touch()
    }

    private func readProfile(_ client: any AuthenticationAPI, epoch: UInt64) async throws -> Me {
        let read = profileRead.start { try await client.me() }
        defer { profileRead.finish(read.id) }
        return try await read.value { [weak self] in
            guard let self, self.sessionEpoch == epoch, self.profileRead.isCurrent(read.id) else { return }
            self.cancelReads()
        }
    }

    private func isCurrent(_ epoch: UInt64) -> Bool { sessionEpoch == epoch && !Task.isCancelled }
    private func checkCurrent(_ epoch: UInt64) throws {
        guard isCurrent(epoch) else { throw CancellationError() }
    }
    private func settleCancellation(_ epoch: UInt64) {
        guard sessionEpoch == epoch else { return }
        pendingPersistence = nil
        isSavingCredential = false
        phase = .signedOut
        failure = nil
        touch()
    }
    private func fail(code: String, message: String) {
        failure = AuthenticationFailure(code: code, message: message, status: nil)
        phase = .failed
        touch()
    }
    private func cleanupFailed() {
        persistence = .cleanupIncomplete
        failure = AuthenticationFailure(code: "CREDENTIAL_CLEANUP_INCOMPLETE", message: "已本地退出，但钥匙串清理未完成。残留凭据不会自动恢复；这不是远端吊销。", status: nil)
        touch()
    }

    private static func credentialDetail(_ error: Error) -> CredentialFailureDetail? {
        if case let CredentialStoreError.system(detail) = error { return detail }
        return nil
    }

    private func sessionFailure(_ error: Error) -> AuthenticationFailure {
        if let error = error as? CredentialStoreError {
            credentialFailureDetail = Self.credentialDetail(error)
            switch error {
            case let .system(detail):
                return AuthenticationFailure(code: "KEYCHAIN_" + detail.category.rawValue.uppercased(), message: detail.recoveryMessage.replacingOccurrences(of: "重试保存", with: "重试恢复"), status: nil)
            case .locked:
                return AuthenticationFailure(code: "KEYCHAIN_LOCKED", message: "钥匙串暂不可用。解锁后重试恢复。", status: nil)
            case .denied:
                return AuthenticationFailure(code: "KEYCHAIN_DENIED", message: "钥匙串访问被拒绝。允许访问后重试恢复。", status: nil)
            default:
                return AuthenticationFailure(code: "KEYCHAIN_UNAVAILABLE", message: "无法读取已保存的凭据。可重试或显式登录。", status: nil)
            }
        }
        let mapped = AuthenticationFailureMapper.present(error)
        if mapped.status == 409 {
            return AuthenticationFailure(code: mapped.code, message: "这个显示名已经注册。", status: 409)
        }
        return AuthenticationFailure(
            code: mapped.code,
            message: mapped.status == 401 ? "凭据已失效，请重新登录。" : "无法验证会话，请检查服务连接后重试。",
            status: mapped.status
        )
    }

    private func sessionInputMessage(displayName: String, password: String, minimumPasswordLength: Int) -> String {
        if displayName.isEmpty { return "显示名不能为空。" }
        if password.isEmpty { return "请输入密码。" }
        if password.count < minimumPasswordLength { return "密码至少 8 位。" }
        return "显示名或密码不符合要求。"
    }

    private func recordLoginFields(_ request: LoginRequest) {
        lastLoginDisplayName = request.displayName
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(request),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            lastLoginFieldNames = []
            return
        }
        lastLoginFieldNames = object.keys.sorted()
    }

    private func touch() {
        let snapshot = AuthenticationSnapshot(
            phase: phase,
            oidcEnabled: oidcEnabled,
            authenticated: authenticated,
            failure: failure,
            accountName: accountName,
            devices: devices,
            lastLoginDisplayName: lastLoginDisplayName,
            lastLoginFieldNames: lastLoginFieldNames,
            accountID: accountID,
            thisDeviceID: thisDeviceID,
            sessionEpoch: sessionEpoch,
            persistence: persistence,
            credentialFailureDetail: credentialFailureDetail,
            isSavingCredential: isSavingCredential,
            pendingSaveMatches: pendingSaveMatches,
            displayNameUpdate: displayNameUpdate,
            clientBinding: clientBinding
        )
        clientBinding = .unchanged
        displayNameUpdate = nil
        hooks?.apply(snapshot)
    }
}

public enum AuthenticationFailureMapper {
    public static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    public static func present(_ error: Error) -> AuthenticationFailure {
        switch error {
        case is CancellationError:
            return AuthenticationFailure(code: "CANCELLED", message: "请求已取消，写入结果需另行确认。", status: nil)
        case let error as URLError where error.code == .cancelled:
            return AuthenticationFailure(code: "CANCELLED", message: "请求已取消，写入结果需另行确认。", status: nil)
        case is URLError, is HTTPTransportError:
            return AuthenticationFailure(code: "TRANSPORT", message: "无法验证会话，请检查服务连接后重试。", status: nil)
        case let HubClientError.http(server):
            return AuthenticationFailure(code: server.code, message: server.message, status: server.status)
        case let HubClientError.conflict(server):
            return AuthenticationFailure(code: server.code, message: server.message, status: server.status)
        case HubClientError.transport:
            return AuthenticationFailure(code: "TRANSPORT", message: "无法验证会话，请检查服务连接后重试。", status: nil)
        case HubClientError.missingCredential:
            return AuthenticationFailure(code: "MISSING_CREDENTIAL", message: "未登录。", status: nil)
        case let HubClientError.invalidRequest(message):
            return AuthenticationFailure(code: "INVALID_REQUEST", message: message, status: nil)
        case let HubClientError.decoding(message):
            return AuthenticationFailure(code: "DECODING", message: message, status: nil)
        case let HubClientError.malformedHTTP(status):
            return AuthenticationFailure(code: "MALFORMED_HTTP", message: "HTTP \(status) 的响应不是可解析的错误对象。", status: status)
        default:
            return AuthenticationFailure(code: "UNKNOWN", message: "无法验证会话，请检查服务连接后重试。", status: nil)
        }
    }

    public static func transport(_ error: Error) -> AuthenticationFailure {
        let mapped = present(error)
        if mapped.code == "TRANSPORT" || (mapped.status ?? 0) >= 500 {
            return AuthenticationFailure(code: "TRANSPORT", message: "无法验证会话，请检查服务连接后重试。", status: mapped.status)
        }
        return AuthenticationFailure(code: mapped.code, message: "无法验证会话，请检查服务连接后重试。", status: mapped.status)
    }
}

@MainActor
private final class AuthenticationReadSlot {
    private var cancelTask: (() -> Void)?
    private var requestID = 0

    func start<Value: Sendable>(_ operation: @escaping @MainActor () async throws -> Value) -> AuthenticationRead<Value> {
        cancel()
        let task = Task {
            try Task.checkCancellation()
            do {
                let value = try await operation()
                try Task.checkCancellation()
                return value
            } catch {
                try Task.checkCancellation()
                throw error
            }
        }
        cancelTask = { task.cancel() }
        return AuthenticationRead(id: requestID, task: task)
    }

    func isCurrent(_ id: Int) -> Bool { requestID == id }

    func finish(_ id: Int) {
        if isCurrent(id) { cancelTask = nil }
    }

    func cancel() {
        requestID += 1
        cancelTask?()
        cancelTask = nil
    }
}

private struct AuthenticationRead<Value: Sendable>: Sendable {
    let id: Int
    let task: Task<Value, Error>

    func value(onCancel: @escaping @MainActor @Sendable () -> Void = {}) async throws -> Value {
        try await withTaskCancellationHandler {
            let value = try await task.value
            try Task.checkCancellation()
            return value
        } onCancel: {
            task.cancel()
            Task { @MainActor in onCancel() }
        }
    }
}
