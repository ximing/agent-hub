import AgentHubContract
import AgentHubCore
import ArgumentParser
import Foundation

struct ProjectsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "projects",
        abstract: "项目列表、创建，以及本机目录映射。映射请求不携带绝对路径。",
        subcommands: [
            ProjectsListCommand.self, ProjectsCreateCommand.self, ProjectsMapCommand.self, ProjectsMappingsCommand.self,
        ]
    )
}

struct ProjectRow: Encodable {
    var id: String
    var name: String
    var repositoryHint: String?
}

struct ProjectListReport: Encodable {
    var projects: [ProjectRow]
    var nextCursor: String?
}

struct ProjectsListCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "读取一页项目。不会自动翻页。")
    @OptionGroup var globals: GlobalOptions
    @Option(help: "十进制游标。") var cursor: String?
    var values: [String: String] { ["cursor": cursor].compactMapValues { $0 } }

    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        if let cursor { _ = try requireDecimal(cursor, name: "cursor") }
        let client = try await cliHubClient(invocation, session: session)
        let page: ProjectPage
        do {
            page = try await client.listProjects(cursor: optionalFlag(invocation, "cursor"))
        } catch let error as HubClientError {
            throw mapClientError(error, deploy: false)
        }
        let rows = page.items.map { ProjectRow(id: $0.id.raw, name: $0.name, repositoryHint: $0.repositoryHint) }
        var lines = rows.map { "\($0.id)\t\($0.name)" }
        if let next = page.nextCursor?.raw { lines.append("nextCursor: \(next)") }
        return try finish(invocation, value: ProjectListReport(projects: rows, nextCursor: page.nextCursor?.raw), text: lines.joined(separator: "\n"))
    }
}

struct ProjectsCreateCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "create", abstract: "创建项目。这不是安装。")
    @OptionGroup var globals: GlobalOptions
    @Option(help: "项目名称。") var name: String?
    @Option(name: .customLong("repository-hint"), help: "可选仓库提示。") var repositoryHint: String?
    var values: [String: String] { ["name": name, "repository-hint": repositoryHint].compactMapValues { $0 } }

    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let name = try flag(invocation, "name").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw CLIFailure.usage("--name is required") }
        let hint = optionalFlag(invocation, "repository-hint")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let client = try await cliHubClient(invocation, session: session)
        let project: Project
        do {
            project = try await client.createProject(
                CreateProjectRequest(name: name, repositoryHint: hint?.isEmpty == true ? nil : hint),
                idempotencyKey: invocation.idempotencyKey
            )
        } catch let error as HubClientError {
            throw mapClientError(error, deploy: false)
        }
        let row = ProjectRow(id: project.id.raw, name: project.name, repositoryHint: project.repositoryHint)
        return try finish(invocation, value: row, text: "\(row.id)\t\(row.name)")
    }
}

struct MapReport: Encodable {
    var serverSaved: Bool
    var localSaved: Bool
    var deviceProjectId: String
    var projectId: String
    var localInstanceId: String
    var generation: String
    var directoryPath: String
}

struct ProjectsMapCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "map", abstract: "先保存服务端映射，再把目录记在本机。请求体没有路径。")
    @OptionGroup var globals: GlobalOptions
    @Option(name: .customLong("project-id"), help: "项目 UUID。") var projectId: String?
    @Option(help: "本机绝对目录。只写在这台 Mac 上。") var directory: String?
    var values: [String: String] { ["project-id": projectId, "directory": directory].compactMapValues { $0 } }

    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let projectID = try requireIdentifier(try flag(invocation, "project-id"), name: "project-id")
        let directoryPath = try requireMappedDirectory(try flag(invocation, "directory"))
        let client = try await cliHubClient(invocation, session: session)
        let deviceID = try await requireLedgerDevice(invocation, client: client)
        let store = try projectMappingStore(invocation)
        let existing: LocalCheckout?
        do {
            existing = try store.checkout(projectID: projectID)
        } catch {
            throw checkoutReadFailure(error)
        }
        let serverGeneration: String?
        if let existing {
            let desired: DesiredState
            do {
                desired = try await client.desiredState(deviceId: deviceID)
            } catch let error as HubClientError {
                throw mapClientError(error, deploy: false)
            }
            guard let generation = ProjectMapping.generation(forDeviceProject: existing.deviceProjectID, in: desired.deviceProjects) else {
                throw CLIFailure.usage("服务端没有返回这个映射的 generation，不会改用 0。")
            }
            serverGeneration = generation
        } else {
            serverGeneration = nil
        }
        let identity = ProjectMapping.identity(existing: existing, serverGeneration: serverGeneration)
        let request = ProjectMapping.request(deviceID: deviceID, projectID: projectID, identity: identity)
        let mapping: DeviceProject
        do {
            mapping = try await client.putDeviceProject(id: identity.deviceProjectID, request: request, idempotencyKey: invocation.idempotencyKey)
        } catch let error as HubClientError {
            throw mapClientError(error, deploy: false)
        }
        let report = MapReport(
            serverSaved: true, localSaved: true, deviceProjectId: mapping.id.raw, projectId: mapping.projectId.raw,
            localInstanceId: mapping.localInstanceId.raw, generation: mapping.generation.raw, directoryPath: directoryPath
        )
        do {
            try store.remember(ProjectMapping.checkout(from: mapping, directoryPath: directoryPath))
        } catch {
            throw CLIFailure(
                exitCode: 5, errorCode: "LOCAL_STORE", message: "映射已保存，但这台 Mac 没有记下目录。",
                details: (try? jsonValue(MapReport(
                    serverSaved: true, localSaved: false, deviceProjectId: report.deviceProjectId, projectId: report.projectId,
                    localInstanceId: report.localInstanceId, generation: report.generation, directoryPath: directoryPath
                ))) ?? .null
            )
        }
        let text = """
        serverSaved: true
        localSaved: true
        deviceProjectId: \(report.deviceProjectId)
        directoryPath: \(directoryPath)
        generation: \(report.generation)
        """
        return try finish(invocation, value: report, text: text)
    }
}

struct MappingRow: Encodable {
    var deviceProjectId: String
    var projectId: String
    var localInstanceId: String
    var directoryPath: String
}

struct ProjectsMappingsCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "mappings", abstract: "只读取本机目录记录。不访问服务端。")
    @OptionGroup var globals: GlobalOptions
    var values: [String: String] { [:] }

    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        _ = session
        let store = try projectMappingStore(invocation)
        let rows: [MappingRow]
        do {
            rows = try store.checkouts().map {
                MappingRow(deviceProjectId: $0.deviceProjectID, projectId: $0.projectID, localInstanceId: $0.localInstanceID, directoryPath: $0.directoryPath)
            }
        } catch {
            throw checkoutReadFailure(error)
        }
        let text = rows.map { "\($0.projectId)\t\($0.deviceProjectId)\t\($0.directoryPath)" }.joined(separator: "\n")
        return try finish(invocation, value: rows, text: text)
    }
}

struct ProfileRow: Encodable {
    var id: String
    var product: String
    var surface: String
    var version: String
    var runtimeVerified: Bool
    var verifiedByCommand: Bool
}

struct DevicesProfilesCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "profiles", abstract: "读取期望状态里的 profile。这条命令没有运行 Agent。")
    @OptionGroup var globals: GlobalOptions
    var values: [String: String] { [:] }

    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let client = try await cliHubClient(invocation, session: session)
        let deviceID = try await requireLedgerDevice(invocation, client: client)
        let desired: DesiredState
        do { desired = try await client.desiredState(deviceId: deviceID) } catch let error as HubClientError { throw mapClientError(error, deploy: false) }
        let rows = desired.agentProfiles.map {
            ProfileRow(id: $0.id.raw, product: $0.product.raw, surface: $0.surface, version: $0.version, runtimeVerified: $0.runtimeVerified, verifiedByCommand: false)
        }
        var lines = ["这条命令没有运行 Agent。runtimeVerified 是服务端原值。"]
        lines.append(contentsOf: rows.map { "\($0.id)\t\($0.product)\truntimeVerified=\($0.runtimeVerified)\tverifiedByCommand=false" })
        return try finish(invocation, value: rows, text: lines.joined(separator: "\n"))
    }
}

struct ProfilePutReport: Encodable {
    var id: String
    var requestedRuntimeVerified: Bool
    var runtimeVerified: Bool
    var verifiedByCommand: Bool
    var generation: String
}

struct DevicesProfilePutCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "profile-put", abstract: "写入 profile。省略 runtimeVerified 时发送 false，成功也不表示运行过 Agent。")
    @OptionGroup var globals: GlobalOptions
    @Option(name: .customLong("profile-id")) var profileId: String?
    @Option var product: String?
    @Option var surface: String?
    @Option var version: String?
    @Option(name: .customLong("adapter-version")) var adapterVersion: String?
    @Option var support: String?
    @Option(name: .customLong("runtime-verified"), help: "true 或 false。省略为 false。") var runtimeVerified: String?
    @Option(name: .customLong("base-generation"), help: "省略时从 desired-state 读取，找不到才用 0。") var baseGeneration: String?
    @Option(name: .customLong("evidence-kind")) var evidenceKind: String?
    @Option(name: .customLong("evidence-ref")) var evidenceRef: String?
    @Option(name: .customLong("evidence-note")) var evidenceNote: String?
    @Option(name: .customLong("capabilities-digest")) var capabilitiesDigest: String?
    var values: [String: String] {
        ["profile-id": profileId, "product": product, "surface": surface, "version": version,
         "adapter-version": adapterVersion, "support": support, "runtime-verified": runtimeVerified,
         "base-generation": baseGeneration, "evidence-kind": evidenceKind, "evidence-ref": evidenceRef,
         "evidence-note": evidenceNote, "capabilities-digest": capabilitiesDigest].compactMapValues { $0 }
    }

    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let profileID = try requireIdentifier(try flag(invocation, "profile-id"), name: "profile-id")
        let product = try requireProduct(try flag(invocation, "product"))
        let surface = try logicalLabel(try flag(invocation, "surface"), name: "surface")
        let version = try flag(invocation, "version")
        let adapterVersion = try flag(invocation, "adapter-version")
        let support = try flag(invocation, "support")
        guard !version.isEmpty, !adapterVersion.isEmpty, !support.isEmpty else {
            throw CLIFailure.usage("version, adapter-version, and support are required")
        }
        let requested = try parseOptionalBool(optionalFlag(invocation, "runtime-verified"), name: "runtime-verified") ?? false
        let digest = try optionalFlag(invocation, "capabilities-digest").map { try requireDigest($0, name: "capabilities-digest") }
        let evidence = try profileEvidence(invocation)
        let client = try await cliHubClient(invocation, session: session)
        let deviceID = try await requireLedgerDevice(invocation, client: client)
        let baseGeneration: String
        if let explicit = optionalFlag(invocation, "base-generation") {
            baseGeneration = try requireDecimal(explicit, name: "base-generation")
        } else {
            let desired: DesiredState
            do { desired = try await client.desiredState(deviceId: deviceID) } catch let error as HubClientError { throw mapClientError(error, deploy: false) }
            let existing = desired.agentProfiles.first { $0.id.raw == profileID }?.generation.raw
            baseGeneration = AgentProfileWrite.baseGeneration(existing: existing)
        }
        let request = AgentProfileWrite.request(
            baseGeneration: baseGeneration, product: product, surface: surface, version: version, adapterVersion: adapterVersion,
            support: support, evidence: evidence, runtimeVerified: requested, capabilitiesDigest: digest
        )
        let profile: AgentProfile
        do {
            profile = try await client.putAgentProfile(deviceId: deviceID, profileId: profileID, request: request, idempotencyKey: invocation.idempotencyKey)
        } catch let error as HubClientError {
            throw mapClientError(error, deploy: false)
        }
        let report = ProfilePutReport(
            id: profile.id.raw, requestedRuntimeVerified: requested, runtimeVerified: profile.runtimeVerified,
            verifiedByCommand: false, generation: profile.generation.raw
        )
        let text = """
        id: \(report.id)
        requestedRuntimeVerified: \(requested)
        runtimeVerified: \(profile.runtimeVerified)
        verifiedByCommand: false
        这条命令没有运行 Agent。
        """
        return try finish(invocation, value: report, text: text)
    }
}

struct DesiredStateReport: Encodable {
    var deviceId: String
    var cursor: String
    var bindingCount: Int
    var subscriptionCount: Int
    var deviceProjectCount: Int
    var agentProfileCount: Int
    var artifactCount: Int
    var installed: Bool
    var deployStatus: Bool
}

struct DevicesDesiredStateCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "desired-state", abstract: "读取期望状态。不是部署结果，也不是安装。")
    @OptionGroup var globals: GlobalOptions
    var values: [String: String] { [:] }

    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let client = try await cliHubClient(invocation, session: session)
        let deviceID = try await requireLedgerDevice(invocation, client: client)
        let desired: DesiredState
        do { desired = try await client.desiredState(deviceId: deviceID) } catch let error as HubClientError { throw mapClientError(error, deploy: false) }
        let report = DesiredStateReport(
            deviceId: desired.deviceId.raw, cursor: desired.cursor.raw, bindingCount: desired.bindings.count,
            subscriptionCount: desired.subscriptions.count, deviceProjectCount: desired.deviceProjects.count,
            agentProfileCount: desired.agentProfiles.count, artifactCount: desired.artifacts.count,
            installed: false, deployStatus: false
        )
        let text = """
        deviceId: \(report.deviceId)
        cursor: \(report.cursor)
        这是一次读取，不是部署状态，也不是安装。
        """
        return try finish(invocation, value: report, text: text)
    }
}

func cliHubClient(_ invocation: Invocation, session: URLSession) async throws -> HubAPIClient {
    let serviceURL = try resolveCLIServiceURL(invocation)
    let token = try await resolvedHubToken(invocation, serviceURL: serviceURL)
    guard let runtime = invocation.runtime else { throw CLIFailure.usage("CLI runtime is not configured") }
    return runtime.makeClient(serviceURL, token, session)
}

func projectMappingStore(_ invocation: Invocation) throws -> LocalCheckoutStore {
    LocalCheckoutStore(directory: try requireRuntime(invocation).paths.projectMappingDirectory)
}

func requireLedgerDevice(_ invocation: Invocation, client: HubAPIClient) async throws -> String {
    let profile: Me
    do { profile = try await client.me() } catch let error as HubClientError { throw mapClientError(error, deploy: false) }
    let serviceURL = try resolveCLIServiceURL(invocation)
    let runtime = try requireRuntime(invocation)
    let ledger: String?
    do {
        ledger = try LocalInstallationStore(directory: runtime.paths.deviceLedgerDirectory)
            .deviceID(serviceURL: serviceURL.absoluteString, accountID: profile.account.id.raw)
    } catch {
        throw CLIFailure.usage("本机设备台账无法读取。")
    }
    guard let ledger else {
        throw CLIFailure.usage("这台 Mac 还没有设备台账。先 devices register。这不会读取 App 的登录。")
    }
    guard profile.devices.contains(where: { $0.id.raw == ledger }) else {
        throw CLIFailure.usage("台账里的设备不在这个账户的设备列表中。用 devices register 按服务和账户复用，不能按名称猜测。")
    }
    return ledger
}

func checkoutReadFailure(_ error: Error) -> CLIFailure {
    if let error = error as? LocalCheckoutStore.StoreError, error == .unsafe {
        return CLIFailure.usage("本机目录记录不是普通文件，已保留原样。")
    }
    return CLIFailure.usage("本机目录记录无法读取。")
}

func requireMappedDirectory(_ raw: String) throws -> String {
    let path = (raw as NSString).expandingTildeInPath
    guard path.hasPrefix("/") else { throw CLIFailure.usage("--directory must be an absolute path") }
    var isDirectory = ObjCBool(false)
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
        throw CLIFailure.usage("--directory must be an existing directory")
    }
    return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
}

func logicalLabel(_ value: String, name: String) throws -> String {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty || trimmed.contains("/") || trimmed.contains("\\") || trimmed.contains("\0") {
        throw CLIFailure.usage("\(name) must be a logical label, not a path")
    }
    return trimmed
}

func parseOptionalBool(_ value: String?, name: String) throws -> Bool? {
    switch value {
    case nil: return nil
    case "true": return true
    case "false": return false
    default: throw CLIFailure.usage("--\(name) must be true or false")
    }
}

func profileEvidence(_ invocation: Invocation) throws -> [ProfileEvidenceBody] {
    let kind = optionalFlag(invocation, "evidence-kind")
    let ref = optionalFlag(invocation, "evidence-ref")
    let note = optionalFlag(invocation, "evidence-note")
    if kind == nil && ref == nil && note == nil { return [] }
    guard let kind else { throw CLIFailure.usage("--evidence-kind is required when evidence is set") }
    return [ProfileEvidenceBody(kind: kind, ref: ref, note: note)]
}
