import AgentHubContract
import AgentHubCore
import ArgumentParser
import Foundation

struct InstallationsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "installations", abstract: "纳管、核验、更新和卸载本机云端 Skill 链接。",
        subcommands: [AdoptInstallationCommand.self, CheckInstallationsCommand.self, UpdateInstallationsCommand.self, UninstallCheckoutCommand.self])
}

struct AdoptInstallationCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "adopt", abstract: "核对完整云端版本后纳管一个已存在的中央 Skill 软链。")
    @OptionGroup var globals: GlobalOptions
    @Option(name: .customLong("asset-id")) var assetID: String
    @Option var agent: String
    @Option(name: .customLong("configuration-root"), help: "明确选择已有 Agent 配置目录，例如 ~/.codex；只纳管其中 skills/<slug>。") var configurationRoot: String
    var values: [String: String] { ["asset-id": assetID, "agent": agent, "configuration-root": configurationRoot] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        guard let product = LocalAgentProduct(rawValue: agent) else { throw CLIFailure.usage("unknown agent") }
        let context = pluginContext(invocation), api = invocation.client(session: session)
        let identity = try await checkoutIdentity(invocation, api: api, home: context.home)
        let asset = try await api.asset(id: assetID)
        guard let head = asset.headRevisionId?.raw else { throw CLIFailure.usage("asset has no published revision") }
        let revision = try await api.revision(assetId: assetID, revisionId: head)
        let root = URL(fileURLWithPath: NSString(string: configurationRoot).expandingTildeInPath, isDirectory: true)
        let authorization = try ManagedInstallationAuthorization(home: context.home, product: product, configurationRoot: root, useNativeGlobalDirectory: true)
        let record = try await HubCheckoutInstaller(stateDirectory: context.installationDirectory).adopt(identity: identity,
            asset: asset, revision: revision, authorization: authorization)
        return try pluginResult(invocation, value: record, text: "已纳管：\(record.entityURL.path)")
    }
}

struct CheckInstallationsCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "check", abstract: "读取真实安装台账并逐项检查文件与链接；异常项非零退出。")
    @OptionGroup var globals: GlobalOptions
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let context = pluginContext(invocation)
        let store = ManagedInstallationStore(directory: context.installationDirectory)
        let installer = ManagedAssetInstaller(stateDirectory: context.installationDirectory)
        let records = try await store.records()
        var rows: [InstallationCheck] = []
        for record in records {
            rows.append(InstallationCheck(id: record.id, slug: record.slug, path: record.entityURL.path,
                centralPath: record.centralEntityURL?.path, status: await installer.status(record: record).rawValue,
                automaticUpdates: record.automaticUpdates, revisionID: record.revisionID))
        }
        let result = try pluginResult(invocation, value: rows, text: "已核验 \(rows.count) 项安装。")
        return CLIResult(code: rows.allSatisfy { $0.status == "intact" } ? 0 : 5, stdout: result.stdout, stderr: result.stderr)
    }
}

struct UpdateInstallationsCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "update", abstract: "检查当前账户的受管云端检出，每个中央实体只更新一次。")
    @OptionGroup var globals: GlobalOptions
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let context = pluginContext(invocation), api = invocation.client(session: session)
        let identity = try await checkoutIdentity(invocation, api: api, home: context.home)
        let records = try await ManagedInstallationStore(directory: context.installationDirectory).records(identity: identity)
        let installer = HubCheckoutInstaller(stateDirectory: context.installationDirectory)
        var seen = Set<String>(), updated: [String] = []
        for record in records where record.origin == .hubCheckout && record.automaticUpdates {
            guard seen.insert(record.centralEntityKey ?? record.id).inserted else { continue }
            let asset = try await api.asset(id: record.assetID)
            guard let head = asset.headRevisionId?.raw, head != record.revisionID else { continue }
            let revision = try await api.revision(assetId: record.assetID, revisionId: head)
            _ = try await installer.update(record: record, asset: asset, revision: revision)
            updated.append(record.slug)
        }
        return try pluginResult(invocation, value: updated, text: "已检查 \(seen.count) 个中央资产，更新 \(updated.count) 个。")
    }
}

struct UninstallCheckoutCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "uninstall", abstract: "安全移除一个已纳管的云端检出入口；保留其他入口。")
    @OptionGroup var globals: GlobalOptions
    @Option var id: String
    var values: [String: String] { ["id": id] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let context = pluginContext(invocation), api = invocation.client(session: session)
        let identity = try await checkoutIdentity(invocation, api: api, home: context.home)
        guard let record = try await ManagedInstallationStore(directory: context.installationDirectory).records(identity: identity)
            .first(where: { $0.id == id && $0.origin == .hubCheckout }) else { throw CLIFailure.usage("owned checkout installation not found") }
        try await ManagedAssetInstaller(stateDirectory: context.installationDirectory).uninstall(id: record.id, identity: identity,
            authorization: record.authorization())
        return try pluginResult(invocation, value: ["id": id], text: "已移除该入口。")
    }
}

private struct InstallationCheck: Encodable {
    let id: String
    let slug: String
    let path: String
    let centralPath: String?
    let status: String
    let automaticUpdates: Bool
    let revisionID: String
}

private func checkoutIdentity(_ invocation: Invocation, api: HubAPIClient, home: URL) async throws -> ManagedInstallationIdentity {
    guard invocation.token != nil else { throw CLIFailure.unauthenticated("a PAT is required") }
    let me = try await api.me()
    let store = LocalInstallationStore(directory: home.appendingPathComponent("Library/Application Support/AgentHub"))
    guard let device = try store.deviceID(serviceURL: invocation.baseURL.absoluteString, accountID: me.account.id.raw),
          me.devices.contains(where: { $0.id.raw == device }) else { throw CLIFailure.usage("sign in with the app to register this Mac first") }
    return ManagedInstallationIdentity(serviceURL: invocation.baseURL.absoluteString, accountID: me.account.id.raw, deviceID: device)
}
