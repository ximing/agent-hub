import ArgumentParser
import Foundation

// Optional strings intentionally leave domain validation (and its authentication
// precedence) with the existing business methods. ArgumentParser owns the syntax.
struct GlobalOptions: ParsableArguments {
    @Flag(help: "输出 {ok,data,error,requestId} JSON 信封。") var json = false
    @Flag(help: "收藏资产。") var favorite = false
    @Option(help: "资产标签，可重复。") var tag: [String] = []
    @Option(name: .customLong("base-url"), help: "服务地址，默认 AGENT_HUB_BASE_URL 或 http://127.0.0.1:3040。") var baseURL: String?
    @Option(help: "Bearer PAT，默认 AGENT_HUB_TOKEN。") var token: String?
    @Option(name: .customLong("request-id"), help: "信封 requestId，默认 AGENT_HUB_REQUEST_ID 或自动生成。") var requestId: String?
    @Option(name: .customLong("idempotency-key"), help: "写请求的 Idempotency-Key，默认自动生成。") var idempotencyKey: String?
    @Option(name: .customLong("state-directory"), help: "本机状态目录，默认临时目录。") var stateDirectory: String?

    var values: [String: String] {
        ["base-url": baseURL, "token": token, "request-id": requestId,
         "idempotency-key": idempotencyKey, "state-directory": stateDirectory].compactMapValues { $0 }
    }
}

protocol CLICommand: ParsableCommand, Sendable {
    var globals: GlobalOptions { get }
    var values: [String: String] { get }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult
}

struct RootCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "agent-hub",
        abstract: "AgentHub 资产、绑定与部署计划。",
        discussion: cliDiscussion,
        subcommands: [AssetsCommand.self, BindingsCommand.self, DeployCommand.self, ImportCommand.self, AuthCommand.self, PluginsCommand.self, SourcesCommand.self, InstallationsCommand.self] as [any ParsableCommand.Type] + CLICommandExtensions.root
    )
    @OptionGroup var globals: GlobalOptions
}

struct AssetsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "assets", abstract: "查询和创建资产。", subcommands: [SearchCommand.self, GetCommand.self, CreateCommand.self, UpdateCommand.self] as [any ParsableCommand.Type] + CLICommandExtensions.assets)
}

struct BindingsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "bindings", abstract: "创建或解除资产绑定。", subcommands: [AddBindingCommand.self, RemoveBindingCommand.self] as [any ParsableCommand.Type] + CLICommandExtensions.bindings)
}

struct ImportCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "import",
        abstract: "扫描目录，或把发现的文件提交为上传校验。扫描本身不上传。",
        subcommands: [ScanCommand.self, ImportApplyCommand.self] as [any ParsableCommand.Type] + CLICommandExtensions.imports
    )
    @OptionGroup var globals: GlobalOptions
}

struct DeployCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "deploy", abstract: "计划、申请部署与查询状态。", subcommands: [PlanCommand.self, ApplyCommand.self, StatusCommand.self])
}

struct AuthCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "auth", abstract: "登录、恢复和退出。不带 --persist 的 login 仍只打印短期会话，不是 PAT。", subcommands: [LoginCommand.self] as [any ParsableCommand.Type] + CLICommandExtensions.auth)
}

struct SearchCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "search", abstract: "查询资产。")
    @OptionGroup var globals: GlobalOptions
    @Option(help: "command|skill|prompt|rule") var kind: String?
    @Option(help: "搜索文本。") var q: String?
    @Option(help: "十进制游标。") var cursor: String?
    var values: [String: String] { ["kind": kind, "q": q, "cursor": cursor].compactMapValues { $0 } }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await searchAssets(invocation, client: invocation.client(session: session))
    }
}

struct GetCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "get", abstract: "读取一个资产。")
    @OptionGroup var globals: GlobalOptions
    @Option(help: "资产 UUID。") var id: String?
    @Flag(name: .customLong("include-head"), help: "资产与 Head 一致时返回正文。") var includeHead = false
    var values: [String: String] {
        var result = ["id": id].compactMapValues { $0 }
        if includeHead { result["include-head"] = "true" }
        return result
    }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        if invocation.flags["include-head"] == "true" {
            return try await getAssetHead(invocation, session: session)
        }
        return try await getAsset(invocation, client: invocation.client(session: session))
    }
}

struct UpdateCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "update", abstract: "更新资产元数据；不是已部署。")
    @OptionGroup var globals: GlobalOptions
    @Option(help: "资产 UUID。") var id: String?
    @Option(help: "小写连字符名称。") var slug: String?
    @Option(help: "标题。") var title: String?
    @Option(help: "描述。") var description: String?
    @Flag(name: .customLong("clear-description"), help: "把描述清空。") var clearDescription = false
    @Flag(name: .customLong("clear-tags"), help: "把标签清空。") var clearTags = false
    @Flag(name: .customLong("unfavorite"), help: "取消收藏。不改写正文。") var unfavorite = false
    @Flag(name: .customLong("clear-source"), help: "清除来源。") var clearSource = false
    @Option(name: .customLong("source-name"), help: "来源名称。") var sourceName: String?
    @Option(name: .customLong("source-external-id"), help: "来源标识。") var sourceExternalId: String?
    var values: [String: String] {
        var result = ["id": id, "slug": slug, "title": title, "description": description,
                      "source-name": sourceName, "source-external-id": sourceExternalId].compactMapValues { $0 }
        if clearDescription { result["clear-description"] = "true" }
        if clearTags { result["clear-tags"] = "true" }
        if unfavorite { result["unfavorite"] = "true" }
        if clearSource { result["clear-source"] = "true" }
        return result
    }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        if usesExplicitMetadataChange(invocation) {
            return try await updateAssetMetadata(invocation, session: session)
        }
        return try await updateAsset(invocation, client: invocation.client(session: session))
    }
}

struct CreateCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "create", abstract: "保存资产到服务端；不是已部署。")
    @OptionGroup var globals: GlobalOptions
    @Option(help: "command|skill|prompt|rule") var kind: String?
    @Option(help: "小写连字符名称。") var slug: String?
    @Option(help: "标题。") var title: String?
    @Option(help: "描述。") var description: String?
    @Option(help: "来源名称。") var sourceName: String?
    @Option(help: "来源标识。") var sourceExternalId: String?
    @Option(name: .customLong("content-file"), help: "原生内容 JSON。省略则只创建元数据。") var contentFile: String?
    var values: [String: String] {
        ["kind": kind, "slug": slug, "title": title, "description": description,
         "source-name": sourceName, "source-external-id": sourceExternalId, "content-file": contentFile].compactMapValues { $0 }
    }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        if invocation.flags["content-file"] != nil {
            return try await createAssetContent(invocation, session: session)
        }
        return try await createAsset(invocation, client: invocation.client(session: session))
    }
}

struct AddBindingCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "add", abstract: "保存绑定；新建 generation 传 0，不是已部署。")
    @OptionGroup var globals: GlobalOptions
    @Option var assetId: String?
    @Option(help: "user|project") var scope: String?
    @Option(help: "十进制 generation。") var generation: String?
    @Option(help: "claude|grok|codex|antigravity") var product: String?
    @Option(help: "user|project") var surface: String?
    @Option var nativeEntry: String?
    @Option var projectId: String?
    @Option(help: "pinned|followLatest") var selector: String?
    @Option var revisionId: String?
    @Option(help: "true|false") var enabled: String?
    @Flag(name: .customLong("subscribe-this-device"), help: "创建成功后订阅本机。订阅失败不会再次创建。") var subscribeThisDevice = false
    var values: [String: String] {
        var result = ["asset-id": assetId, "scope": scope, "generation": generation, "product": product,
                      "surface": surface, "native-entry": nativeEntry, "project-id": projectId,
                      "selector": selector, "revision-id": revisionId, "enabled": enabled].compactMapValues { $0 }
        if subscribeThisDevice { result["subscribe-this-device"] = "true" }
        return result
    }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await addBinding(invocation, client: invocation.client(session: session))
    }
}

struct RemoveBindingCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "remove", abstract: "解除绑定并保留 tombstone；不是卸载文件。")
    @OptionGroup var globals: GlobalOptions
    @Option(help: "绑定 UUID。") var id: String?
    @Option(help: "十进制 generation。给出时按该代条件删除；省略时保持旧的无条件删除。") var generation: String?
    var values: [String: String] { ["id": id, "generation": generation].compactMapValues { $0 } }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await removeBinding(invocation, client: invocation.client(session: session))
    }
}

struct ScanCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "scan", abstract: "扫描所选目录。不上传，不写回该目录。")
    @OptionGroup var globals: GlobalOptions
    @Option(help: "要扫描的目录。项目根和 home 都使用这个路径。") var root: String?
    var values: [String: String] { ["root": root].compactMapValues { $0 } }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await scanImport(invocation)
    }
}

struct ImportApplyCommand: CLICommand {
    static let configuration = CommandConfiguration(
        commandName: "apply",
        abstract: "把所选目录里发现的普通文件上传并提交校验。不是部署。"
    )
    @OptionGroup var globals: GlobalOptions
    @Option(help: "要读取的目录。项目根和 home 都使用这个路径。") var root: String?
    @Option(name: .customLong("asset-id"), help: "已有资产 UUID。") var assetId: String?
    @Option(name: .customLong("content-file"), help: "Revision content JSON 文件。") var contentFile: String?
    @Option(name: .customLong("base-revision"), help: "基础 Revision UUID。省略则发送 null。") var baseRevision: String?
    var values: [String: String] {
        ["root": root, "asset-id": assetId, "content-file": contentFile, "base-revision": baseRevision].compactMapValues { $0 }
    }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await applyImport(invocation, client: invocation.client(session: session))
    }
}

struct PlanCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "plan", abstract: "生成部署计划；请求不含本机绝对路径，不是已部署。")
    @OptionGroup var globals: GlobalOptions
    @Option var deviceId: String?
    @Option var localInstanceId: String?
    @Option var targetGroupId: String?
    @Option var localMappingGeneration: String?
    @Option var rootIdentityDigest: String?
    @Option var logicalRoot: String?
    @Option var relativePath: String?
    @Option(help: "absent|file|directory|symlink") var expectedKind: String?
    @Option(help: "逗号分隔的读取者。") var discoveredReaders: String?
    var values: [String: String] {
        ["device-id": deviceId, "local-instance-id": localInstanceId, "target-group-id": targetGroupId,
         "local-mapping-generation": localMappingGeneration, "root-identity-digest": rootIdentityDigest,
         "logical-root": logicalRoot, "relative-path": relativePath, "expected-kind": expectedKind,
         "discovered-readers": discoveredReaders].compactMapValues { $0 }
    }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await planDeployment(invocation, client: invocation.client(session: session))
    }
}

struct ApplyCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "apply", abstract: "读取计划 JSON 或计划信封。技能门已开放，此命令仍不写本机 Agent 目录。")
    @OptionGroup var globals: GlobalOptions
    @Option var planFile: String?
    var values: [String: String] { ["plan-file": planFile].compactMapValues { $0 } }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await applyDeployment(invocation, client: invocation.client(session: session))
    }
}

struct StatusCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "status", abstract: "查询设备期望状态；不是本机部署。")
    @OptionGroup var globals: GlobalOptions
    @Option var deviceId: String?
    var values: [String: String] { ["device-id": deviceId].compactMapValues { $0 } }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        try await deploymentStatus(invocation, client: invocation.client(session: session))
    }
}

struct LoginCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "login", abstract: "从 AGENT_HUB_PASSWORD 读取密码；不支持 password 选项。--persist 改为保存设备 PAT，成功输出不含令牌。")
    @OptionGroup var globals: GlobalOptions
    @Option(help: "默认 AGENT_HUB_DISPLAY_NAME。") var displayName: String?
    @Flag(name: .customLong("persist"), help: "注册或复用本机设备，签发 PAT 并保存到 CLI 钥匙串。") var persist = false
    var values: [String: String] { ["display-name": displayName].compactMapValues { $0 } }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        if persist { return try await persistedLogin(invocation, session: session) }
        return try await login(invocation, session: session)
    }
}
