import AgentHubCore
import ArgumentParser
import Foundation

struct ConfigCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "config",
        abstract: "读写非敏感的 CLI 服务地址。",
        subcommands: [ConfigGetCommand.self, ConfigSetCommand.self, ConfigResetCommand.self]
    )
}

struct ConfigResetReport: Encodable { var reset: Bool }

struct ConfigReport: Encodable {
    var schemaVersion: Int
    var serviceURL: String?
    var effectiveServiceURL: String
}

struct ConfigGetCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "get", abstract: "读取已保存的服务地址。")
    @OptionGroup var globals: GlobalOptions
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let paths = invocation.runtime?.paths ?? StatePaths.resolving(environment: invocation.environment)
        let stored: CLIConfiguration?
        do { stored = try CLIConfigurationStore.load(from: paths.cliConfigurationFile) } catch { throw configurationFailure(error) }
        let effective = try resolveCLIServiceURL(invocation)
        let report = ConfigReport(schemaVersion: stored?.schemaVersion ?? CLIConfiguration.currentSchemaVersion, serviceURL: stored?.serviceURL, effectiveServiceURL: effective.absoluteString)
        let text = """
        schemaVersion: \(report.schemaVersion)
        serviceURL: \(report.serviceURL ?? "")
        effectiveServiceURL: \(report.effectiveServiceURL)
        """
        return try finish(invocation, value: report, text: text)
    }
}

struct ConfigSetCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "set", abstract: "保存服务地址。不保存令牌或密码。")
    @OptionGroup var globals: GlobalOptions
    @Option(name: .customLong("service-url"), help: "服务根地址。") var serviceURL: String?
    var values: [String: String] { ["service-url": serviceURL].compactMapValues { $0 } }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let paths = invocation.runtime?.paths ?? StatePaths.resolving(environment: invocation.environment)
        guard let raw = optionalFlag(invocation, "service-url") else { throw CLIFailure.usage("--service-url is required") }
        let normalized: String
        do { normalized = try CLIConfigurationCodec.normalizeServiceURL(raw) } catch { throw configurationFailure(error) }
        let configuration = CLIConfiguration(serviceURL: normalized)
        do { try CLIConfigurationStore.save(configuration, to: paths.cliConfigurationFile) } catch { throw configurationFailure(error) }
        let report = ConfigReport(schemaVersion: configuration.schemaVersion, serviceURL: normalized, effectiveServiceURL: normalized)
        return try finish(invocation, value: report, text: "schemaVersion: \(report.schemaVersion)\nserviceURL: \(normalized)")
    }
}

struct ConfigResetCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "reset", abstract: "删除已保存的服务地址。")
    @OptionGroup var globals: GlobalOptions
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let paths = invocation.runtime?.paths ?? StatePaths.resolving(environment: invocation.environment)
        do { try CLIConfigurationStore.reset(file: paths.cliConfigurationFile) } catch { throw configurationFailure(error) }
        return try finish(invocation, value: ConfigResetReport(reset: true), text: "reset: true")
    }
}
