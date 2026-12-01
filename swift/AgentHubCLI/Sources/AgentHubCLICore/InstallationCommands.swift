import AgentHubContract
import AgentHubCore
import ArgumentParser
import Foundation

struct InstallationsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "installations", abstract: "纳管、核验、更新和卸载本机云端 Skill 链接。",
        subcommands: [AdoptInstallationCommand.self, CheckInstallationsCommand.self, UpdateInstallationsCommand.self, UninstallCheckoutCommand.self] as [any ParsableCommand.Type] + CLICommandExtensions.installations)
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
                automaticUpdates: record.automaticUpdates, revisionID: record.revisionID, origin: installationOriginName(record.origin),
                agent: record.product.rawValue, scope: record.projectDirectory == nil ? "user" : "project", accountID: record.identity.accountID))
        }
        let result = try pluginResult(invocation, value: rows, text: "已核验 \(rows.count) 项安装。")
        return CLIResult(code: rows.allSatisfy { $0.status == "intact" } ? 0 : 5, stdout: result.stdout, stderr: result.stderr)
    }
}

struct UpdateInstallationsCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "update", abstract: "按来源检查自动更新，每个中央实体只更新一次。默认 data 仍是已更新 slug 的数组；--detailed 才返回逐项对象。")
    @OptionGroup var globals: GlobalOptions
    @Flag(name: .customLong("detailed"), help: "返回逐项对象，包含跳过、失败和 receipt pending。省略时 data 仍是已更新 slug 的数组。")
    var detailed = false
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await runInstallationUpdate(invocation, session: session, detailed: detailed)
    }
}

struct UninstallCheckoutCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "uninstall", abstract: "按来源移除一个入口。hubCheckout 与外部安装可以卸载；正式 hosted 安装不在这里删除。")
    @OptionGroup var globals: GlobalOptions
    @Option var id: String
    var values: [String: String] { ["id": id] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let context = pluginContext(invocation)
        let store = ManagedInstallationStore(directory: context.installationDirectory)
        if let record = try await store.records().first(where: { $0.id == id }) {
            switch record.origin {
            case .hubRevision:
                throw CLIFailure(exitCode: 7, errorCode: "UNSUPPORTED", message: "正式 hosted 安装不在这里删除。", details: .null)
            case .externalPlugin:
                try await ExternalInstallationDispatch.uninstallLoaded(record, invocation: invocation, session: session)
                return try pluginResult(invocation, value: ["id": id], text: "已移除该入口。")
            case .hubCheckout:
                break
            }
        }
        let api = invocation.client(session: session)
        let identity = try await checkoutIdentity(invocation, api: api, home: context.home)
        guard let record = try await store.records(identity: identity).first(where: { $0.id == id && $0.origin == .hubCheckout }) else {
            throw CLIFailure.usage("owned checkout installation not found")
        }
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
    let origin: String
    let agent: String
    let scope: String
    let accountID: String
}

func checkoutIdentity(_ invocation: Invocation, api: HubAPIClient, home: URL) async throws -> ManagedInstallationIdentity {
    guard invocation.token != nil else { throw CLIFailure.unauthenticated("a PAT is required") }
    let me = try await api.me()
    let store = LocalInstallationStore(directory: StatePaths(home: home).deviceLedgerDirectory)
    guard let device = try store.deviceID(serviceURL: invocation.baseURL.absoluteString, accountID: me.account.id.raw),
          me.devices.contains(where: { $0.id.raw == device }) else { throw CLIFailure.usage("register this Mac with: agent-hub devices register") }
    return ManagedInstallationIdentity(serviceURL: invocation.baseURL.absoluteString, accountID: me.account.id.raw, deviceID: device)
}
