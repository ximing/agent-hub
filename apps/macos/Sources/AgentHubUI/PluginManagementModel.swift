import AgentHubCore
import Foundation
import Observation

public struct PluginManagementServices: Sendable {
    public var list: @Sendable () async throws -> [PluginRegistration]
    public var prepare: @Sendable (PluginSourceSpec) async throws -> PreparedPluginInstall
    public var commit: @Sendable (PreparedPluginInstall, PluginInstallMode) async throws -> PluginRegistration
    public var update: @Sendable (String) async throws -> PreparedPluginInstall?
    public var remove: @Sendable (String) async throws -> Void
    public var enable: @Sendable (String, Bool) async throws -> Void
    public var configure: @Sendable (String, [String: PluginValue], [String: String]) async throws -> Void
    public var provider: @Sendable (String) async throws -> any SkillSourceProvider

    public init(registry: PluginRegistryStore, installer: PluginInstaller) {
        list = { try await installer.recover(); return try await registry.list() }
        prepare = { try await installer.prepareInstall(source: $0) }
        commit = { try await installer.commitInstall(prepared: $0, mode: $1) }
        update = { try await installer.checkPluginUpdate(id: $0) }
        remove = { try await installer.removePlugin(id: $0) }
        enable = { try await registry.setEnabled(id: $0, enabled: $1) }
        configure = { try await registry.saveConfiguration(id: $0, config: $1, secrets: $2) }
        provider = { try await registry.provider(id: $0) }
    }
}

@MainActor @Observable
public final class PluginManagementModel {
    public private(set) var plugins: [PluginRegistration] = []
    public private(set) var pendingTrust: PreparedPluginInstall?
    public private(set) var isBusy = false
    public private(set) var failure: PresentedFailure?
    public private(set) var status = ""
    public private(set) var health: [String: PluginHealthcheckResult] = [:]
    public var configuration: [String: PluginValue] = [:]
    public var secrets: [String: String] = [:]
    public private(set) var configuringID: String?
    public let services: PluginManagementServices

    public init(services: PluginManagementServices) { self.services = services }
    public var searchablePlugins: [PluginRegistration] {
        plugins.filter { $0.enabled && $0.manifest.capabilities.contains("search") }
    }
    public func refresh() async {
        await perform { self.plugins = try await self.services.list() }
    }
    public func prepare(url: String) async {
        await perform { self.pendingTrust = try await self.services.prepare(PluginSourceSpec.parse(url)) }
    }
    public func prepare(directory: URL, developmentLink: Bool = false) async {
        await perform { self.pendingTrust = try await self.services.prepare(.localDirectory(url: directory, developmentLink: developmentLink)) }
    }
    public func cancelTrust() { guard !isBusy else { return }; pendingTrust = nil }
    public func acceptTrust(mode: PluginInstallMode = .copy) async {
        guard let prepared = pendingTrust else { return }
        await perform {
            let registration = try await self.services.commit(prepared, mode)
            self.pendingTrust = nil
            self.plugins = try await self.services.list()
            self.beginConfiguration(registration)
            self.status = "插件已安装，请配置并测试连接。"
        }
    }
    public func checkUpdate(_ id: String) async {
        await perform {
            self.pendingTrust = try await self.services.update(id)
            self.status = self.pendingTrust == nil ? "插件已是最新版本。" : "请审查更新后的插件。"
        }
    }
    public func remove(_ id: String) async {
        await perform {
            try await self.services.remove(id)
            self.plugins = try await self.services.list()
            if self.configuringID == id { self.endConfiguration() }
            self.health[id] = nil
        }
    }
    public func setEnabled(_ id: String, _ enabled: Bool) async {
        await perform {
            try await self.services.enable(id, enabled)
            self.plugins = try await self.services.list()
        }
    }
    public func beginConfiguration(_ plugin: PluginRegistration) {
        let keys = Set(plugin.manifest.configSchema.filter { $0.type != "secret" }.map(\.key)).union(["nodePath"])
        configuringID = plugin.id; configuration = plugin.config.filter { keys.contains($0.key) }; secrets = [:]; failure = nil
        for field in plugin.manifest.configSchema where field.type != "secret" && configuration[field.key] == nil {
            configuration[field.key] = field.defaultValue
        }
    }
    public func endConfiguration() { configuringID = nil; secrets = [:]; configuration = [:] }
    public func saveConfiguration(testConnection: Bool = false) async {
        guard let id = configuringID else { return }
        await perform {
            try await self.services.configure(id, self.configuration, self.secrets.filter { !$0.value.isEmpty })
            self.secrets = [:]
            self.plugins = try await self.services.list()
            self.status = "配置已保存。"
            if testConnection { self.health[id] = try await self.services.provider(id).healthcheck() }
        }
    }
    public func testConnection(_ id: String) async {
        await perform { self.health[id] = try await self.services.provider(id).healthcheck() }
    }
    private func perform(_ action: () async throws -> Void) async {
        guard !isBusy else { return }; isBusy = true; failure = nil
        defer { isBusy = false }
        do { try await action() }
        catch { failure = externalFailure(error) }
    }
}

func externalFailure(_ error: Error) -> PresentedFailure {
    if let plugin = error as? PluginError { return .init(code: plugin.code, message: plugin.message, status: nil) }
    if let intake = error as? SkillIntakeError {
        return .init(code: "INVALID_SKILL_PACKAGE", message: intake.errorDescription ?? String(describing: intake), status: nil)
    }
    if let managed = error as? ManagedInstallationError {
        if managed == .busy {
            return .init(code: "INSTALLATION_BUSY", message: "另一个安装任务正在执行，请稍后刷新或重试。", status: nil)
        }
        return .init(code: "INSTALLATION_ERROR", message: managed.errorDescription ?? String(describing: managed), status: nil)
    }
    if let localized = error as? LocalizedError, let description = localized.errorDescription, !description.isEmpty {
        return .init(code: "EXTERNAL_PLUGIN_ERROR", message: description, status: nil)
    }
    return HubFailureMap.present(error)
}
