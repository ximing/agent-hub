import AgentHubCore
import ArgumentParser
import Foundation

struct PluginsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "plugins", abstract: "管理本机技能源插件。",
        subcommands: [PluginInstallCommand.self, PluginListCommand.self, PluginConfigCommand.self,
                      PluginCheckCommand.self, PluginUpdateCommand.self, PluginRemoveCommand.self,
                      PluginEnableCommand.self, PluginDisableCommand.self] as [any ParsableCommand.Type] + CLICommandExtensions.plugins)
}

struct SourcesCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "sources", abstract: "搜索、预览和本机安装外部 Skill。",
        subcommands: [SourceSearchCommand.self, SourcePreviewCommand.self, SourceInstallCommand.self,
                      SourceCheckoutCommand.self, SourcePathCommand.self, SourceSyncMetadataCommand.self,
                      SourceCheckUpdatesCommand.self, SourceUpdateCommand.self, SourceConfigureCommand.self,
                      SourceUninstallCommand.self, SourceRevokeMetadataCommand.self] as [any ParsableCommand.Type] + CLICommandExtensions.sources)
}

struct PluginInstallCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "install", abstract: "审查并安装插件；非交互模式需要 --yes。")
    @OptionGroup var globals: GlobalOptions
    @Argument(help: "Git/HTTPS URL 或本机目录。") var source: String
    @Flag(help: "显式使用本机开发目录链接。") var link = false
    @Flag(help: "接受打印的插件信任摘要。") var yes = false
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let context = pluginContext(invocation)
        let spec: PluginSourceSpec
        if !source.contains("://"), !source.hasPrefix("git@") {
            let path = (source as NSString).expandingTildeInPath
            spec = .localDirectory(url: URL(fileURLWithPath: path), developmentLink: link)
        } else {
            guard !link else { throw CLIFailure.usage("--link requires a local directory") }
            spec = try PluginSourceSpec.parse(source)
        }
        let prepared = try await context.installer.prepareInstall(source: spec)
        try await acceptPluginTrust(prepared, yes: yes, context: context)
        let installed = try await context.installer.commitInstall(prepared: prepared, mode: link ? .developmentLink : .copy)
        return try pluginResult(invocation, value: PluginDisplay(installed), text: "Installed plugin \(installed.id) \(installed.manifest.version)")
    }
}

struct PluginListCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "列出本机插件。")
    @OptionGroup var globals: GlobalOptions
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let records = try await pluginContext(invocation).registry.list().map(PluginDisplay.init)
        return try pluginResult(invocation, value: records,
            text: records.isEmpty ? "No plugins installed" : records.map { "\($0.id)\t\($0.version)\t\($0.enabled ? "enabled" : "disabled")" }.joined(separator: "\n"))
    }
}

struct PluginConfigCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "config", abstract: "查看配置或 --set k=v；--secret key 仅从 stdin 读取。")
    @OptionGroup var globals: GlobalOptions
    @Argument var id: String
    @Option(name: .customLong("set")) var settings: [String] = []
    @Option(help: "密钥名称，值从 stdin 读取，禁止放在 argv。") var secret: String?
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let context = pluginContext(invocation)
        let record = try await requirePlugin(id, context: context)
        if settings.isEmpty && secret == nil {
            return try pluginResult(invocation, value: record.config, text: String(decoding: JSONEncoder().encode(record.config), as: UTF8.self))
        }
        var config = record.config
        var warnings: [String] = []
        for setting in settings {
            let (key, raw) = try keyValue(setting)
            let field = record.manifest.configSchema.first { $0.key == key }
            guard field?.type != "secret" else { throw CLIFailure.usage("secret values must be read from stdin with --secret key") }
            guard field != nil || key == "nodePath" else { throw CLIFailure.usage("undeclared configuration key") }
            if field?.type == "boolean" {
                guard raw == "true" || raw == "false" else { throw CLIFailure.usage("boolean configuration expects true or false") }
                config[key] = .bool(raw == "true")
            } else if field?.type == "binaryPath" || key == "nodePath" {
                let resolved = try context.resolver.resolve(field?.binaryName ?? "node", configuredPath: raw)
                config[key] = .string(resolved.path)
                if let warning = resolved.warning { warnings.append(warning) }
            } else { config[key] = .string(raw) }
        }
        var secrets: [String: String] = [:]
        if let secret {
            guard record.manifest.configSchema.contains(where: { $0.key == secret && $0.type == "secret" }) else {
                throw CLIFailure.usage("--secret must name a declared secret field")
            }
            secrets[secret] = try await context.readSecret()
        }
        try await context.registry.saveConfiguration(id: id, config: config, secrets: secrets)
        return try pluginResult(invocation, value: ["configured": true], text: (["Configured plugin \(id)"] + warnings).joined(separator: "\n"))
    }
}

struct PluginCheckCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "check", abstract: "运行插件环境自检。")
    @OptionGroup var globals: GlobalOptions
    @Argument var id: String
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let context = pluginContext(invocation)
        let result = try await context.registry.provider(id: id, resolver: context.resolver).healthcheck()
        if result.status != "ok" {
            throw CLIFailure(exitCode: result.status == "auth_required" ? 3 : 7, errorCode: result.status == "auth_required" ? "AUTH_REQUIRED" : "PLUGIN_CHECK_FAILED",
                message: result.message, details: try jsonValue(result))
        }
        return try pluginResult(invocation, value: result, text: "\(result.status): \(result.message)")
    }
}

struct PluginUpdateCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "update", abstract: "审查并更新插件；非交互模式需要 --yes。")
    @OptionGroup var globals: GlobalOptions
    @Argument var id: String
    @Flag var yes = false
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let context = pluginContext(invocation)
        let record = try await requirePlugin(id, context: context)
        guard let prepared = try await context.installer.checkPluginUpdate(id: id) else {
            return try pluginResult(invocation, value: ["updated": false], text: "Plugin \(id) is current")
        }
        try await acceptPluginTrust(prepared, yes: yes, context: context)
        let updated = try await context.installer.applyPluginUpdate(prepared: prepared, mode: record.developmentDirectory == nil ? .copy : .developmentLink)
        return try pluginResult(invocation, value: PluginDisplay(updated), text: "Updated plugin \(id) \(updated.manifest.version)")
    }
}

struct PluginRemoveCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "remove", abstract: "安全移除插件及其凭据，保留已安装 Skill。")
    @OptionGroup var globals: GlobalOptions
    @Argument var id: String
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await pluginContext(invocation).installer.removePlugin(id: id)
        return try pluginResult(invocation, value: ["removed": id], text: "Removed plugin \(id); installed skills retained")
    }
}

struct SourceSearchCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "search", abstract: "搜索插件来源，支持重复 --filter k=v 和 --page。")
    @OptionGroup var globals: GlobalOptions
    @Argument var pluginID: String
    @Argument var keyword: String = ""
    @Option var filter: [String] = []
    @Option var page: Int = 1
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let context = pluginContext(invocation)
        let record = try await requirePlugin(pluginID, context: context)
        guard page > 0 else { throw CLIFailure.usage("page must be positive") }
        var filters: [String: PluginValue] = [:]
        for item in filter {
            let (key, raw) = try keyValue(item)
            guard let field = record.manifest.filters.first(where: { $0.key == key }), filters[key] == nil else {
                throw CLIFailure.usage("unknown or duplicate filter key")
            }
            if field.type == "boolean" {
                guard raw == "true" || raw == "false" else { throw CLIFailure.usage("boolean filter expects true or false") }
                filters[key] = .bool(raw == "true")
            } else {
                guard field.type != "enum" || field.options?.contains(raw) == true else { throw CLIFailure.usage("invalid enum filter") }
                filters[key] = .string(raw)
            }
        }
        let result = try await context.registry.provider(id: pluginID, resolver: context.resolver)
            .search(ExternalSkillSearchRequest(query: keyword, filters: filters, page: page))
        let lines = result.items.map { "\($0.externalId)\t\($0.slug)\t\($0.title)" }
        return try pluginResult(invocation, value: result,
            text: (["\(result.total) results, page \(result.page), hasMore: \(result.hasMore)"] + lines).joined(separator: "\n"))
    }
}

struct SourcePreviewCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "preview", abstract: "本机拉取并预览 Skill 文件，随后清理临时目录。")
    @OptionGroup var globals: GlobalOptions
    @Argument var pluginID: String
    @Argument var externalID: String
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await previewExternalSource(invocation, pluginID: pluginID, externalID: externalID)
    }
}

struct SourceInstallCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "install", abstract: "安装原生 Skill 到本机；可选同步非敏感引用元数据。")
    @OptionGroup var globals: GlobalOptions
    @Argument var pluginID: String
    @Argument var externalID: String
    @Option(help: "claude|codex|grok|antigravity|cursor|opencode|gemini_cli|github_copilot|openclaw|trae|cline|kimi|pi|qoder|trae_cn|zcode|hermes|workbuddy|deepseek_harness|catpaw。可重复；同一目录只写一次。") var agent: [String]
    @Option(name: .customLong("automatic-updates"), help: "true 或 false。省略时为 true。不会把一次性覆盖记成偏好。") var automaticUpdates: String?
    @Option(help: "global|project") var scope: String
    @Option(help: "项目目录，项目范围时必填。") var project: String?
    @Flag(help: "落盘成功后同步引用元数据，需要 PAT。") var syncMetadata = false
    @Flag(help: "仅本机安装（默认）。") var localOnly = false
    @Flag(name: .customLong("replace-selected"), help: "覆盖本次选定位置上已有的同名真实 Skill 目录。不跟随软链，不影响其他 Skill。省略时已有目录或外部修改会停止。") var replaceSelected = false
    @Option(help: "用户主动填写的非敏感备注；绝不复制上游描述。") var note: String?
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await ExternalInstallationDispatch.install(invocation, command: self, session: session)
    }
}
