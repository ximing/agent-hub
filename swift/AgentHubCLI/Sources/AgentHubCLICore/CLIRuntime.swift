import AgentHubCore
import Foundation

/// Dependencies for one CLI process. `AgentHubCLI.run` installs `live` unless a test passes its own value.
/// Existing commands still send `Invocation.token` (flag, then environment). New commands call `hubClient`,
/// which applies explicit token, then the injected store.
public struct CLIRuntime: Sendable {
    public var paths: StatePaths
    public var credentials: any CredentialStore
    public var pluginCredentials: @Sendable () -> any CredentialStore
    public var identity: any HubSessionIdentityProviding
    public var progress: any OperationProgressSink
    public var makeClient: @Sendable (URL, String?, URLSession) -> HubAPIClient
    public var oidcBrowser: any OidcBrowserLaunching
    public var readPasswordLine: @Sendable () throws -> String
    /// CLI GitHub namespace only. Init does not read the app token or this item.
    public var githubTokens: any GitHubTokenStoring
    /// Package import used by `import github` and `github sync`. Tests replace it so no network is opened.
    public var skillImporter: any SkillPackageImporting
    /// Skill checkout writer. The default store uses `paths.checkoutHome`. T6 calls this same store.
    public var skillCheckouts: any SkillCheckoutWriting
    /// Optional artifact download transport. Nil builds a bounded session in the hosted install command.
    /// T6 wiring: tests inject this so install does not open a second network stack.
    public var artifactTransport: (any BoundedHTTPTransport)?
    /// T6 wiring: sync and job waits use this clock. Tests pass a manual clock so they do not sleep on the wall clock.
    public var syncClock: any SyncClock
    /// T6 wiring: `sync run` watches this flag. The signal source is installed only when `installSyncSignal` is true.
    public var syncCancellation: SyncCancellation
    /// T6 wiring: tests stop a watch after this many rounds. There is no user flag for it.
    public var syncMaxRounds: Int?
    /// Production `live()` is true. Isolated tests stay false so they do not replace the process signal handler.
    public var installSyncSignal: Bool
    /// Test seam. Throws after a hosted commit is admitted and before the ledger record is saved.
    /// `live()` leaves this nil. Recovery does not call it.
    public var installationCommitInterrupt: (@Sendable () throws -> Void)?

    public init(
        paths: StatePaths,
        credentials: any CredentialStore,
        pluginCredentials: @escaping @Sendable () -> any CredentialStore,
        identity: any HubSessionIdentityProviding,
        progress: any OperationProgressSink = DiscardingProgressSink(),
        makeClient: @escaping @Sendable (URL, String?, URLSession) -> HubAPIClient = CLIRuntime.defaultMakeClient,
        oidcBrowser: any OidcBrowserLaunching = RejectingOidcBrowser(),
        readPasswordLine: (@Sendable () throws -> String)? = nil,
        githubTokens: any GitHubTokenStoring = InMemoryGitHubTokenStore(),
        skillImporter: any SkillPackageImporting = RejectingGitHubImporter(),
        skillCheckouts: (any SkillCheckoutWriting)? = nil,
        artifactTransport: (any BoundedHTTPTransport)? = nil,
        syncClock: any SyncClock = SystemSyncClock(),
        syncCancellation: SyncCancellation = SyncCancellation(),
        syncMaxRounds: Int? = nil,
        installSyncSignal: Bool = false,
        installationCommitInterrupt: (@Sendable () throws -> Void)? = nil
    ) {
        self.paths = paths
        self.credentials = credentials
        self.pluginCredentials = pluginCredentials
        self.identity = identity
        self.progress = progress
        self.makeClient = makeClient
        self.oidcBrowser = oidcBrowser
        self.readPasswordLine = readPasswordLine ?? CLISecretInput.readLine
        self.githubTokens = githubTokens
        self.skillImporter = skillImporter
        self.skillCheckouts = skillCheckouts ?? LocalSkillCheckoutStore(home: paths.checkoutHome)
        self.artifactTransport = artifactTransport
        self.syncClock = syncClock
        self.syncCancellation = syncCancellation
        self.syncMaxRounds = syncMaxRounds
        self.installSyncSignal = installSyncSignal
        self.installationCommitInterrupt = installationCommitInterrupt
    }

    /// Hub credentials use `CLIKeychainNamespace.hub`. Init does not read Keychain; pass `hubSecurity` in tests.
    /// Plugin secrets stay on `CLIKeychainNamespace.plugins` and are created only when a plugin command runs.
    public static func live(environment: [String: String], hubSecurity: any KeychainItemAPI = SystemKeychainItemAPI()) -> CLIRuntime {
        let credentials = KeychainCredentialStore(namespace: CLIKeychainNamespace.hub, security: hubSecurity)
        let githubTokens = KeychainGitHubTokenStore.cli()
        let cancellation = SyncCancellation()
        return CLIRuntime(
            paths: StatePaths.resolving(environment: environment),
            credentials: credentials,
            pluginCredentials: { KeychainCredentialStore(namespace: CLIKeychainNamespace.plugins) },
            identity: StoreBackedIdentity(credentials: credentials),
            progress: FileHandleProgressSink(handle: .standardError),
            oidcBrowser: SystemOidcBrowserSession(),
            githubTokens: githubTokens,
            skillImporter: LiveSkillPackageImporter(tokenProvider: { await githubTokens.readToken() }),
            syncClock: SystemSyncClock(cancellation: cancellation),
            syncCancellation: cancellation,
            installSyncSignal: true
        )
    }

    /// Every default path is under `home`. Credentials stay in the injected store. The OIDC browser does not open a window unless a test supplies one.
    public static func isolated(
        home: URL,
        credentials: any CredentialStore = InMemoryCredentialStore(),
        pluginCredentials: (any CredentialStore)? = nil,
        progress: any OperationProgressSink = DiscardingProgressSink(),
        oidcBrowser: any OidcBrowserLaunching = RejectingOidcBrowser(),
        readPasswordLine: (@Sendable () throws -> String)? = nil,
        githubTokens: any GitHubTokenStoring = InMemoryGitHubTokenStore(),
        skillImporter: any SkillPackageImporting = RejectingGitHubImporter(),
        skillCheckouts: (any SkillCheckoutWriting)? = nil,
        artifactTransport: (any BoundedHTTPTransport)? = nil,
        syncClock: any SyncClock = SystemSyncClock(),
        syncCancellation: SyncCancellation = SyncCancellation(),
        syncMaxRounds: Int? = nil,
        installSyncSignal: Bool = false,
        installationCommitInterrupt: (@Sendable () throws -> Void)? = nil
    ) -> CLIRuntime {
        let pluginStore = pluginCredentials ?? credentials
        return CLIRuntime(
            paths: StatePaths(home: home),
            credentials: credentials,
            pluginCredentials: { pluginStore },
            identity: StoreBackedIdentity(credentials: credentials),
            progress: progress,
            oidcBrowser: oidcBrowser,
            readPasswordLine: readPasswordLine,
            githubTokens: githubTokens,
            skillImporter: skillImporter,
            skillCheckouts: skillCheckouts,
            artifactTransport: artifactTransport,
            syncClock: syncClock,
            syncCancellation: syncCancellation,
            syncMaxRounds: syncMaxRounds,
            installSyncSignal: installSyncSignal,
            installationCommitInterrupt: installationCommitInterrupt
        )
    }

    public static func defaultMakeClient(baseURL: URL, bearerToken: String?, session: URLSession) -> HubAPIClient {
        HubAPIClient(
            baseURL: baseURL,
            bearerToken: bearerToken,
            transport: URLSessionHTTPTransport(session: session),
            uploadTransport: URLSessionHTTPTransport(
                session: session,
                policy: NetworkSessionPolicy(
                    purpose: .artifact,
                    allowsInsecureHTTPForTesting: baseURL.scheme?.lowercased() != "https"
                )
            )
        )
    }

    /// Explicit token wins. The bearer is not written to `progress`.
    public func hubClient(serviceURL: URL, explicitToken: String?, accountID: String?, deviceID: String?, session: URLSession) async throws -> HubAPIClient {
        let resolved = try await identity.resolve(serviceURL: serviceURL, explicitToken: explicitToken, accountID: accountID, deviceID: deviceID)
        return makeClient(serviceURL, resolved.bearerToken, session)
    }
}

/// Default importer for isolated runtimes. It reads a local directory and refuses GitHub network access.
public struct RejectingGitHubImporter: SkillPackageImporting {
    public init() {}

    public func readLocalDirectory(url: URL) throws -> SkillPackageDraft {
        try LocalSkillDirectory.read(url: url)
    }

    public func importGitHub(urlString: String) async throws -> SkillPackageDraft {
        throw ContentWorkflowError.validation("GitHub import is not configured")
    }
}
