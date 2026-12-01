import Foundation

/// Injected locations for CLI and tests. A custom home keeps every default below that home.
/// `--state-directory` overrides only the managed-installation directory; it does not move the
/// device ledger, project map, plugin registry, CLI configuration, or Keychain.
public struct StatePaths: Sendable, Equatable {
    public static let cliConfigurationSchemaVersion = 1
    public static let directoryMode = 0o700
    public static let fileMode = 0o600

    public var home: URL
    /// Explicit `--state-directory`. Nil keeps managed installations under Application Support.
    public var deploymentStateOverride: URL?

    public init(home: URL, deploymentStateOverride: URL? = nil) {
        self.home = home
        self.deploymentStateOverride = deploymentStateOverride
    }

    /// `HOME` when it is set, otherwise the current user's home. An empty variable is ignored.
    public static func resolving(environment: [String: String], deploymentStateOverride: URL? = nil) -> StatePaths {
        let home: URL
        if let raw = environment["HOME"], !raw.isEmpty {
            home = URL(fileURLWithPath: raw, isDirectory: true)
        } else {
            home = FileManager.default.homeDirectoryForCurrentUser
        }
        return StatePaths(home: home, deploymentStateOverride: deploymentStateOverride)
    }

    /// `~/Library/Application Support/AgentHub`, shared with the app's device and project ledgers.
    public var applicationSupport: URL {
        home.appendingPathComponent("Library/Application Support/AgentHub", isDirectory: true)
    }

    /// Directory of `installations.json` (`LocalInstallationStore`).
    public var deviceLedgerDirectory: URL { applicationSupport }

    /// Directory of `checkouts.json` (`LocalCheckoutStore`).
    public var projectMappingDirectory: URL { applicationSupport }

    /// `managed-installations`, or the explicit deployment override when the flag is set.
    public var managedInstallationsDirectory: URL {
        deploymentStateOverride ?? applicationSupport.appendingPathComponent("managed-installations", isDirectory: true)
    }

    public var pluginRegistryDirectory: URL {
        applicationSupport.appendingPathComponent("Plugins", isDirectory: true)
    }

    /// Versioned CLI preferences. This directory is not the app's UserDefaults domain and must not hold tokens.
    public var cliConfigurationDirectory: URL {
        applicationSupport.appendingPathComponent("cli", isDirectory: true)
    }

    public var cliConfigurationFile: URL {
        cliConfigurationDirectory.appendingPathComponent("config.json", isDirectory: false)
    }

    /// Local inventory authorization. It is not the app UserDefaults domain and holds no file contents.
    public var inventoryConfigurationFile: URL {
        cliConfigurationDirectory.appendingPathComponent("inventory.json", isDirectory: false)
    }

    /// Non-secret GitHub sync interval. Not `config.json`, and not a token.
    public var githubSyncSettingsFile: URL {
        cliConfigurationDirectory.appendingPathComponent("github-sync.json", isDirectory: false)
    }

    /// Non-secret last-account and restore-disabled records. Not part of `config.json`.
    public var accountSelectionFile: URL {
        cliConfigurationDirectory.appendingPathComponent("accounts.json", isDirectory: false)
    }

    public var debugSandboxDirectory: URL {
        applicationSupport.appendingPathComponent("debug-sandbox", isDirectory: true)
    }

    /// Home passed to `LocalSkillCheckoutStore` and external checkout (`~/.agent-hub`).
    public var checkoutHome: URL { home }

    public func contains(_ url: URL) -> Bool {
        let root = home.path
        let path = url.path
        if path == root { return true }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return path.hasPrefix(prefix)
    }
}
