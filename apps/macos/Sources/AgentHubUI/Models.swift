import AgentHubContract
import AgentHubCore
import CryptoKit
import Foundation

public enum HubFocusTarget: Equatable, Sendable {
    case displayName
    case search
    case promptTitle
    case promptBody
    case variableValue
    case revisionList
    case binding
    case deploy
}

public enum SessionPhase: Equatable, Sendable {
    case signedOut
    case loading
    case readingCredential
    case validatingMe
    case ready
    case failed
}

@MainActor
@Observable
public final class SessionModel {
    public var displayName = "agent-hub"
    public private(set) var oidcEnabled = false
    public private(set) var phase: SessionPhase = .signedOut
    public private(set) var authenticated = false
    public private(set) var failure: PresentedFailure?
    public private(set) var accountName: String?
    public private(set) var devices: [Device] = []
    public private(set) var lastLoginDisplayName: String?
    public private(set) var lastLoginFieldNames: [String] = []
    public private(set) var api: (any HubAPI)?
    public private(set) var accountID: String?
    /// Server device id recorded for this Mac, service, and account. Nil when no installation store is configured.
    public private(set) var thisDeviceID: String?
    public private(set) var sessionEpoch: UInt64 = 0
    public private(set) var persistence: CredentialPersistenceState = .memoryOnly
    /// Called synchronously before replacing the account context. The GUI first
    /// obtains draft transition admission; no credential is exposed here.
    public var onSessionChange: (@MainActor () -> Void)?

    private let makeClient: @MainActor (String?) -> any HubAPI
    public let runtime: RuntimeDependencies
    private let profileRead = ReadTaskSlot()
    private let credentials: SessionCredentialConfiguration?
    let installationRepository: LocalInstallationRepository?
    @ObservationIgnored private(set) var installationAccess = LocalInstallationAccess()
    private var currentCredential: (key: CredentialKey, version: ExpectedCredentialVersion)?
    private var didAttemptRestore = false
    public private(set) var credentialFailureDetail: CredentialFailureDetail?
    public private(set) var isSavingCredential = false
    @ObservationIgnored private var pendingPersistence: PendingCredentialPersistence?
    private struct PendingCredentialPersistence {
        let key: CredentialKey
        let credential: StoredCredential
        let epoch: UInt64
        var expectedVersion: ExpectedCredentialVersion?
    }
    public var canRetryCredentialSave: Bool {
        authenticated && persistence == .notPersisted && pendingPersistence?.epoch == sessionEpoch && !isSavingCredential
    }

    public init(
        runtime: RuntimeDependencies = .live,
        credentials: SessionCredentialConfiguration? = nil,
        installationStore: LocalInstallationStore? = nil,
        makeClient: @escaping @MainActor (String?) -> any HubAPI
    ) {
        self.runtime = runtime
        self.makeClient = makeClient
        self.credentials = credentials
        self.installationRepository = installationStore.map { LocalInstallationRepository(store: $0) }
    }

    public var presentsSuccess: Bool {
        phase == .ready && authenticated
    }

    public var isBusy: Bool { phase == .loading || phase == .readingCredential || phase == .validatingMe }

    public var rememberedServiceURL: String? { credentials?.serviceURL.absoluteString }

    public func restoreIfNeeded() async {
        guard !didAttemptRestore else { return }
        await restore()
    }

    /// A retry uses the same chosen account, never enumeration or PAT issuance.
    public func restore() async {
        didAttemptRestore = true
        let epoch = beginSessionChange()
        guard let credentials,
              let id = credentials.preferences.lastAccountID(service: credentials.service),
              let key = try? CredentialKey(serviceURL: credentials.serviceURL, accountID: id),
              !credentials.preferences.isAutomaticRestoreDisabled(key) else { return }
        phase = .readingCredential
        await credentials.store.activateEpoch(epoch)
        guard isCurrent(epoch) else { settleCancellation(epoch); return }
        var readVersion: UUID?
        do {
            let stored = try await credentials.store.read(key)
            try checkCurrent(epoch)
            guard let stored else {
                phase = .signedOut
                if credentials.preferences.needsCredentialBackendLogin(service: credentials.service) {
                    failure = PresentedFailure(code: "KEYCHAIN_BACKEND_LOGIN_REQUIRED", message: "此发行方式未找到已保存登录。请显式登录以保存到系统钥匙串；旧版凭据已原样保留。", status: nil)
                }
                return
            }
            readVersion = stored.credentialVersion
            currentCredential = (key, .equals(stored.credentialVersion))
            phase = .validatingMe
            let client = makeClient(stored.token)
            let profile = try await readProfile(client, epoch: epoch)
            try checkCurrent(epoch)
            guard profile.account.id.raw == key.accountID else {
                credentials.preferences.disableAutomaticRestore(key)
                fail(code: "ACCOUNT_MISMATCH", message: "凭据所属账户与选择不符，已停止自动恢复。请显式登录。")
                return
            }
            if let installationRepository {
                let deviceID = try await installationRepository.deviceID(serviceURL: credentials.serviceURL.absoluteString,
                    accountID: key.accountID, access: installationAccess)
                try checkCurrent(epoch)
                thisDeviceID = deviceID
            }
            persistence = .persisted
            publish(profile, client: client)
        } catch {
            guard sessionEpoch == epoch else { return }
            if HubFailureMap.isCancellation(error) || Task.isCancelled { settleCancellation(epoch); return }
            let presented = sessionFailure(error)
            if presented.status == 401, let readVersion {
                // Store repeats both guards inside its serial mutation boundary.
                do {
                    let result = try await credentials.store.remove(key, epoch: epoch, expectedVersion: .equals(readVersion))
                    try checkCurrent(epoch)
                    if result == .superseded { phase = .signedOut; return }
                } catch {
                    guard isCurrent(epoch) else { settleCancellation(epoch); return }
                    persistence = .cleanupIncomplete
                }
                guard isCurrent(epoch) else { settleCancellation(epoch); return }
                credentials.preferences.disableAutomaticRestore(key)
            }
            failure = presented
            phase = .failed
        }
    }

    /// Password is a parameter only. It is not stored on the model.
    public func signIn(displayName: String, password: String) async {
        await openSession(displayName: displayName, password: password, minimumPasswordLength: 1) { client, request in
            try await client.login(request)
        }
    }

    /// Creates the account, then continues with the same session and device credential as login.
    public func register(displayName: String, password: String) async {
        await openSession(displayName: displayName, password: password, minimumPasswordLength: 8) { client, request in
            try await client.register(request)
        }
    }

    /// Completes a unified-login handoff. The code is not a password and is not stored.
    public func signInWithOidc(code: String) async {
        didAttemptRestore = true
        let epoch = beginSessionChange()
        phase = .loading
        failure = nil
        authenticated = false
        api = nil
        accountName = nil
        devices = []
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            phase = .failed
            failure = PresentedFailure(code: "INVALID_REQUEST", message: "统一登录没有返回授权码。", status: nil)
            return
        }
        if let credentials { await credentials.store.activateEpoch(epoch) }
        guard isCurrent(epoch) else { settleCancellation(epoch); return }
        do {
            let loggedIn = try await makeClient(nil).exchangeOidc(code: trimmed)
            try await adoptLogin(loggedIn, epoch: epoch)
        } catch {
            guard self.sessionEpoch == epoch else { return }
            api = nil
            authenticated = false
            failure = (HubFailureMap.isCancellation(error) || Task.isCancelled) ? nil : sessionFailure(error)
            phase = failure == nil ? .signedOut : .failed
        }
    }

    /// Asks the server whether the unified login center is enabled. A missing route stays off.
    public func refreshOidcStatus() async {
        do {
            oidcEnabled = try await makeClient(nil).oidcStatus().enabled
        } catch {
            oidcEnabled = false
        }
    }

    private func openSession(
        displayName: String,
        password: String,
        minimumPasswordLength: Int,
        authenticate: (any HubAPI, LoginRequest) async throws -> LoginResponse
    ) async {
        didAttemptRestore = true
        let epoch = beginSessionChange()
        phase = .loading
        failure = nil
        authenticated = false
        api = nil
        accountName = nil
        devices = []
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, password.count >= minimumPasswordLength else {
            phase = .failed
            failure = PresentedFailure(
                code: "INVALID_REQUEST",
                message: sessionInputMessage(displayName: trimmedName, password: password, minimumPasswordLength: minimumPasswordLength),
                status: nil
            )
            return
        }
        if let credentials { await credentials.store.activateEpoch(epoch) }
        guard isCurrent(epoch) else { settleCancellation(epoch); return }
        let request = LoginRequest(displayName: trimmedName, password: password)
        recordLoginFields(request)
        do {
            let anonymous = makeClient(nil)
            let loggedIn = try await authenticate(anonymous, request)
            try await adoptLogin(loggedIn, epoch: epoch)
        } catch {
            guard self.sessionEpoch == epoch else { return }
            api = nil
            authenticated = false
            failure = (HubFailureMap.isCancellation(error) || Task.isCancelled) ? nil : sessionFailure(error)
            phase = failure == nil ? .signedOut : .failed
        }
    }

    private func adoptLogin(_ loggedIn: LoginResponse, epoch: UInt64) async throws {
        try checkCurrent(epoch)
        let session = makeClient(loggedIn.token)
        let key = runtime.idempotencyKey()
        let deviceID = try await resolveThisDevice(sessionClient: session, epoch: epoch)
        try checkCurrent(epoch)
        let issued = try await session.issueAccessToken(
            IssueAccessTokenBody(deviceId: deviceID, label: "agent-hub-macos"),
            idempotencyKey: key
        )
        try checkCurrent(epoch)
        let pat = makeClient(issued.token)
        let profile = try await readProfile(pat, epoch: epoch)
        try checkCurrent(epoch)
        if let credentials {
            let key = try CredentialKey(serviceURL: credentials.serviceURL, accountID: profile.account.id.raw)
            pendingPersistence = PendingCredentialPersistence(key: key, credential: StoredCredential(token: issued.token), epoch: epoch)
            await savePendingCredential(epoch: epoch)
            try checkCurrent(epoch)
            credentials.preferences.didSignIn(key)
        }
        try checkCurrent(epoch)
        if let name = profile.account.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            displayName = name
        }
        publish(profile, client: pat)
    }

    /// Reuses the verified PAT. Never logs in, issues a token, or registers a device.
    public func retryCredentialSave() async {
        guard canRetryCredentialSave, let intent = pendingPersistence, let api else { return }
        let epoch = sessionEpoch
        isSavingCredential = true
        defer { if sessionEpoch == epoch { isSavingCredential = false } }
        do {
            let profile = try await api.me()
            try checkCurrent(epoch)
            guard profile.account.id.raw == intent.key.accountID else {
                credentials?.preferences.disableAutomaticRestore(intent.key)
                _ = beginSessionChange()
                failure = PresentedFailure(code: "ACCOUNT_MISMATCH", message: "账户已经变化，请显式登录。", status: nil)
                phase = .failed
                return
            }
            await savePendingCredential(epoch: epoch)
        } catch {
            guard isCurrent(epoch) else { return }
            if HubFailureMap.isCancellation(error) { return }
            let presented = sessionFailure(error)
            if presented.status == 401 {
                credentials?.preferences.disableAutomaticRestore(intent.key)
                _ = beginSessionChange()
                phase = .failed
            }
            failure = presented
        }
    }

    private func savePendingCredential(epoch: UInt64) async {
        guard let credentials, var intent = pendingPersistence, intent.epoch == epoch, isCurrent(epoch) else { return }
        do {
            if intent.expectedVersion == nil {
                let existing = try await credentials.store.read(intent.key)
                try checkCurrent(epoch)
                intent.expectedVersion = existing.map { .equals($0.credentialVersion) } ?? .absent
                pendingPersistence = intent
                currentCredential = (intent.key, intent.expectedVersion!)
            }
            let result = try await credentials.store.save(intent.credential, for: intent.key, epoch: epoch,
                expectedVersion: intent.expectedVersion!)
            try checkCurrent(epoch)
            guard result == .applied else {
                pendingPersistence = nil
                persistence = .notPersisted
                failure = PresentedFailure(code: "CREDENTIAL_SUPERSEDED", message: "钥匙串凭据已被更新，已停止保存。请显式登录以确认账户。", status: nil)
                return
            }
            currentCredential = (intent.key, .equals(intent.credential.credentialVersion))
            persistence = .persisted
            pendingPersistence = nil
            credentialFailureDetail = nil
            failure = nil
        } catch {
            guard isCurrent(epoch) else { return }
            persistence = .notPersisted
            credentialFailureDetail = Self.credentialDetail(error)
            let recovery = credentialFailureDetail?.recoveryMessage ?? "请检查钥匙串访问权限后点击重试保存。"
            failure = PresentedFailure(code: "CREDENTIAL_NOT_SAVED", message: "本次登录可用，尚未保存登录状态。" + recovery, status: nil)
        }
    }

    private static func credentialDetail(_ error: Error) -> CredentialFailureDetail? {
        if case let CredentialStoreError.system(detail) = error { return detail }
        return nil
    }

    /// Invalidates in-flight session publication; credential lifecycle belongs to the session coordinator.
    public func cancelReads() {
        installationAccess.invalidate()
        installationAccess = LocalInstallationAccess()
        sessionEpoch += 1
        pendingPersistence = nil
        isSavingCredential = false
        profileRead.cancel()
        if isBusy { phase = .signedOut }
        if let credentials {
            let epoch = sessionEpoch
            Task { await credentials.store.activateEpoch(epoch) }
        }
    }

    /// Local sign-out. This does not revoke the PAT on the server.
    public func logout() async {
        let old = currentCredential
        let selected = credentials.flatMap { config in
            config.preferences.lastAccountID(service: config.service).flatMap {
                try? CredentialKey(serviceURL: config.serviceURL, accountID: $0)
            }
        }
        let epoch = beginSessionChange()
        didAttemptRestore = true
        guard let credentials, let key = old?.key ?? selected else { return }
        credentials.preferences.disableAutomaticRestore(key)
        await credentials.store.activateEpoch(epoch)
        guard isCurrent(epoch) else { settleCancellation(epoch); return }
        do {
            let expected: ExpectedCredentialVersion
            if let old { expected = old.version }
            else {
                let stored = try await credentials.store.read(key)
                try checkCurrent(epoch)
                expected = stored.map { .equals($0.credentialVersion) } ?? .absent
            }
            let result = try await credentials.store.remove(key, epoch: epoch, expectedVersion: expected)
            try checkCurrent(epoch)
            if result == .superseded { cleanupFailed(); return }
        } catch {
            guard isCurrent(epoch) else { settleCancellation(epoch); return }
            credentialFailureDetail = Self.credentialDetail(error)
            cleanupFailed()
        }
    }

    private func beginSessionChange() -> UInt64 {
        cancelReads()
        onSessionChange?()
        api = nil; authenticated = false; accountName = nil; accountID = nil
        devices = []; thisDeviceID = nil; failure = nil; currentCredential = nil
        persistence = .memoryOnly
        credentialFailureDetail = nil
        phase = .signedOut
        return sessionEpoch
    }

    private func isCurrent(_ epoch: UInt64) -> Bool { sessionEpoch == epoch && !Task.isCancelled }
    private func checkCurrent(_ epoch: UInt64) throws {
        guard isCurrent(epoch) else { throw CancellationError() }
    }
    private func settleCancellation(_ epoch: UInt64) {
        guard sessionEpoch == epoch else { return }
        pendingPersistence = nil
        isSavingCredential = false
        phase = .signedOut; failure = nil
    }
    /// Reuses the device id stored for this Mac. Creates one server device when the record is missing.
    private func resolveThisDevice(sessionClient: any HubAPI, epoch: UInt64) async throws -> String? {
        guard let installationRepository, let credentials else { return nil }
        let access = installationAccess
        let profile = try await readProfile(sessionClient, epoch: epoch)
        try checkCurrent(epoch)
        let accountID = profile.account.id.raw
        let serviceURL = credentials.serviceURL.absoluteString
        let existing = try await installationRepository.deviceID(serviceURL: serviceURL, accountID: accountID, access: access)
        try checkCurrent(epoch)
        if let existing, profile.devices.contains(where: { $0.id.raw == existing }) {
            thisDeviceID = existing
            return existing
        }
        let created = try await sessionClient.createDevice(
            CreateDeviceRequest(name: Self.machineDeviceName()),
            idempotencyKey: runtime.idempotencyKey()
        )
        try checkCurrent(epoch)
        try await installationRepository.record(serviceURL: serviceURL, accountID: accountID, deviceID: created.id.raw, access: access)
        try checkCurrent(epoch)
        thisDeviceID = created.id.raw
        return created.id.raw
    }

    public func revokeThisDeviceCredential() async {
        guard phase == .ready, let deviceID = thisDeviceID, let api else { return }
        do {
            _ = try await api.revokeDeviceCredential(deviceId: deviceID)
            await logout()
        } catch {
            guard !HubFailureMap.isCancellation(error), !Task.isCancelled else { return }
            failure = sessionFailure(error)
        }
    }

    private static func machineDeviceName() -> String {
        let host = ProcessInfo.processInfo.hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = host.isEmpty ? "Mac" : host
        return String(name.prefix(200))
    }

    private func publish(_ profile: Me, client: any HubAPI) {
        api = client; accountID = profile.account.id.raw
        accountName = profile.account.displayName; devices = profile.devices
        authenticated = true; phase = .ready
    }
    private func readProfile(_ client: any HubAPI, epoch: UInt64) async throws -> Me {
        let read = profileRead.start { try await client.me() }
        defer { profileRead.finish(read.id) }
        return try await read.value { [weak self] in
            guard let self, self.sessionEpoch == epoch, self.profileRead.isCurrent(read.id) else { return }
            self.cancelReads()
        }
    }
    private func fail(code: String, message: String) {
        failure = PresentedFailure(code: code, message: message, status: nil)
        phase = .failed
    }
    private func cleanupFailed() {
        persistence = .cleanupIncomplete
        failure = PresentedFailure(code: "CREDENTIAL_CLEANUP_INCOMPLETE", message: "已本地退出，但钥匙串清理未完成。残留凭据不会自动恢复；这不是远端吊销。", status: nil)
    }
    private func sessionFailure(_ error: Error) -> PresentedFailure {
        if let error = error as? CredentialStoreError {
            credentialFailureDetail = Self.credentialDetail(error)
            switch error {
            case let .system(detail):
                return PresentedFailure(code: "KEYCHAIN_" + detail.category.rawValue.uppercased(), message: detail.recoveryMessage.replacingOccurrences(of: "重试保存", with: "重试恢复"), status: nil)
            case .locked: return PresentedFailure(code: "KEYCHAIN_LOCKED", message: "钥匙串暂不可用。解锁后重试恢复。", status: nil)
            case .denied: return PresentedFailure(code: "KEYCHAIN_DENIED", message: "钥匙串访问被拒绝。允许访问后重试恢复。", status: nil)
            default: return PresentedFailure(code: "KEYCHAIN_UNAVAILABLE", message: "无法读取已保存的凭据。可重试或显式登录。", status: nil)
            }
        }
        // Do not surface arbitrary server/transport descriptions that may echo a secret.
        let mapped = HubFailureMap.present(error)
        if mapped.status == 409 {
            return PresentedFailure(code: mapped.code, message: "这个显示名已经注册。", status: 409)
        }
        return PresentedFailure(code: mapped.code, message: mapped.status == 401 ? "凭据已失效，请重新登录。" : "无法验证会话，请检查服务连接后重试。", status: mapped.status)
    }

    func registerCreatedDevice(_ device: Device) {
        devices.removeAll { $0.id == device.id }
        devices.append(device)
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

    public static func idempotencyKey() -> String {
        RuntimeDependencies.live.idempotencyKey()
    }
}

public enum BrowserPhase: Equatable, Sendable {
    case idle
    case loading
    case empty
    case ready
    case failed
}

@MainActor
@Observable
public final class AssetBrowserModel {
    public var kind: AssetKind = .prompt { didSet { if oldValue != kind { cancelReads(); nextCursor = nil } } }
    public var query = "" { didSet { if oldValue != query { cancelReads(); nextCursor = nil } } }
    public var selectedID: String?
    public private(set) var assets: [Asset] = []
    public private(set) var nextCursor: String?
    public private(set) var phase: BrowserPhase = .idle
    public private(set) var failure: PresentedFailure?
    public private(set) var lastQuery: AssetListQuery?

    public private(set) var updatingFavoriteIDs: Set<String> = []

    /// Patch only the favorite field; preserve unsaved editor drafts and other metadata.
    @discardableResult
    public func setFavorite(assetID: String, favorite: Bool) async -> Bool {
        guard let api = session.api, !updatingFavoriteIDs.contains(assetID) else { return false }
        updatingFavoriteIDs.insert(assetID)
        defer { updatingFavoriteIDs.remove(assetID) }
        do {
            let updated = try await api.updateAsset(
                id: assetID, request: UpdateAssetRequest(favorite: favorite),
                idempotencyKey: session.runtime.idempotencyKey()
            )
            cancelReads()
            if let index = assets.firstIndex(where: { $0.id.raw == assetID }) {
                assets[index] = updated
            }
            failure = nil
            return true
        } catch {
            failure = HubFailureMap.present(error)
            return false
        }
    }

    private let session: SessionModel
    private let activity: ActivityModel?
    private var requestID = 0
    private let reads = ReadTaskSlot()
    private var pageIdentity: (kind: AssetKind, query: String)?

    public init(session: SessionModel, activity: ActivityModel? = nil) {
        self.session = session
        self.activity = activity
    }

    /// Non-empty 200 only. An empty page and any error, including 401, are not success.
    public var presentsSuccess: Bool {
        phase == .ready && !assets.isEmpty && failure == nil
    }

    public func load() async {
        await fetch(cursor: nil, appending: false, preservingOnFailure: false)
    }

    /// Unlike `load()`, a failed refresh keeps the last non-empty page visible.
    public func refresh() async {
        await fetch(cursor: nil, appending: false, preservingOnFailure: !assets.isEmpty)
    }

    public func loadMore() async {
        guard let nextCursor, pageIdentity?.kind == kind,
              pageIdentity?.query == query.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        await fetch(cursor: nextCursor, appending: true, preservingOnFailure: false)
    }

    public func cancelReads() {
        requestID += 1
        reads.cancel()
        if phase == .loading { phase = assets.isEmpty ? .idle : .ready }
    }

    private func fetch(cursor: String?, appending: Bool, preservingOnFailure: Bool) async {
        reads.cancel()
        requestID += 1
        let request = requestID
        let requestedKind = kind
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !appending, !preservingOnFailure {
            phase = .loading
            assets = []
            nextCursor = nil
        } else if !appending {
            phase = .loading
        }
        failure = nil
        guard let api = session.api else {
            if !preservingOnFailure, !appending { assets = [] }
            phase = preservingOnFailure && !assets.isEmpty ? .ready : .failed
            let presented = PresentedFailure(code: "MISSING_CREDENTIAL", message: "未登录。", status: nil)
            failure = presented
            activity?.record(action: "asset.list", summary: "资产列表读取失败。", outcome: .failed, failure: presented)
            return
        }
        let listQuery = AssetListQuery(
            kind: requestedKind.rawValue,
            q: trimmed.isEmpty ? nil : trimmed,
            cursor: cursor
        )
        lastQuery = listQuery
        let read = reads.start { try await api.listAssets(listQuery) }
        defer {
            reads.finish(read.id)
            if requestID == request, phase == .loading { phase = assets.isEmpty ? .idle : .ready }
        }
        do {
            let page = try await read.value { [weak self] in
                guard let self, self.requestID == request, self.reads.isCurrent(read.id) else { return }
                self.cancelReads()
            }
            guard requestID == request, kind == requestedKind,
                  reads.isCurrent(read.id),
                  query.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed
            else { return }
            if appending {
                assets.append(contentsOf: page.items)
            } else {
                assets = page.items
            }
            nextCursor = page.nextCursor?.raw
            pageIdentity = (requestedKind, trimmed)
            phase = assets.isEmpty ? .empty : .ready
            if let selectedID, !assets.contains(where: { $0.id.raw == selectedID }) {
                self.selectedID = nil
            }
            activity?.record(
                action: "asset.list",
                summary: "已读取 \(page.items.count) 个资产。",
                outcome: .succeeded
            )
        } catch {
            guard requestID == request, kind == requestedKind,
                  query.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed
            else { return }
            if HubFailureMap.isCancellation(error) {
                phase = assets.isEmpty ? .idle : .ready
                return
            }
            if !appending, !preservingOnFailure {
                assets = []
            }
            if !appending, !preservingOnFailure { nextCursor = nil }
            phase = preservingOnFailure && !assets.isEmpty ? .ready : .failed
            let presented = HubFailureMap.present(error)
            failure = presented
            activity?.record(
                action: "asset.list",
                summary: preservingOnFailure ? "刷新失败，保留旧列表。" : "资产列表读取失败。",
                outcome: .failed,
                failure: presented
            )
        }
    }
}

public struct PromptCreateOutcome: Sendable {
    public var assetID: String?
    public var revision: Revision?
    public var failure: PresentedFailure?

    public init(assetID: String?, revision: Revision?, failure: PresentedFailure?) {
        self.assetID = assetID
        self.revision = revision
        self.failure = failure
    }
}

@MainActor
@Observable
public final class PromptDraftModel {
    public var title = ""
    public var slug = ""
    public var slugTouched = false
    public var summary = ""
    public var body = "Review {{topic}}"
    public var variables: [VariableDraft] = [
        VariableDraft(name: "topic", value: "", required: true, detail: nil),
    ]
    public private(set) var assetID: String?
    public private(set) var revisionSaved = false
    public private(set) var failure: PresentedFailure?
    public private(set) var copyText: String?
    public private(set) var copyCount = 0
    public private(set) var copyBlocked: [String] = []

    private let session: SessionModel
    private let activity: ActivityModel?

    public init(session: SessionModel, activity: ActivityModel? = nil) {
        self.session = session
        self.activity = activity
    }

    /// True only after the server returns a revision. Asset-only create is not a saved prompt body.
    public var presentsSuccess: Bool { revisionSaved && failure == nil }

    public func applyTitle(_ title: String) {
        self.title = title
        if !slugTouched {
            slug = PromptText.slugify(title)
        }
    }

    public func syncVariablesFromBody() {
        let found = PromptText.names(in: body)
        var next: [VariableDraft] = []
        for name in found {
            if let existing = variables.first(where: { $0.name == name }) {
                next.append(existing)
            } else {
                next.append(VariableDraft(name: name, value: "", required: true, detail: nil))
            }
        }
        variables = next
    }

    public func updateValue(name: String, value: String) {
        guard let index = variables.firstIndex(where: { $0.name == name }) else { return }
        variables[index].value = value
    }

    public func render() -> PromptRenderResult {
        PromptText.render(body: body, variables: variables)
    }

    public func requestCopy() {
        let rendered = render()
        copyBlocked = rendered.missingRequired
        guard rendered.missingRequired.isEmpty else {
            copyText = nil
            failure = PresentedFailure(
                code: "INVALID_REQUEST",
                message: "还有必填变量未填写：\(rendered.missingRequired.joined(separator: ", "))",
                status: nil
            )
            return
        }
        copyText = rendered.text
        copyCount += 1
        failure = nil
    }

    public func create() async -> PromptCreateOutcome {
        revisionSaved = false
        assetID = nil
        failure = nil
        syncVariablesFromBody()
        guard let api = session.api else {
            let failure = PresentedFailure(code: "MISSING_CREDENTIAL", message: "未登录。", status: nil)
            self.failure = failure
            return PromptCreateOutcome(assetID: nil, revision: nil, failure: failure)
        }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSlug = slug.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedTitle.isEmpty || trimmedBody.isEmpty || !PromptText.isSlug(trimmedSlug) {
            let failure = PresentedFailure(
                code: "INVALID_REQUEST",
                message: "需要标题、合法 slug（小写字母、数字和短横线）和非空正文。",
                status: nil
            )
            self.failure = failure
            return PromptCreateOutcome(assetID: nil, revision: nil, failure: failure)
        }
        if variables.contains(where: { !PromptText.isVariableName($0.name) }) {
            let failure = PresentedFailure(code: "INVALID_REQUEST", message: "变量名不合法。", status: nil)
            self.failure = failure
            return PromptCreateOutcome(assetID: nil, revision: nil, failure: failure)
        }
        let description = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let asset = try await api.createAsset(
                CreateAssetRequest(
                    kind: AssetKind.prompt.rawValue,
                    slug: trimmedSlug,
                    title: trimmedTitle,
                    description: description.isEmpty ? nil : description,
                    tags: ["prompt"],
                    favorite: false,
                    source: nil
                ),
                idempotencyKey: session.runtime.idempotencyKey()
            )
            assetID = asset.id.raw
            let content = Self.promptContent(
                description: description.isEmpty ? nil : description,
                body: trimmedBody,
                variables: variables
            )
            let revision = try await api.createRevision(
                assetId: asset.id.raw,
                request: CreateRevisionRequest(
                    baseRevisionId: asset.headRevisionId?.raw,
                    content: content
                ),
                idempotencyKey: session.runtime.idempotencyKey()
            )
            revisionSaved = true
            activity?.record(
                action: "prompt.create",
                summary: "Prompt 资产与 Revision 已保存。",
                resourceID: revision.id.raw,
                outcome: .succeeded
            )
            return PromptCreateOutcome(assetID: asset.id.raw, revision: revision, failure: nil)
        } catch {
            let presented = HubFailureMap.present(error)
            failure = presented
            revisionSaved = false
            activity?.record(
                action: "prompt.create",
                summary: "Prompt 保存未确认；资产可能已创建，正文未标记为已保存。",
                resourceID: assetID,
                outcome: .failed,
                failure: presented
            )
            return PromptCreateOutcome(assetID: assetID, revision: nil, failure: presented)
        }
    }

    static func promptContent(description: String?, body: String, variables: [VariableDraft]) -> JSONValue {
        let variableValues = variables.map { variable -> JSONValue in
            .object([
                "name": .string(variable.name),
                "description": variable.detail.map(JSONValue.string) ?? .null,
                "required": .bool(variable.required),
            ])
        }
        return .object([
            "kind": .string("prompt"),
            "description": description.map(JSONValue.string) ?? .null,
            "body": .string(body),
            "variables": .array(variableValues),
        ])
    }

    static func digest(of content: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(content)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

@MainActor
@Observable
public final class RevisionListModel {
    public private(set) var opened = false
    public private(set) var assetID: String?
    public private(set) var revisions: [Revision] = []
    public private(set) var nextCursor: String?
    public private(set) var phase: BrowserPhase = .idle
    public private(set) var failure: PresentedFailure?
    public private(set) var lastQuery: PageQuery?

    private let session: SessionModel?
    private let activity: ActivityModel?
    private var requestID = 0
    private let reads = ReadTaskSlot()

    public var presentsSuccess: Bool {
        phase == .ready && !visible.isEmpty && failure == nil
    }

    public init(session: SessionModel? = nil, activity: ActivityModel? = nil) {
        self.session = session
        self.activity = activity
    }

    public var visible: [Revision] {
        guard let assetID else { return revisions }
        return revisions.filter { $0.assetId.raw == assetID }
    }

    /// Selection invalidates older responses. Call `load()` or `refresh()` to fetch server history.
    public func open(assetID: String?) {
        let normalized = assetID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let selected = normalized?.isEmpty == true ? nil : normalized
        if self.assetID != selected {
            cancelReads()
            self.assetID = selected
            nextCursor = nil
            failure = nil
            phase = visible.isEmpty ? .idle : .ready
        }
        opened = true
    }

    public func select(assetID: String?) async {
        open(assetID: assetID)
        await load()
    }

    public func load() async {
        await fetch(cursor: nil, appending: false, preservingOnFailure: false)
    }

    public func refresh() async {
        await fetch(cursor: nil, appending: false, preservingOnFailure: !visible.isEmpty)
    }

    public func loadMore() async {
        guard let nextCursor else { return }
        await fetch(cursor: nextCursor, appending: true, preservingOnFailure: false)
    }

    /// A create response is only an immediate supplement; the next load replaces it with server history.
    public func record(_ revision: Revision) {
        if assetID == nil || assetID == revision.assetId.raw {
            cancelReads()
        }
        revisions.removeAll { $0.id.raw == revision.id.raw }
        revisions.append(revision)
        if assetID == nil {
            assetID = revision.assetId.raw
        }
        if opened, assetID == revision.assetId.raw {
            phase = .ready
            failure = nil
        }
    }

    private func fetch(cursor: String?, appending: Bool, preservingOnFailure: Bool) async {
        reads.cancel()
        requestID += 1
        let request = requestID
        guard let assetID, !assetID.isEmpty else {
            phase = .failed
            failure = PresentedFailure(code: "INVALID_REQUEST", message: "先选择一个资产。", status: nil)
            return
        }
        guard let api = session?.api else {
            if !preservingOnFailure { removeRevisions(for: assetID) }
            phase = preservingOnFailure && !visible.isEmpty ? .ready : .failed
            failure = PresentedFailure(code: "MISSING_CREDENTIAL", message: "未登录。", status: nil)
            return
        }
        if !appending, !preservingOnFailure {
            removeRevisions(for: assetID)
            nextCursor = nil
        }
        phase = .loading
        failure = nil
        let pageQuery = PageQuery(cursor: cursor)
        lastQuery = pageQuery
        let read = reads.start { try await api.listRevisions(assetId: assetID, query: pageQuery) }
        defer {
            reads.finish(read.id)
            if requestID == request, phase == .loading { phase = visible.isEmpty ? .idle : .ready }
        }
        do {
            let page = try await read.value { [weak self] in
                guard let self, self.requestID == request, self.reads.isCurrent(read.id) else { return }
                self.cancelReads()
            }
            guard requestID == request, self.assetID == assetID else { return }
            if !appending { removeRevisions(for: assetID) }
            revisions.append(contentsOf: page.items)
            nextCursor = page.nextCursor?.raw
            phase = visible.isEmpty ? .empty : .ready
            activity?.record(
                action: "revision.list",
                summary: "已读取 \(page.items.count) 个服务端 Revision。",
                resourceID: assetID,
                outcome: .succeeded
            )
        } catch {
            guard requestID == request, self.assetID == assetID else { return }
            if HubFailureMap.isCancellation(error) {
                phase = visible.isEmpty ? .idle : .ready
                return
            }
            phase = preservingOnFailure && !visible.isEmpty ? .ready : .failed
            let presented = HubFailureMap.present(error)
            failure = presented
            activity?.record(
                action: "revision.list",
                summary: preservingOnFailure ? "刷新失败，保留旧版本历史。" : "版本历史读取失败。",
                resourceID: assetID,
                outcome: .failed,
                failure: presented
            )
        }
    }

    private func removeRevisions(for assetID: String) {
        revisions.removeAll { $0.assetId.raw == assetID }
    }

    public func cancelReads() {
        requestID += 1
        reads.cancel()
        if phase == .loading { phase = visible.isEmpty ? .idle : .ready }
    }
}

public enum BindingRevisionMode: String, CaseIterable, Equatable, Sendable {
    case pinned
    case followLatest
}

@MainActor
@Observable
public final class BindingModel {
    public var scope = "project"
    public var projectID = ""
    public var product = "claude"
    public var nativeEntry = "prompt-copy"
    public var revisionMode: BindingRevisionMode = .pinned
    /// Optional explicit revision. In Pinned mode, an omitted value resolves to the asset's current Head.
    public var pinnedRevisionID: String?
    public private(set) var accepted = false
    public private(set) var bindingID: String?
    public private(set) var currentBinding: Binding?
    public private(set) var failure: PresentedFailure?
    public private(set) var attempted = false
    public private(set) var subscriptionID: String?
    public private(set) var subscriptionStatus = ""

    /// A binding record, subscription or deployment plan is not an install.
    public var installed: Bool { false }
    public var generation: String? { currentBinding?.generation.raw }

    private let session: SessionModel
    private let activity: ActivityModel?
    private let checkouts: LocalCheckoutStore
    /// Confirmed generation of this binding's subscription. Nil until the first PUT succeeds, so that PUT uses "0".
    private var subscriptionGeneration: String?
    private var pendingCreateBody: BindingCreateRequest?
    private var pendingCreateKey: String?
    private var pendingCreateSignature: CreateIntent?
    private var confirmedCreateSignature: CreateIntent?
    private var subscriptionUncertain = false

    /// Only user-controlled choices identify an intent. Observing a newer Head must not
    /// replace a saved request body/key or turn a subscription retry into another POST.
    private struct CreateIntent: Equatable {
        let assetID: String?
        let scope: String
        let projectID: String
        let product: String
        let nativeEntry: String
        let revisionMode: BindingRevisionMode
        let pinnedRevisionID: String?
    }

    private func createSignature(assetID: String?, nativeEntry: String? = nil) -> CreateIntent {
        CreateIntent(assetID: assetID, scope: scope,
            projectID: projectID.trimmingCharacters(in: .whitespacesAndNewlines),
            product: product, nativeEntry: nativeEntry ?? self.nativeEntry,
            revisionMode: revisionMode, pinnedRevisionID: pinnedRevisionID)
    }
    private var requestID = 0
    private let reads = ReadTaskSlot()
    public private(set) var pendingMutations = 0
    public private(set) var confirmedBindings: [String: Binding] = [:]

    public init(session: SessionModel, activity: ActivityModel? = nil, checkouts: LocalCheckoutStore? = nil) {
        self.session = session
        self.activity = activity
        self.checkouts = checkouts ?? .applicationSupport()
    }

    public func canRetrySubscription(for asset: Asset) -> Bool {
        guard accepted, currentBinding?.assetId.raw == asset.id.raw, subscriptionID == nil,
              case let .known(kind) = asset.kind,
              let entry = Self.installEntry(kind: kind, product: product) else { return false }
        return confirmedCreateSignature == createSignature(assetID: asset.id.raw, nativeEntry: entry)
    }

    public var statusTitle: String { "未安装" }

    public func submit(assetID: String?) async {
        await submit(assetID: assetID, headRevisionID: nil)
    }

    /// nativeEntry the current asset kind can use on the selected product. Prompt has none.
    public static func installEntry(kind: AssetKind, product: String) -> String? {
        switch kind {
        case .skill:
            return "skill"
        case .command where product == "claude" || product == "grok":
            return "command"
        case .rule where product == "claude":
            return "paths"
        case .command, .rule, .prompt:
            return nil
        }
    }

    /// Creates the binding with a derived nativeEntry, then subscribes this Mac. Neither step installs files.
    public func submitAndSubscribe(asset: Asset) async {
        guard case let .known(kind) = asset.kind, let entry = Self.installEntry(kind: kind, product: product) else {
            fail(
                PresentedFailure(code: "INVALID_REQUEST", message: "这个类型还不能安装到所选 Agent。Prompt 只复制正文。", status: nil),
                action: "binding.create"
            )
            attempted = true
            accepted = false
            return
        }
        if scope == "project", projectID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fail(PresentedFailure(code: "INVALID_REQUEST", message: "先选择一个项目。", status: nil), action: "binding.create")
            attempted = true
            accepted = false
            return
        }
        nativeEntry = entry
        if canRetrySubscription(for: asset) {
            await subscribeThisDevice()
            return
        }
        await submit(assetID: asset.id.raw, headRevisionID: asset.headRevisionId?.raw)
        if accepted {
            await subscribeThisDevice()
        }
    }

    /// Creates only a binding. Pinned defaults to `headRevisionID`, then to a real `GET asset` Head lookup.
    public func submit(assetID: String?, headRevisionID: String?) async {
        guard pendingMutations == 0 else { return }
        let epoch = session.sessionEpoch
        let signature = createSignature(assetID: assetID)
        if pendingCreateSignature != signature {
            pendingCreateBody = nil; pendingCreateKey = nil; pendingCreateSignature = signature
        }
        cancelReads()
        pendingMutations += 1
        defer { pendingMutations -= 1 }
        attempted = true
        accepted = false
        bindingID = nil
        currentBinding = nil
        subscriptionID = nil
        subscriptionStatus = ""
        subscriptionGeneration = nil
        failure = nil
        guard let api = session.api else {
            fail(PresentedFailure(code: "MISSING_CREDENTIAL", message: "未登录。", status: nil), action: "binding.create")
            return
        }
        guard let assetID, !assetID.isEmpty else {
            fail(PresentedFailure(code: "INVALID_REQUEST", message: "先选择一个资产。", status: nil), action: "binding.create")
            return
        }
        let requestedScope = scope
        let requestedProjectID = projectID.trimmingCharacters(in: .whitespacesAndNewlines)
        let requestedProduct = product
        let requestedEntry = nativeEntry
        do {
            let body: BindingCreateRequest
            if let pendingCreateBody { body = pendingCreateBody }
            else {
            let selector = try await resolveSelector(
                api: api,
                assetID: assetID,
                headRevisionID: headRevisionID,
                mode: revisionMode
            )
            guard session.sessionEpoch == epoch else { return }
            body = BindingCreateRequest(
                assetId: assetID,
                scope: requestedScope,
                projectId: requestedScope == "user" ? nil : (requestedProjectID.isEmpty ? nil : requestedProjectID),
                targets: [
                    BindingTargetBody(product: requestedProduct, surface: requestedScope, nativeEntry: requestedEntry),
                ],
                revisionSelector: selector,
                enabled: true,
                generation: "0",
                requiredSemantics: nil
            )
            pendingCreateBody = body
            pendingCreateKey = session.runtime.idempotencyKey()
            }
            let binding = try await api.createBinding(body, idempotencyKey: pendingCreateKey)
            guard session.sessionEpoch == epoch else { return }
            pendingCreateBody = nil; pendingCreateKey = nil; pendingCreateSignature = nil
            confirmedCreateSignature = signature
            subscriptionUncertain = false
            cancelReads()
            confirmedBindings[binding.id.raw] = binding
            accepted = true
            bindingID = binding.id.raw
            currentBinding = binding
            activity?.record(
                action: "binding.create",
                summary: "绑定已创建；未安装。",
                resourceID: binding.id.raw,
                outcome: .succeeded
            )
        } catch {
            guard session.sessionEpoch == epoch else { return }
            accepted = false
            fail(HubFailureMap.present(error), action: "binding.create", resourceID: assetID)
        }
    }

    /// Subscribes this Mac to the accepted binding. A subscription is not an installation.
    public func subscribeThisDevice() async {
        guard pendingMutations == 0 else { return }
        let epoch = session.sessionEpoch
        guard let api = session.api else {
            fail(PresentedFailure(code: "MISSING_CREDENTIAL", message: "未登录。", status: nil), action: "subscription.put")
            return
        }
        guard accepted, let bindingID, let binding = currentBinding else {
            fail(PresentedFailure(code: "INVALID_REQUEST", message: "尚未创建绑定。", status: nil), action: "subscription.put")
            return
        }
        guard let deviceID = session.thisDeviceID else {
            fail(PresentedFailure(code: "PRECONDITION_FAILED", message: "本机还没有设备记录。", status: nil), action: "subscription.put")
            return
        }
        let instanceID: String
        if case .known(.project) = binding.scope {
            guard let projectID = binding.projectId?.raw, !projectID.isEmpty else {
                fail(PresentedFailure(code: "INVALID_REQUEST", message: "先选择一个项目。", status: nil), action: "subscription.put")
                return
            }
            do {
                guard let checkout = try checkouts.checkout(projectID: projectID) else {
                    fail(
                        PresentedFailure(code: "PRECONDITION_FAILED", message: "先为这个项目选择本机目录。", status: nil),
                        action: "subscription.put"
                    )
                    return
                }
                instanceID = checkout.localInstanceID
            } catch {
                fail(
                    PresentedFailure(code: "PRECONDITION_FAILED", message: "这台 Mac 没有记下本机目录。", status: nil),
                    action: "subscription.put"
                )
                return
            }
        } else {
            instanceID = deviceID
        }
        pendingMutations += 1
        defer { pendingMutations -= 1 }
        failure = nil
        do {
            if subscriptionUncertain {
                let page = try await api.listBindings(BindingListQuery(assetId: binding.assetId.raw,
                    includeDeleted: true, deviceId: deviceID))
                guard session.sessionEpoch == epoch else { return }
                guard let actual = page.items.first(where: { $0.binding.id.raw == bindingID }) else {
                    throw HubClientError.invalidRequest("尚未读到这条绑定，请先刷新云端绑定列表。")
                }
                if let existing = actual.subscription {
                    guard existing.tombstonedAt == nil else { throw HubClientError.invalidRequest("此 Mac 订阅已终止，不能自动恢复。") }
                    subscriptionGeneration = existing.generation.raw
                    if existing.enabled, existing.localInstanceIds.map(\.raw) == [instanceID] {
                        subscriptionID = existing.id.raw; subscriptionUncertain = false
                        subscriptionStatus = "已订阅到此 Mac；这不是安装。"; return
                    }
                }
                subscriptionUncertain = false
            }
            let subscription = try await api.putSubscription(
                deviceId: deviceID,
                bindingId: bindingID,
                request: SubscriptionBody(
                    baseGeneration: subscriptionGeneration ?? "0",
                    localInstanceIds: [instanceID],
                    enabled: true,
                    tombstone: false
                ),
                idempotencyKey: session.runtime.idempotencyKey()
            )
            guard session.sessionEpoch == epoch else { return }
            subscriptionID = subscription.id.raw
            subscriptionGeneration = subscription.generation.raw
            subscriptionStatus = "已订阅到此 Mac；这不是安装。"
            activity?.record(
                action: "subscription.put",
                summary: subscriptionStatus,
                resourceID: subscription.id.raw,
                outcome: .succeeded
            )
        } catch {
            guard session.sessionEpoch == epoch else { return }
            subscriptionID = nil
            let presented = HubFailureMap.present(error)
            subscriptionUncertain = subscriptionUncertain || ["TRANSPORT", "CANCELLED", "DECODING"].contains(presented.code)
            subscriptionStatus = "绑定已创建，订阅未确认；重试仅处理此 Mac 订阅。"
            fail(presented, action: "subscription.put", resourceID: bindingID)
        }
    }

    @discardableResult
    public func refreshBinding(id: String? = nil) async -> Binding? {
        let epoch = session.sessionEpoch
        guard let api = session.api else {
            fail(PresentedFailure(code: "MISSING_CREDENTIAL", message: "未登录。", status: nil), action: "binding.load")
            return nil
        }
        let id = id ?? bindingID
        guard let id, !id.isEmpty else {
            fail(PresentedFailure(code: "INVALID_REQUEST", message: "先提供 Binding ID。", status: nil), action: "binding.load")
            return nil
        }
        cancelReads()
        let request = requestID
        let read = reads.start { try await api.binding(id: id) }
        defer { reads.finish(read.id) }
        failure = nil
        do {
            let binding = try await read.value { [weak self] in
                guard let self, self.requestID == request, self.reads.isCurrent(read.id) else { return }
                self.cancelReads()
            }
            guard requestID == request, session.sessionEpoch == epoch else { return nil }
            confirmedBindings[binding.id.raw] = binding
            currentBinding = binding
            bindingID = binding.id.raw
            accepted = binding.enabled
            activity?.record(action: "binding.load", summary: "绑定已读取；未安装。", resourceID: id, outcome: .succeeded)
            return binding
        } catch {
            guard requestID == request, session.sessionEpoch == epoch else { return nil }
            if HubFailureMap.isCancellation(error) { return nil }
            fail(HubFailureMap.present(error), action: "binding.load", resourceID: id)
            return nil
        }
    }

    @discardableResult
    public func setEnabled(_ enabled: Bool) async -> Binding? {
        await patch(action: "binding.update") { generation in
            PatchBindingRequest(baseGeneration: generation, enabled: enabled)
        }
    }

    @discardableResult
    public func updateRevisionSelector(
        _ mode: BindingRevisionMode,
        revisionID: String? = nil
    ) async -> Binding? {
        guard let binding = currentBinding, let api = session.api else {
            fail(saveBindingFailure(), action: "binding.update")
            return nil
        }
        do {
            let selector = try await resolveSelector(
                api: api,
                assetID: binding.assetId.raw,
                headRevisionID: revisionID,
                mode: mode
            )
            revisionMode = mode
            pinnedRevisionID = selector.revisionId
            return await patch(action: "binding.update", target: binding) { generation in
                PatchBindingRequest(baseGeneration: generation, revisionSelector: selector)
            }
        } catch {
            fail(HubFailureMap.present(error), action: "binding.update", resourceID: binding.id.raw)
            return nil
        }
    }

    /// DELETE returns the tombstoned Binding. It never claims to uninstall local files.
    @discardableResult
    public func remove() async -> Binding? {
        let epoch = session.sessionEpoch
        guard let api = session.api, let bindingID, let currentBinding else {
            fail(saveBindingFailure(), action: "binding.delete")
            return nil
        }
        cancelReads()
        pendingMutations += 1
        defer { pendingMutations -= 1 }
        failure = nil
        do {
            let latest = try await api.binding(id: bindingID)
            guard session.sessionEpoch == epoch else { return nil }
            guard latest.generation == currentBinding.generation else {
                throw HubClientError.invalidRequest("绑定已变化，请刷新后重新确认目标。")
            }
            let binding = try await api.deleteBinding(id: bindingID, baseGeneration: currentBinding.generation.raw)
            guard session.sessionEpoch == epoch else { return nil }
            cancelReads()
            confirmedBindings[binding.id.raw] = binding
            self.currentBinding = binding
            accepted = false
            activity?.record(
                action: "binding.delete",
                summary: "绑定已 tombstone；没有卸载本机文件。",
                resourceID: bindingID,
                outcome: .succeeded
            )
            return binding
        } catch {
            guard session.sessionEpoch == epoch else { return nil }
            fail(HubFailureMap.present(error), action: "binding.delete", resourceID: bindingID)
            return nil
        }
    }

    private func patch(
        action: String,
        target: Binding? = nil,
        body: (String) -> PatchBindingRequest
    ) async -> Binding? {
        let epoch = session.sessionEpoch
        guard let api = session.api, let binding = target ?? currentBinding else {
            fail(saveBindingFailure(), action: action)
            return nil
        }
        cancelReads()
        pendingMutations += 1
        defer { pendingMutations -= 1 }
        let generation = binding.generation.raw
        failure = nil
        do {
            let updated = try await api.patchBinding(
                id: binding.id.raw,
                request: body(generation),
                idempotencyKey: session.runtime.idempotencyKey()
            )
            guard session.sessionEpoch == epoch else { return nil }
            cancelReads()
            confirmedBindings[updated.id.raw] = updated
            currentBinding = updated
            bindingID = updated.id.raw
            activity?.record(action: action, summary: "绑定已更新；未安装。", resourceID: updated.id.raw, outcome: .succeeded)
            return updated
        } catch {
            guard session.sessionEpoch == epoch else { return nil }
            fail(HubFailureMap.present(error), action: action, resourceID: binding.id.raw)
            return nil
        }
    }

    private func resolveSelector(
        api: any HubAPI,
        assetID: String,
        headRevisionID: String?,
        mode: BindingRevisionMode
    ) async throws -> RevisionSelectorBody {
        switch mode {
        case .followLatest:
            return RevisionSelectorBody(kind: "followLatest", revisionId: nil)
        case .pinned:
            let explicit = pinnedRevisionID?.trimmingCharacters(in: .whitespacesAndNewlines)
            let supplied = headRevisionID?.trimmingCharacters(in: .whitespacesAndNewlines)
            var revisionID = explicit?.isEmpty == false ? explicit : supplied
            if revisionID?.isEmpty != false {
                revisionID = try await api.asset(id: assetID).headRevisionId?.raw
            }
            guard let revisionID, !revisionID.isEmpty else {
                throw HubClientError.invalidRequest("Pinned 绑定需要当前 Head 或显式 Revision ID。")
            }
            return RevisionSelectorBody(kind: "pinned", revisionId: revisionID)
        }
    }

    public func cancelReads() {
        requestID += 1
        reads.cancel()
    }

    private func saveBindingFailure() -> PresentedFailure {
        if session.api == nil {
            return PresentedFailure(code: "MISSING_CREDENTIAL", message: "未登录。", status: nil)
        }
        return PresentedFailure(code: "INVALID_REQUEST", message: "先读取或创建一个绑定。", status: nil)
    }

    private func fail(_ presented: PresentedFailure, action: String, resourceID: String? = nil) {
        failure = presented
        activity?.record(
            action: action,
            summary: "操作未确认；本机安装状态不变。",
            resourceID: resourceID,
            outcome: .failed,
            failure: presented
        )
    }
}

public enum DeployPhase: Equatable, Sendable {
    case idle
    case loading
    case refused
    case notExecuted
}

@MainActor
@Observable
public final class DeployModel {
    public private(set) var phase: DeployPhase = .idle
    public private(set) var serverCode: String?
    public private(set) var serverMessage = ""
    public private(set) var planAttempted = false
    public private(set) var beginAttempted = false
    /// Standing label for the open skill profiles. A refused request still uses `serverCode`.
    public let localGateTitle = "技能已开放"
    public let localGateMessage = "命令、提示词和规则仍关闭。调试沙盒里的写入不是本机 Agent 目录里的安装。"

    public private(set) var installed = false
    public private(set) var statusTitle = "未安装"
    public private(set) var sandboxPath = ""
    public private(set) var reviewedPlan: DeploymentPlan?

    private let session: SessionModel
    private let reads = ReadTaskSlot()

    public init(session: SessionModel) {
        self.session = session
    }

    public func attempt(asset: Asset? = nil) async {
        if let asset {
            await deployAsset(asset)
            return
        }
        phase = .loading
        serverCode = nil
        serverMessage = ""
        installed = false
        statusTitle = "未安装"
        planAttempted = false
        beginAttempted = false
        guard let api = session.api else {
            phase = .refused
            serverCode = "MISSING_CREDENTIAL"
            serverMessage = "未登录。"
            return
        }
        let deviceID = session.devices.first?.id.raw ?? "00000000-0000-0000-0000-000000000000"
        let digest = String(repeating: "0", count: 64)
        planAttempted = true
        do {
            let plan = try await api.createDeploymentPlan(
                CreateDeploymentPlanBody(
                    deviceId: deviceID,
                    localInstanceId: deviceID,
                    targetGroupId: "t09-ui-group",
                    logicalPath: LogicalPathBody(root: "agentsProjectSkills", relativePath: "ah-review"),
                    expectedExistingState: .absent(),
                    localMappingGeneration: "0",
                    rootIdentityDigest: digest,
                    discoveredReaders: []
                ),
                idempotencyKey: session.runtime.idempotencyKey()
            )
            beginAttempted = true
            do {
                let began = try await api.beginDeployment(
                    planId: plan.id.raw,
                    request: Self.beginBody(for: plan),
                    idempotencyKey: session.runtime.idempotencyKey()
                )
                phase = .notExecuted
                serverMessage = "begin 返回阶段 \(began.phase.raw)。本地部署执行未接通，不能当作已安装。"
            } catch {
                let presented = HubFailureMap.present(error)
                phase = .refused
                serverCode = presented.code
                serverMessage = presented.message
            }
        } catch {
            let presented = HubFailureMap.present(error)
            phase = .refused
            serverCode = presented.code
            serverMessage = presented.message
        }
    }

    /// Creates a plan and stops. Begin, download, and sandbox writes stay separate.
    public func previewPlan(asset: Asset?) async {
        phase = .loading
        serverCode = nil
        serverMessage = ""
        installed = false
        statusTitle = "未安装"
        planAttempted = false
        beginAttempted = false
        reviewedPlan = nil
        guard let api = session.api else {
            phase = .refused
            serverCode = "MISSING_CREDENTIAL"
            serverMessage = "未登录。"
            return
        }
        guard let deviceID = session.thisDeviceID ?? session.devices.first?.id.raw else {
            phase = .refused
            serverCode = "PRECONDITION_FAILED"
            serverMessage = "登录后没有设备。先重新登录再生成计划。"
            return
        }
        let body: CreateDeploymentPlanBody
        if let asset {
            guard case let .known(kind) = asset.kind else {
                phase = .refused
                serverCode = "UNSUPPORTED"
                serverMessage = "未知资产类型，没有安装文件。"
                return
            }
            guard let target = Self.debugTarget(kind: kind, slug: asset.slug) else {
                phase = .refused
                serverCode = "UNSUPPORTED"
                serverMessage = "Prompt 只复制正文，不会安装到客户端。"
                return
            }
            do {
                let sandbox = try Self.sandboxLayout()
                sandboxPath = sandbox.projectRoot.path
                body = CreateDeploymentPlanBody(
                    deviceId: deviceID,
                    localInstanceId: deviceID,
                    targetGroupId: "debug-\(asset.slug)",
                    logicalPath: LogicalPathBody(root: target.root, relativePath: target.relative),
                    expectedExistingState: .absent(),
                    localMappingGeneration: "0",
                    rootIdentityDigest: try RootIdentity.hex(layout: sandbox),
                    discoveredReaders: ["claude"]
                )
            } catch {
                phase = .refused
                serverCode = "INVALID_REQUEST"
                serverMessage = "调试沙盒目录无法准备。"
                return
            }
        } else {
            body = CreateDeploymentPlanBody(
                deviceId: deviceID,
                localInstanceId: deviceID,
                targetGroupId: "t09-ui-group",
                logicalPath: LogicalPathBody(root: "agentsProjectSkills", relativePath: "ah-review"),
                expectedExistingState: .absent(),
                localMappingGeneration: "0",
                rootIdentityDigest: String(repeating: "0", count: 64),
                discoveredReaders: []
            )
        }
        planAttempted = true
        do {
            reviewedPlan = try await api.createDeploymentPlan(body, idempotencyKey: session.runtime.idempotencyKey())
            phase = .notExecuted
            serverMessage = "计划已生成，尚未 Begin，也未安装。"
        } catch {
            let presented = HubFailureMap.present(error)
            phase = .refused
            serverCode = presented.code
            serverMessage = presented.message
        }
    }

    /// Begins only the plan from `previewPlan`. Success is not an installation.
    public func beginReviewedPlan() async {
        guard let plan = reviewedPlan else {
            phase = .refused
            serverCode = "INVALID_REQUEST"
            serverMessage = "先生成计划，再 Begin。"
            return
        }
        guard let api = session.api else {
            phase = .refused
            serverCode = "MISSING_CREDENTIAL"
            serverMessage = "未登录。"
            return
        }
        beginAttempted = true
        installed = false
        statusTitle = "未安装"
        do {
            let began = try await api.beginDeployment(
                planId: plan.id.raw,
                request: Self.beginBody(for: plan),
                idempotencyKey: session.runtime.idempotencyKey()
            )
            phase = .notExecuted
            serverMessage = "begin 返回阶段 \(began.phase.raw)。本地部署执行未接通，不能当作已安装。"
        } catch {
            let presented = HubFailureMap.present(error)
            phase = .refused
            serverCode = presented.code
            serverMessage = presented.message
        }
    }

    private func deployAsset(_ asset: Asset) async {
        phase = .loading
        serverCode = nil
        serverMessage = ""
        installed = false
        statusTitle = "未安装"
        sandboxPath = ""
        planAttempted = false
        beginAttempted = false
        guard let api = session.api as? LiveHubAPI else {
            phase = .refused
            serverCode = "MISSING_CREDENTIAL"
            serverMessage = "当前连接不能做本机调试部署。"
            return
        }
        guard let deviceID = session.devices.first?.id.raw else {
            phase = .refused
            serverCode = "PRECONDITION_FAILED"
            serverMessage = "登录后没有设备。先重新登录再部署。"
            return
        }
        guard case let .known(kind) = asset.kind else {
            phase = .refused
            serverCode = "UNSUPPORTED"
            serverMessage = "未知资产类型，没有安装文件。"
            return
        }
        guard let target = Self.debugTarget(kind: kind, slug: asset.slug) else {
            phase = .refused
            serverCode = "UNSUPPORTED"
            serverMessage = "Prompt 只复制正文，不会安装到客户端。"
            return
        }
        var activeReadID: Int?
        do {
            let binding = try await api.createBinding(
                BindingCreateRequest(
                    assetId: asset.id.raw,
                    scope: "user",
                    projectId: nil,
                    targets: [BindingTargetBody(product: "claude", surface: "user", nativeEntry: target.entry)],
                    revisionSelector: RevisionSelectorBody(kind: "followLatest", revisionId: nil),
                    enabled: true,
                    generation: "0",
                    requiredSemantics: nil
                ),
                idempotencyKey: session.runtime.idempotencyKey()
            )
            _ = try await api.putSubscription(
                deviceId: deviceID,
                bindingId: binding.id.raw,
                request: SubscriptionBody(
                    baseGeneration: "0",
                    localInstanceIds: [deviceID],
                    enabled: true,
                    tombstone: false
                ),
                idempotencyKey: session.runtime.idempotencyKey()
            )
            let compile = try await api.compileAsset(assetId: asset.id.raw, idempotencyKey: session.runtime.idempotencyKey())
            let runtime = session.runtime
            let polling = reads.start { try await JobPolling.waitForJob(api, id: compile.id.raw, runtime: runtime) }
            activeReadID = polling.id
            let finished: Job
            do {
                defer { reads.finish(polling.id) }
                finished = try await polling.value { [weak self] in
                    guard let self, self.reads.isCurrent(polling.id) else { return }
                    self.cancelReads()
                }
                guard reads.isCurrent(polling.id) else { throw CancellationError() }
                activeReadID = nil
            }
            guard case .known(.succeeded) = finished.status else {
                phase = .refused
                serverCode = "COMPILATION_FAILED"
                serverMessage = finished.lastError ?? "编译 Job 已失败。"
                return
            }
            planAttempted = true
            let sandbox = try Self.sandboxLayout()
            sandboxPath = sandbox.projectRoot.path
            let digest = try RootIdentity.hex(layout: sandbox)
            let plan = try await api.createDeploymentPlan(
                CreateDeploymentPlanBody(
                    deviceId: deviceID,
                    localInstanceId: deviceID,
                    targetGroupId: "debug-\(asset.slug)",
                    logicalPath: LogicalPathBody(root: target.root, relativePath: target.relative),
                    expectedExistingState: .absent(),
                    localMappingGeneration: "0",
                    rootIdentityDigest: digest,
                    discoveredReaders: ["claude"]
                ),
                idempotencyKey: session.runtime.idempotencyKey()
            )
            beginAttempted = true
            let began = try await api.beginDeployment(
                planId: plan.id.raw,
                request: Self.beginBody(for: plan),
                idempotencyKey: session.runtime.idempotencyKey()
            )
            let revisionID = plan.ownerSet.first?.resolvedRevisionId.raw ?? asset.headRevisionId?.raw
            let downloaded: Data
            if let revisionID {
                let download = reads.start {
                    let remote = try await api.artifactURL(revisionId: revisionID)
                    try Task.checkCancellation()
                    let result = try await NetworkSessionFactory.makeBoundedTransport(purpose: .artifact)
                        .read(URLRequest(url: remote), budget: .artifactEnvelope)
                    guard (200..<300).contains(result.response.statusCode) else {
                        throw HubClientError.transport("artifact download failed")
                    }
                    return result.data
                }
                activeReadID = download.id
                defer { reads.finish(download.id) }
                downloaded = try await download.value { [weak self] in
                    guard let self, self.reads.isCurrent(download.id) else { return }
                    self.cancelReads()
                }
                guard reads.isCurrent(download.id) else { throw CancellationError() }
                activeReadID = nil
            } else {
                downloaded = Data()
            }
            let payloads = plan.operations.map { operation in
                FixturePayload(operationId: operation.id.raw, files: Self.payloadFiles(downloaded, relativePath: operation.logicalPath.relativePath))
            }
            let stateDirectory = sandbox.projectRoot.appendingPathComponent("state", isDirectory: true)
            try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
            let state = LocalStateStore(directory: stateDirectory)
            if case .recoveryRequired(.missing) = try await state.readManifest() {
                try await state.writeManifest(InstallManifest(entries: []))
            }
            if case .recoveryRequired(.missing) = try await state.readJournal() {
                try await state.writeJournal(LocalJournal(records: []))
            }
            let core = DeploymentCore(stateDirectory: stateDirectory)
            let outcome = try await core.applyFixture(
                plan: plan,
                context: DeploymentContext(
                    layout: sandbox,
                    begin: .accepted(
                        attemptId: began.attemptId.raw,
                        startBefore: ISO8601DateFormatter().date(from: began.startBefore.raw) ?? session.runtime.now().addingTimeInterval(600)
                    ),
                    now: session.runtime.now()
                ),
                payloads: payloads
            )
            installed = !outcome.filesWritten.isEmpty
            statusTitle = installed ? "已写入调试目录" : "未安装"
            phase = installed ? .notExecuted : .refused
            serverCode = outcome.code
            serverMessage = "\(outcome.message) 调试目录：\(sandbox.projectRoot.path)。这不是已认证客户端里的安装。"
        } catch {
            if let activeReadID, !reads.isCurrent(activeReadID) { return }
            if let polling = error as? JobPollingError {
                phase = .refused
                switch polling {
                case let .attemptsExhausted(_, status):
                    serverCode = "JOB_POLLING_EXHAUSTED"
                    serverMessage = "已查询 12 次，编译仍未到终态（\(status)）；未继续部署。"
                case .responseMismatch:
                    serverCode = "DECODING"
                    serverMessage = "编译 Job 响应身份不匹配；未继续部署。"
                }
                return
            }
            if HubFailureMap.isCancellation(error) {
                phase = .notExecuted
                serverCode = "CANCELLED"
                serverMessage = "操作已取消；已提交的写入需另行确认，尚未确认安装。"
                return
            }
            let presented = HubFailureMap.present(error)
            phase = .refused
            serverCode = presented.code
            serverMessage = presented.message
            installed = false
            statusTitle = "未安装"
        }
    }

    public func cancelReads() {
        let wasReading = reads.isActive
        reads.cancel()
        if wasReading, phase == .loading {
            phase = .notExecuted
            serverCode = "CANCELLED"
            serverMessage = "读取已取消；已提交的写入需另行确认，尚未确认安装。"
        }
    }

    private static func debugTarget(kind: AssetKind, slug: String) -> (root: String, relative: String, entry: String)? {
        switch kind {
        case .skill:
            return ("agentsUserSkills", slug, "skill")
        case .command:
            return ("claudeUserCommands", "\(slug).md", "command")
        case .rule:
            return ("claudeUserRules", "\(slug).md", "paths")
        case .prompt:
            return nil
        }
    }

    private static func payloadFiles(_ data: Data, relativePath: String) -> [String: Data] {
        struct Envelope: Decodable {
            var layout: String
            var text: String?
            var files: [String: String]?
        }
        if let envelope = try? JSONDecoder().decode(Envelope.self, from: data) {
            if envelope.layout == "tree", let files = envelope.files {
                return files.mapValues { Data($0.utf8) }
            }
            if envelope.layout == "file", let text = envelope.text {
                return [relativePath: Data(text.utf8)]
            }
        }
        return [relativePath: data]
    }

    private static func sandboxLayout() throws -> DiscoveryLayout {
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AgentHub/debug-sandbox", isDirectory: true)
        let project = root.appendingPathComponent("project", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return DiscoveryLayout(projectRoot: project, homeRoot: home)
    }

    static func beginBody(for plan: DeploymentPlan) -> BeginDeploymentBody {
        func refs(_ items: [GenerationRef]) -> [GenerationRefBody] {
            items.map { GenerationRefBody(id: $0.id.raw, generation: $0.generation.raw) }
        }
        return BeginDeploymentBody(
            planDigest: plan.planDigest.raw,
            ownerSetDigest: plan.ownerSetDigest.raw,
            generations: GenerationSnapshotBody(
                bindings: refs(plan.generations.bindings),
                subscriptions: refs(plan.generations.subscriptions),
                deviceProjects: refs(plan.generations.deviceProjects),
                agentProfiles: refs(plan.generations.agentProfiles)
            ),
            localMappingGeneration: plan.localMappingGeneration.raw,
            rootIdentityDigest: plan.rootIdentityDigest.raw,
            ownershipBaseline: nil,
            transactionPreimage: nil
        )
    }
}

@MainActor
@Observable
public final class AppModel {
    public let plugins: PluginManagementModel
    public let externalInstallations: ExternalInstallationCoordinator
    public let session: SessionModel
    public private(set) var browser: AssetBrowserModel
    public private(set) var prompt: PromptDraftModel
    public private(set) var revisions: RevisionListModel
    public private(set) var binding: BindingModel
    public private(set) var installations: InstallationModel
    public private(set) var githubSync: GitHubSkillSyncModel
    public private(set) var skillCheckouts: LocalSkillCheckoutModel
    public private(set) var bindingManagement: BindingManagementModel
    public private(set) var deploy: DeployModel
    public private(set) var editor: AssetEditorModel
    public private(set) var promptUse: PromptUseModel
    public private(set) var projects: ProjectModel
    public private(set) var activity: ActivityModel
    /// Live activities owned by source-browser views, keyed by their operation identity.
    public internal(set) var externalSourceActivities: [String: BackgroundActivityItem] = [:]
    /// Shared automatic-check frequency settings for installations and external sources.
    public let checkSettings: BackgroundCheckSettings
    public var focus: HubFocusTarget?
    public private(set) var focusToken = 0
    private let githubTokenStore: any GitHubTokenStoring

    public init(runtime: RuntimeDependencies = .live, credentials: SessionCredentialConfiguration? = nil,
                installationStore: LocalInstallationStore? = nil,
                githubTokenStore: any GitHubTokenStoring = InMemoryGitHubTokenStore(),
                checkSettings: BackgroundCheckSettings = .standard,
                makeClient: @escaping @MainActor (String?) -> any HubAPI) {
        self.githubTokenStore = githubTokenStore
        self.checkSettings = checkSettings
        let session = SessionModel(runtime: runtime, credentials: credentials, installationStore: installationStore, makeClient: makeClient)
        self.session = session
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AgentHub")
        let registry = PluginRegistryStore(directory: support.appendingPathComponent("Plugins"))
        plugins = PluginManagementModel(services: .init(registry: registry, installer: PluginInstaller(registry: registry)))
        let managedDirectory = support.appendingPathComponent("managed-installations")
        let managedStore = ManagedInstallationStore(directory: managedDirectory)
        externalInstallations = ExternalInstallationCoordinator(
            services: .init(installer: .init(stateDirectory: managedDirectory), store: managedStore),
            metadataSync: .persistent(store: managedStore),
            checkouts: LocalExternalSkillCheckoutStore(home: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)),
            checkSettings: checkSettings)
        externalInstallations.metadataSync.contextProvider = { [weak session] in
            guard let session, session.authenticated, let api = session.api,
                  let account = session.accountID, let service = session.rememberedServiceURL else { return nil }
            let epoch = session.sessionEpoch
            return ExternalReferenceSyncContext(api: api, serviceURL: service, accountID: account,
                isCurrent: { [weak session] in session?.sessionEpoch == epoch && session?.api === api && session?.authenticated == true })
        }
        externalInstallations.mayManage = { [weak session] record in
            record.identity == .localOnly || (session?.authenticated == true &&
                record.identity.accountID == session?.accountID && record.identity.deviceID == session?.thisDeviceID &&
                record.identity.serviceURL == session?.rememberedServiceURL.map(LocalInstallationStore.normalizeServiceURL))
        }
        let activity = ActivityModel(session: session)
        self.activity = activity
        let sharedImporter = LiveSkillPackageImporter(tokenProvider: {
            await githubTokenStore.readToken()
        })
        browser = AssetBrowserModel(session: session, activity: activity)
        prompt = PromptDraftModel(session: session, activity: activity)
        revisions = RevisionListModel(session: session, activity: activity)
        binding = BindingModel(session: session, activity: activity)
        installations = InstallationModel(session: session, checks: checkSettings)
        githubSync = GitHubSkillSyncModel(session: session, activity: activity, importer: sharedImporter, tokenStore: githubTokenStore)
        skillCheckouts = LocalSkillCheckoutModel(session: session)
        bindingManagement = BindingManagementModel(session: session)
        deploy = DeployModel(session: session)
        let editor = AssetEditorModel(session: session, activity: activity, skillImporter: sharedImporter)
        self.editor = editor
        promptUse = PromptUseModel(editor: editor)
        projects = ProjectModel(session: session, activity: activity)
        wireAccountCallbacks()
        session.onSessionChange = { [weak self] in self?.invalidateAccountScope() }
    }

    /// Foreground sync. About every 5 seconds while the session is ready.
    /// A reset cursor reloads desired state for this Mac before the asset list.
    public func runForegroundSync() async {
        while !Task.isCancelled {
            if session.phase == .ready {
                await pollSyncOnce()
            }
            do {
                try await Task.sleep(nanoseconds: 5_000_000_000)
            } catch {
                return
            }
        }
    }

    func pollSyncOnce() async {
        guard let api = session.api, let accountID = session.accountID,
              let serviceURL = session.rememberedServiceURL else { return }
        let epoch = session.sessionEpoch
        let repository = session.installationRepository
        let access = session.installationAccess
        func isCurrent() -> Bool {
            !Task.isCancelled && session.sessionEpoch == epoch && session.accountID == accountID &&
                session.rememberedServiceURL == serviceURL && session.api === api && access.isActive
        }
        do {
            let since = try await repository?.syncCursor(serviceURL: serviceURL, accountID: accountID, access: access) ?? "0"
            guard isCurrent() else { return }
            let page = try await api.sync(since: since)
            guard isCurrent() else { return }
            if page.cursor.raw != since, let repository {
                try await repository.setSyncCursorIfChanged(page.cursor.raw, serviceURL: serviceURL,
                    accountID: accountID, access: access)
                guard isCurrent() else { return }
            }
            if page.resetRequired, let deviceID = session.thisDeviceID {
                _ = try await api.desiredState(deviceId: deviceID)
                guard isCurrent() else { return }
            }
            if page.resetRequired || !page.changes.isEmpty {
                await browser.load()
                guard isCurrent() else { return }
                await skillCheckouts.syncAll()
                guard isCurrent() else { return }
            }
        } catch {
            // Sync failure never clears the local inventory or advances an unconfirmed cursor.
            return
        }
    }

    /// GUI admission happens before this boundary. New observable model identities
    /// isolate late confirmed mutation results as well as canceled reads. RR12's
    /// draft coordinator resolves model.editor dynamically and checks its UUID.
    private func invalidateAccountScope() {
        let kind = browser.kind
        browser.cancelReads(); revisions.cancelReads(); binding.cancelReads(); bindingManagement.invalidateAccountScope(); installations.invalidateAccountScope(); githubSync.invalidateAccountScope(); skillCheckouts.cancel()
        deploy.cancelReads(); editor.cancelReads(); promptUse.cancelReads(); activity.cancelReads()
        externalSourceActivities = [:]
        let activity = ActivityModel(session: session)
        self.activity = activity
        browser = AssetBrowserModel(session: session, activity: activity)
        browser.kind = kind
        prompt = PromptDraftModel(session: session, activity: activity)
        revisions = RevisionListModel(session: session, activity: activity)
        binding = BindingModel(session: session, activity: activity)
        let tokenStore = self.githubTokenStore
        let sharedImporter = LiveSkillPackageImporter(tokenProvider: {
            await tokenStore.readToken()
        })
        installations = InstallationModel(session: session)
        githubSync = GitHubSkillSyncModel(session: session, activity: activity, importer: sharedImporter, tokenStore: tokenStore)
        skillCheckouts = LocalSkillCheckoutModel(session: session)
        bindingManagement = BindingManagementModel(session: session)
        deploy = DeployModel(session: session)
        editor = AssetEditorModel(session: session, activity: activity, skillImporter: sharedImporter)
        promptUse = PromptUseModel(editor: editor)
        projects = ProjectModel(session: session, activity: activity)
        wireAccountCallbacks()
        focus = nil
    }

    private func wireAccountCallbacks() {
        let epoch = session.sessionEpoch
        githubSync.onRevisionPublished = { [weak self] asset, revision in
            guard let self, self.session.sessionEpoch == epoch else { return }
            await self.skillCheckouts.materialize(asset: asset, revision: revision)
            guard self.session.sessionEpoch == epoch else { return }
            self.revisions.record(revision)
            if self.browser.kind == .skill {
                await self.browser.refresh()
            }
            guard self.session.sessionEpoch == epoch else { return }
            await self.installations.checkForUpdates()
        }
        editor.onRevisionSaved = { [weak self] asset, revision in
            guard let self, self.session.sessionEpoch == epoch else { return }
            await self.skillCheckouts.materialize(asset: asset, revision: revision)
        }
    }

    public func requestFocus(_ target: HubFocusTarget) {
        focus = target
        focusToken += 1
    }

    /// Explicit boundary for a later account/service coordinator. Confirmed mutations are not canceled here.
    public func cancelReads() {
        session.cancelReads()
        installations.cancelReadsOrOperations()
        githubSync.cancel()
        skillCheckouts.cancel()
        browser.cancelReads()
        revisions.cancelReads()
        binding.cancelReads()
        deploy.cancelReads()
        editor.cancelReads()
        promptUse.cancelReads()
        activity.cancelReads()
    }

    public func createPrompt() async {
        guard session.authenticated else { return }
        let epoch = session.sessionEpoch
        let outcome = await prompt.create()
        guard session.sessionEpoch == epoch else { return }
        if let revision = outcome.revision {
            revisions.record(revision)
        }
        browser.kind = .prompt
        browser.query = ""
        await browser.load()
        guard session.sessionEpoch == epoch else { return }
        if let assetID = outcome.assetID {
            browser.selectedID = assetID
            revisions.open(assetID: assetID)
        }
    }

    public func reloadKind(_ kind: AssetKind) async {
        guard session.authenticated else { return }
        let epoch = session.sessionEpoch
        browser.kind = kind
        await browser.load()
        guard session.sessionEpoch == epoch else { return }
        requestFocus(.search)
    }
}
