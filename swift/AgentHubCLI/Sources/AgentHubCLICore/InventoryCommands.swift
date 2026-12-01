import AgentHubContract
import AgentHubCore
import ArgumentParser
import Darwin
import Foundation

struct InventoryCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "inventory",
        abstract: "只读盘点本机资产。未授权的根不会被扫描，扫描不上传、不纳管、不修改目录。",
        subcommands: [
            InventoryScanCommand.self, InventoryListCommand.self, InventoryShowCommand.self,
            InventoryRootsCommand.self, InventoryProfilesCommand.self, InventoryProjectsCommand.self, InventoryHistoryCommand.self,
        ]
    )
}

struct InventoryScanReport: Encodable {
    var scanned: Bool
    var coverage: [String]
    var issueKinds: [String]
    var assetCount: Int
    var instanceCount: Int
    var exposureCount: Int
    var duplicateAssetIDs: [String]
    var authorizedRootCount: Int
    var uploaded: Bool
    var adopted: Bool
    var filesChanged: Bool
    var runtimeVerifiedMeansExecution: Bool
}

struct InventoryAssetRow: Encodable {
    var id: String
    var name: String
    var kind: String
    var summary: String
    var duplicate: Bool
}

struct InventoryShowReport: Encodable {
    var id: String
    var name: String
    var kind: String
    var summary: String
    var instances: [InventoryInstanceRow]
    var exposures: [InventoryExposureRow]
}

struct InventoryInstanceRow: Encodable {
    var id: String
    var source: String
    var state: String
    var path: String
    var runtimeVerified: Bool
    var runtimeVerifiedMeansExecution: Bool
}

struct InventoryExposureRow: Encodable {
    var id: String
    var path: String
    var visibility: String
    var projectId: String?
    var linkTarget: String?
}

struct InventoryRootRow: Encodable {
    var id: String
    var profileID: String
    var directory: String
    var format: String
    var authorized: Bool
    var readerVerified: Bool
    var readerVerifiedMeansExecution: Bool
}

struct InventoryScanCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "scan", abstract: "扫描已授权的根。不写被扫描目录。")
    @OptionGroup var globals: GlobalOptions
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        _ = session
        let outcome = try await scanInventory(invocation)
        return try finishScan(invocation, outcome)
    }
}

struct InventoryListCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "按来源、范围、Agent、状态和查询过滤本次扫描结果。")
    @OptionGroup var globals: GlobalOptions
    @Option var kind: String?
    @Option var project: String?
    @Option var profile: String?
    @Option var source: String?
    @Option var status: String?
    @Option var query: String?
    var values: [String: String] {
        ["kind": kind, "project": project, "profile": profile, "source": source, "status": status, "query": query].compactMapValues { $0 }
    }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        _ = session
        let outcome = try await scanInventory(invocation)
        let filter = try inventoryFilter(invocation, profiles: outcome.snapshot.profiles)
        let assets = InventoryProjection.assets(snapshot: outcome.snapshot, index: outcome.index, filter: filter, duplicateIDs: outcome.index.duplicateAssetIDs)
        let rows = assets.map {
            InventoryAssetRow(id: $0.id, name: $0.name, kind: $0.kind.rawValue, summary: $0.summary, duplicate: outcome.index.duplicateAssetIDs.contains($0.id))
        }
        let lines = rows.map { "\($0.id)\t\($0.kind)\t\($0.name)\tduplicate=\($0.duplicate)" }
        return try finish(invocation, value: rows, text: lines.joined(separator: "\n"))
    }
}

struct InventoryShowCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "show", abstract: "显示一个本机资产的实例和入口。runtimeVerified 不是执行结果。")
    @OptionGroup var globals: GlobalOptions
    @Option var id: String?
    var values: [String: String] { ["id": id].compactMapValues { $0 } }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        _ = session
        let id = try flag(invocation, "id")
        let outcome = try await scanInventory(invocation)
        guard let asset = outcome.snapshot.assets.first(where: { $0.id == id }) else { throw CLIFailure.usage("inventory asset was not found") }
        let instances = (outcome.index.instancesByAsset[id] ?? []).map {
            InventoryInstanceRow(id: $0.id, source: $0.source, state: $0.state.rawValue, path: $0.entityURL.path, runtimeVerified: $0.runtimeVerified, runtimeVerifiedMeansExecution: false)
        }
        let exposures = (outcome.index.exposuresByAsset[id] ?? []).map {
            InventoryExposureRow(id: $0.id, path: $0.entryURL.path, visibility: $0.visibility.rawValue, projectId: $0.scope.projectID, linkTarget: $0.linkTarget)
        }
        let report = InventoryShowReport(id: asset.id, name: asset.name, kind: asset.kind.rawValue, summary: asset.summary, instances: instances, exposures: exposures)
        return try finish(invocation, value: report, text: "\(asset.name)\t\(asset.kind.rawValue)\nruntimeVerified 不是这次扫描执行了 Agent。")
    }
}

struct InventoryRootsCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "roots", abstract: "列出、追加读根、收回或授权。授权不会自动包含未点名的根。revoke --directory 按已记住的路径收回，不要求目录仍在。")
    @OptionGroup var globals: GlobalOptions
    @Option(help: "list、add、revoke 或 authorize。省略时为 list。") var action: String?
    @Option var directory: String?
    @Option var id: String?
    var values: [String: String] { ["action": action, "directory": directory, "id": id].compactMapValues { $0 } }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        _ = session
        switch optionalFlag(invocation, "action") ?? "list" {
        case "list": return try listRoots(invocation)
        case "add": return try mutateRoots(invocation) { state in
            InventoryConfigurationEditor.addReadRoot(&state, directory: try requireRealDirectory(try flag(invocation, "directory"), name: "--directory"))
        }
        case "revoke": return try revokeRoot(invocation)
        case "authorize": return try authorizeRoot(invocation)
        default: throw CLIFailure.usage("--action must be list, add, revoke, or authorize")
        }
    }
}

struct InventoryProfilesCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "profiles", abstract: "登记本机 Agent 配置目录。新增不会自动授权。set-version 只改已有配置的版本，并保留原授权。")
    @OptionGroup var globals: GlobalOptions
    @Option(help: "list、add、remove 或 set-version。省略时为 list。") var action: String?
    @Option var product: String?
    @Option var directory: String?
    @Option var label: String?
    @Option var version: String?
    @Option var id: String?
    @Flag(name: .customLong("clear-version")) var clearVersion = false
    var values: [String: String] {
        var result = ["action": action, "product": product, "directory": directory, "label": label, "version": version, "id": id].compactMapValues { $0 }
        if clearVersion { result["clear-version"] = "true" }
        return result
    }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        _ = session
        switch optionalFlag(invocation, "action") ?? "list" {
        case "list":
            let state = try loadInventoryState(invocation)
            let rows = state.profiles.map { ["id": $0.id, "product": $0.product.rawValue, "label": $0.label, "directory": $0.configurationRoot.path, "version": $0.version ?? ""] }
            return try finish(invocation, value: rows, text: rows.map { "\($0["id"] ?? "")\t\($0["product"] ?? "")\t\($0["version"] ?? "")\t\($0["directory"] ?? "")" }.joined(separator: "\n"))
        case "add":
            let raw = try flag(invocation, "product")
            guard let product = LocalAgentProduct(rawValue: raw) else { throw CLIFailure.usage("unknown inventory profile product \(raw)") }
            let directory = try requireRealDirectory(try flag(invocation, "directory"), name: "--directory")
            return try mutateInventory(invocation) { state in
                InventoryConfigurationEditor.addProfile(
                    &state, product: product, directory: directory, label: optionalFlag(invocation, "label"),
                    version: optionalFlag(invocation, "version"), home: try requireRuntime(invocation).paths.home, authorizeNewRoots: false
                )
            }
        case "remove":
            let id = try flag(invocation, "id")
            return try mutateInventory(invocation) { InventoryConfigurationEditor.removeProfile(&$0, id: id) }
        case "set-version":
            let id = try flag(invocation, "id")
            let clear = optionalFlag(invocation, "clear-version") != nil
            let version = optionalFlag(invocation, "version")
            if clear == (version != nil) { throw CLIFailure.usage("set-version needs --version or --clear-version") }
            return try mutateInventory(invocation) { state in
                guard state.profiles.contains(where: { $0.id == id }) else { throw CLIFailure.usage("unknown inventory profile") }
                InventoryConfigurationEditor.setProfileVersion(
                    &state, id: id, version: version, home: try requireRuntime(invocation).paths.home
                )
            }
        default:
            throw CLIFailure.usage("--action must be list, add, remove, or set-version")
        }
    }
}

struct InventoryProjectsCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "projects", abstract: "登记本机项目目录。新增不会自动授权。")
    @OptionGroup var globals: GlobalOptions
    @Option(help: "list、add 或 remove。省略时为 list。") var action: String?
    @Option var directory: String?
    @Option var id: String?
    var values: [String: String] { ["action": action, "directory": directory, "id": id].compactMapValues { $0 } }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        _ = session
        switch optionalFlag(invocation, "action") ?? "list" {
        case "list":
            let state = try loadInventoryState(invocation)
            let rows = state.projects.map { ["id": $0.id, "name": $0.name, "directory": $0.directory.path] }
            return try finish(invocation, value: rows, text: rows.map { "\($0["id"] ?? "")\t\($0["directory"] ?? "")" }.joined(separator: "\n"))
        case "add":
            let directory = try requireRealDirectory(try flag(invocation, "directory"), name: "--directory")
            return try mutateInventory(invocation) { state in
                InventoryConfigurationEditor.addProject(&state, directory: directory, home: try requireRuntime(invocation).paths.home, authorizeNewRoots: false)
            }
        case "remove":
            let id = try flag(invocation, "id")
            return try mutateInventory(invocation) { InventoryConfigurationEditor.removeProject(&$0, id: id) }
        default:
            throw CLIFailure.usage("--action must be list, add, or remove")
        }
    }
}

struct InventoryHistoryCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "history", abstract: "登记或移除历史清单。添加是一次明确授权，不会上传正文。移除按已记住的路径忘掉清单，不要求文件仍在。")
    @OptionGroup var globals: GlobalOptions
    @Option(help: "list、add 或 remove。省略时为 list。") var action: String?
    @Option var file: String?
    var values: [String: String] { ["action": action, "file": file].compactMapValues { $0 } }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        _ = session
        switch optionalFlag(invocation, "action") ?? "list" {
        case "list":
            let state = try loadInventoryState(invocation)
            let rows = state.historyManifestURLs.map(\.path)
            return try finish(invocation, value: rows, text: rows.joined(separator: "\n"))
        case "add":
            let file = try requireRealFile(try flag(invocation, "file"), name: "--file")
            return try mutateInventory(invocation) { InventoryConfigurationEditor.addHistoryManifest(&$0, file: file) }
        case "remove":
            let file = try rememberedInventoryURL(try flag(invocation, "file"), name: "--file", kind: .file)
            return try mutateInventory(invocation) { InventoryConfigurationEditor.removeHistoryManifest(&$0, file: file) }
        default:
            throw CLIFailure.usage("--action must be list, add, or remove")
        }
    }
}

private func scanInventory(_ invocation: Invocation) async throws -> InventoryScanOutcome {
    let state = try loadInventoryState(invocation)
    return await InventoryScanService.scan(home: try requireRuntime(invocation).paths.home, state: state)
}

private func finishScan(_ invocation: Invocation, _ outcome: InventoryScanOutcome) throws -> CLIResult {
    let report = InventoryScanReport(
        scanned: outcome.scanned,
        coverage: outcome.snapshot.roots.map { "\($0.rootID):\($0.coverage.rawValue)" },
        issueKinds: Array(Set(outcome.snapshot.issues.map(\.kind.rawValue))).sorted(),
        assetCount: outcome.snapshot.assets.count,
        instanceCount: outcome.snapshot.instances.count,
        exposureCount: outcome.snapshot.exposures.count,
        duplicateAssetIDs: outcome.index.duplicateAssetIDs.sorted(),
        authorizedRootCount: outcome.authorizedRootCount,
        uploaded: false, adopted: false, filesChanged: false, runtimeVerifiedMeansExecution: false
    )
    let text = """
    scanned: \(report.scanned)
    authorizedRootCount: \(report.authorizedRootCount)
    assets: \(report.assetCount)
    instances: \(report.instanceCount)
    exposures: \(report.exposureCount)
    issues: \(report.issueKinds.joined(separator: ","))
    readerVerified 只表示读取规则。runtimeVerified 不是这次扫描执行了 Agent。扫描没有上传、纳管或修改目录。
    """
    return try finish(invocation, value: report, text: text)
}

private func listRoots(_ invocation: Invocation) throws -> CLIResult {
    let state = try loadInventoryState(invocation)
    let rows = state.roots.map {
        InventoryRootRow(id: $0.id, profileID: $0.profileID, directory: $0.directory.path, format: $0.format.rawValue,
                         authorized: state.authorizedRootIDs.contains($0.id), readerVerified: $0.readerVerified, readerVerifiedMeansExecution: false)
    }
    let text = rows.map { "\($0.id)\tauthorized=\($0.authorized)\treaderVerified=\($0.readerVerified)\t\($0.directory)" }.joined(separator: "\n")
    return try finish(invocation, value: rows, text: text)
}

private func authorizeRoot(_ invocation: Invocation) throws -> CLIResult {
    let id = try flag(invocation, "id")
    return try mutateInventory(invocation) { state in
        guard state.roots.contains(where: { $0.id == id }) else { throw CLIFailure.usage("unknown inventory root") }
        var ids = state.authorizedRootIDs
        ids.insert(id)
        InventoryConfigurationEditor.authorize(&state, rootIDs: ids)
    }
}

private func revokeRoot(_ invocation: Invocation) throws -> CLIResult {
    let id = optionalFlag(invocation, "id")
    let directory = optionalFlag(invocation, "directory")
    if (id == nil) == (directory == nil) { throw CLIFailure.usage("revoke needs --id or --directory") }
    return try mutateInventory(invocation) { state in
        if let id {
            var ids = state.authorizedRootIDs
            ids.remove(id)
            InventoryConfigurationEditor.authorize(&state, rootIDs: ids)
        }
        if let directory {
            InventoryConfigurationEditor.revokeReadRoot(&state, directory: try rememberedInventoryURL(directory, name: "--directory", kind: .directory))
        }
    }
}

private func mutateRoots(_ invocation: Invocation, _ body: (inout InventoryEditableState) throws -> Void) throws -> CLIResult {
    try mutateInventory(invocation, body)
}

private func inventoryFilter(_ invocation: Invocation, profiles: [LocalAgentProfile]) throws -> InventoryViewFilter {
    let kind = optionalFlag(invocation, "kind") ?? "all"
    if kind != "all" && LocalAssetKind(rawValue: kind) == nil { throw CLIFailure.usage("--kind must be skill, command, rule, prompt, or all") }
    let status = optionalFlag(invocation, "status") ?? "all"
    let allowed = ["all", "issues", "stale", "duplicate", "present", "discoverable"]
    guard allowed.contains(status) else { throw CLIFailure.usage("--status must be \(allowed.joined(separator: ", "))") }
    return InventoryViewFilter(
        query: optionalFlag(invocation, "query") ?? "", kind: kind, project: optionalFlag(invocation, "project") ?? "all",
        profileID: optionalFlag(invocation, "profile"), source: optionalFlag(invocation, "source") ?? "all", status: status, profiles: profiles
    )
}

private func loadInventoryState(_ invocation: Invocation) throws -> InventoryEditableState {
    let runtime = try requireRuntime(invocation)
    do { return try InventoryConfigurationStore(file: runtime.paths.inventoryConfigurationFile).load(home: runtime.paths.home) }
    catch let error as InventoryConfigurationError { throw inventoryFailure(error) }
}

private func mutateInventory(_ invocation: Invocation, _ body: (inout InventoryEditableState) throws -> Void) throws -> CLIResult {
    let runtime = try requireRuntime(invocation)
    let store = InventoryConfigurationStore(file: runtime.paths.inventoryConfigurationFile)
    var authorized = 0
    var profiles = 0
    var projects = 0
    do {
        try store.mutate(home: runtime.paths.home) { state in
            try body(&state)
            authorized = state.authorizedRootIDs.count
            profiles = state.profiles.count
            projects = state.projects.count
        }
    } catch let error as InventoryConfigurationError {
        throw inventoryFailure(error)
    }
    let text = "authorized: \(authorized)\nprofiles: \(profiles)\nprojects: \(projects)"
    return try finish(invocation, value: ["authorizedRootCount": authorized, "profileCount": profiles, "projectCount": projects], text: text)
}

private func inventoryFailure(_ error: InventoryConfigurationError) -> CLIFailure {
    switch error {
    case .corrupt: return .usage("inventory configuration is corrupt")
    case .unsafe: return .usage("inventory configuration location is not a regular file")
    case .unreadable: return .usage("inventory configuration cannot be read")
    case let .unknownProduct(name): return .usage("unknown inventory profile product \(name)")
    }
}

private enum InventoryPathKind {
    case directory
    case file
}

/// Absolute path of a remembered inventory entry. The target may already be gone or inaccessible.
/// The path is not resolved through a symlink, so a different link cannot revoke another root.
private func rememberedInventoryURL(_ raw: String, name: String, kind: InventoryPathKind) throws -> URL {
    let path = try absolutePath(raw, name: name)
    switch kind {
    case .directory:
        return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    case .file:
        return URL(fileURLWithPath: path, isDirectory: false).standardizedFileURL
    }
}

private func requireRealDirectory(_ raw: String, name: String) throws -> URL {
    let path = try absolutePath(raw, name: name)
    var info = stat()
    guard lstat(path, &info) == 0 else { throw CLIFailure.usage("\(name) was not found") }
    let kind = mode_t(info.st_mode) & S_IFMT
    if kind == S_IFLNK { throw CLIFailure.usage("\(name) must be a real directory, not a symlink") }
    guard kind == S_IFDIR else { throw CLIFailure.usage("\(name) must be a directory") }
    return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
}

private func requireRealFile(_ raw: String, name: String) throws -> URL {
    let path = try absolutePath(raw, name: name)
    var info = stat()
    guard lstat(path, &info) == 0 else { throw CLIFailure.usage("\(name) was not found") }
    let kind = mode_t(info.st_mode) & S_IFMT
    if kind == S_IFLNK { throw CLIFailure.usage("\(name) must be a real file, not a symlink") }
    guard kind == S_IFREG else { throw CLIFailure.usage("\(name) must be a file") }
    return URL(fileURLWithPath: path, isDirectory: false).standardizedFileURL
}

private func absolutePath(_ raw: String, name: String) throws -> String {
    let path = (raw as NSString).expandingTildeInPath
    guard path.hasPrefix("/") else { throw CLIFailure.usage("\(name) must be an absolute path") }
    return path
}
