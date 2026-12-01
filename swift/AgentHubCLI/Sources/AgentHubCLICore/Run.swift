import AgentHubContract
import AgentHubCore
import Darwin
import Foundation

public enum AgentHubCLI {
    public static func run(
        arguments: [String],
        environment: [String: String],
        session: URLSession? = nil,
        diagnostics: any DiagnosticSink = OSLogDiagnosticSink(),
        pluginContext: PluginCLIContext? = nil,
        runtime: CLIRuntime? = nil
    ) async -> CLIResult {
        let start = ContinuousClock.now
        var diagnosticPhase = DiagnosticPhase.failed
        var diagnosticCode: DiagnosticErrorCode?
        var diagnosticRequestId: String?
        diagnostics.record(DiagnosticEvent(category: .cli, action: .command, phase: .started))
        defer {
            diagnostics.record(DiagnosticEvent(
                category: .cli, action: .command, phase: diagnosticPhase, errorCode: diagnosticCode,
                elapsedMilliseconds: DiagnosticEvent.elapsedMilliseconds(since: start), requestId: diagnosticRequestId
            ))
        }
        if arguments == ["--version"] {
            diagnosticPhase = .succeeded
            return CLIResult(code: 0, stdout: "agent-hub \(CLIVersion.current)\n", stderr: "")
        }
        if CLICompatibilityAdapter.requestsHelp(arguments) {
            diagnosticPhase = .succeeded
            return renderHelp(code: 0)
        }
        if arguments.isEmpty {
            diagnosticPhase = .refused
            diagnosticCode = .server(.VALIDATION)
            return renderHelp(code: 2)
        }
        let session = session ?? HubAPIClient.ephemeralSession()
        var parsed: Invocation?
        do {
            let activeRuntime = runtime ?? CLIRuntime.live(environment: environment)
            var invocation = try parseInvocation(arguments: arguments, environment: environment, runtime: activeRuntime)
            invocation.pluginContext = pluginContext
            invocation.environment = environment
            try applyConfiguredServiceURL(&invocation)
            if shouldAdoptPersistedHubCredential(invocation.command) {
                try await adoptPersistedHubCredential(&invocation)
            }
            parsed = invocation
            diagnosticRequestId = invocation.requestId
            let result = try await invocation.command.execute(invocation, session: session)
            diagnosticPhase = result.code == 0 ? .succeeded : .failed
            return result
        } catch let failure as CLIFailure {
            let requestId = parsed?.requestId ?? CLICompatibilityAdapter.failureRequestId(arguments: arguments, environment: environment)
            diagnosticRequestId = requestId
            diagnosticCode = .localOrServerCode(failure.errorCode)
            return renderFailure(json: arguments.contains("--json"), requestId: requestId, failure: failure)
        } catch {
            diagnosticCode = .classify(error)
            diagnosticPhase = diagnosticCode == .canceled ? .canceled : .failed
            diagnosticRequestId = parsed?.requestId ?? environment["AGENT_HUB_REQUEST_ID"]
            if let failure = mapPluginCommandFailure(error) {
                return renderFailure(json: parsed?.json ?? arguments.contains("--json"),
                    requestId: parsed?.requestId ?? "cli", failure: failure)
            }
            if let failure = mapTransportFailure(error) {
                let requestId = parsed?.requestId ?? CLICompatibilityAdapter.failureRequestId(arguments: arguments, environment: environment)
                return renderFailure(json: arguments.contains("--json"), requestId: requestId, failure: failure)
            }
            return renderFailure(
                json: arguments.contains("--json"),
                requestId: environment["AGENT_HUB_REQUEST_ID"] ?? "cli",
                failure: .usage("command failed")
            )
        }
    }
}

private func requireToken(_ invocation: Invocation) throws {
    if invocation.token == nil {
        throw CLIFailure.unauthenticated("a PAT is required; set AGENT_HUB_TOKEN or pass --token")
    }
}

func finish<T: Encodable>(
    _ invocation: Invocation,
    value: T,
    text: String
) throws -> CLIResult {
    renderSuccess(json: invocation.json, requestId: invocation.requestId, data: try jsonValue(value), text: text)
}

func searchAssets(_ invocation: Invocation, client: HubAPIClient) async throws -> CLIResult {
    try requireToken(invocation)
    let kind: String?
    if let raw = invocation.flags["kind"] {
        kind = try requireKind(raw)
    } else {
        kind = nil
    }
    if let cursor = invocation.flags["cursor"] { _ = try requireDecimal(cursor, name: "cursor") }
    let page: AssetPage
    do {
        page = try await client.listAssets(AssetListQuery(kind: kind, q: optionalFlag(invocation, "q"), cursor: optionalFlag(invocation, "cursor")))
    } catch let error as HubClientError {
        throw mapClientError(error, deploy: false)
    }
    var lines = ["\(page.items.count) assets"]
    for item in page.items {
        lines.append("\(item.id.raw)\t\(item.kind.raw)\t\(item.slug)\t\(item.title)")
    }
    if let cursor = page.nextCursor?.raw {
        lines.append("nextCursor: \(cursor)")
    }
    return try finish(invocation, value: page, text: lines.joined(separator: "\n"))
}

func getAsset(_ invocation: Invocation, client: HubAPIClient) async throws -> CLIResult {
    try requireToken(invocation)
    let id = try requireIdentifier(try flag(invocation, "id"), name: "id")
    let asset: Asset
    do {
        asset = try await client.asset(id: id)
    } catch let error as HubClientError {
        throw mapClientError(error, deploy: false)
    }
    return try finish(invocation, value: asset, text: "\(asset.id.raw)\t\(asset.kind.raw)\t\(asset.slug)\t\(asset.title)")
}

func updateAsset(_ invocation: Invocation, client: HubAPIClient) async throws -> CLIResult {
    try requireToken(invocation)
    let id = try requireIdentifier(try flag(invocation, "id"), name: "id")
    let slug = optionalFlag(invocation, "slug")
    let title = optionalFlag(invocation, "title")
    let description = optionalFlag(invocation, "description")
    if slug == nil && title == nil && description == nil && invocation.tags.isEmpty && !invocation.favorite {
        throw CLIFailure.usage("assets update needs at least one field")
    }
    let request = UpdateAssetRequest(
        slug: slug,
        title: title,
        description: description.map { .value($0) } ?? .unchanged,
        tags: invocation.tags.isEmpty ? nil : invocation.tags,
        favorite: invocation.favorite ? true : nil
    )
    let asset: Asset
    do {
        asset = try await client.updateAsset(id: id, request: request, idempotencyKey: invocation.idempotencyKey)
    } catch let error as HubClientError {
        throw mapClientError(error, deploy: false)
    }
    return try finish(invocation, value: asset, text: "\(asset.id.raw)\t\(asset.slug)\t\(asset.title)")
}

func removeBinding(_ invocation: Invocation, client: HubAPIClient) async throws -> CLIResult {
    try requireToken(invocation)
    let id = try requireIdentifier(try flag(invocation, "id"), name: "id")
    if let generation = optionalFlag(invocation, "generation") {
        return try await removeBindingIfGenerationMatches(invocation, client: client, id: id, generation: generation)
    }
    let binding: Binding
    do {
        binding = try await client.deleteBinding(id: id, idempotencyKey: invocation.idempotencyKey)
    } catch let error as HubClientError {
        throw mapClientError(error, deploy: false)
    }
    return try finish(invocation, value: binding, text: "\(binding.id.raw)\tgeneration \(binding.generation.raw)\n本机文件没有卸载。")
}

private struct ImportScanNode: Encodable {
    var logicalRoot: String
    var relativePath: String
    var kind: String
    var sha256: String?
}

private struct ImportScanReport: Encodable {
    var rootIdentityDigest: String
    var nodeCount: Int
    var nodes: [ImportScanNode]
}

func scanImport(_ invocation: Invocation) async throws -> CLIResult {
    let root = try flag(invocation, "root")
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: root, isDirectory: &isDirectory), isDirectory.boolValue else {
        throw CLIFailure.usage("import root is not a directory")
    }
    let url = URL(fileURLWithPath: root, isDirectory: true)
    let layout = DiscoveryLayout(projectRoot: url, homeRoot: url)
    let report: DiscoveryReport
    do {
        report = try AgentDiscovery(layout: layout).discover()
    } catch {
        throw CLIFailure.usage("import scan failed")
    }
    let body = ImportScanReport(
        rootIdentityDigest: report.rootIdentityDigest,
        nodeCount: report.nodes.count,
        nodes: report.nodes.map {
            ImportScanNode(logicalRoot: $0.logicalRoot, relativePath: $0.relativePath, kind: $0.kind, sha256: $0.sha256)
        }
    )
    return try finish(invocation, value: body, text: "\(body.nodeCount) nodes\nrootIdentityDigest: \(body.rootIdentityDigest)")
}

private struct ImportApplyReport: Encodable {
    var uploadId: String
    var jobId: String
    var jobType: String
    var jobStatus: String
    var deployed: Bool
}

func applyImport(_ invocation: Invocation, client: HubAPIClient) async throws -> CLIResult {
    let root = try flag(invocation, "root")
    let assetID = try requireIdentifier(try flag(invocation, "asset-id"), name: "asset-id")
    let contentPath = try flag(invocation, "content-file")
    let baseRevisionID: String?
    if let raw = optionalFlag(invocation, "base-revision") {
        baseRevisionID = try requireIdentifier(raw, name: "base-revision")
    } else {
        baseRevisionID = nil
    }
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: root, isDirectory: &isDirectory), isDirectory.boolValue else {
        throw CLIFailure.usage("import root is not a directory")
    }
    let content = try readImportContent(at: contentPath)
    let rootURL = URL(fileURLWithPath: root, isDirectory: true)
    let layout = DiscoveryLayout(projectRoot: rootURL, homeRoot: rootURL)
    let report: DiscoveryReport
    do {
        report = try AgentDiscovery(layout: layout).discover()
    } catch {
        throw CLIFailure.usage("import scan failed")
    }
    let files = try discoveredFiles(report: report, layout: layout, root: rootURL)
    let archive: Data
    do {
        archive = try UstarArchive.encode(files: files)
    } catch let error as UstarArchive.ArchiveError {
        switch error {
        case .empty: throw CLIFailure.usage("import apply found no files")
        case .tooManyFiles: throw CLIFailure.usage("import apply found too many files")
        case let .nameTooLong(path): throw CLIFailure.usage("import path is too long: \(path)")
        }
    }
    guard archive.count <= 32 * 1024 * 1024 else {
        throw CLIFailure.usage("import archive is too large")
    }
    try requireToken(invocation)
    let created: CreateUploadResponse
    let job: Job
    do {
        created = try await client.createUpload(
            CreateUploadRequest(
                assetId: assetID,
                baseRevisionId: baseRevisionID,
                contentDigest: HubDigest.sha256Hex(archive),
                byteLength: archive.count,
                fileCount: files.count,
                content: content
            ),
            idempotencyKey: invocation.idempotencyKey
        )
        try await client.putUploadBytes(archive, to: created.put.url)
        job = try await client.finalizeUpload(
            id: created.upload.id.raw,
            idempotencyKey: invocation.idempotencyKey + ":finalize"
        )
    } catch let error as HubClientError {
        throw mapClientError(error, deploy: false)
    }
    let body = ImportApplyReport(
        uploadId: created.upload.id.raw,
        jobId: job.id.raw,
        jobType: job.type.raw,
        jobStatus: job.status.raw,
        deployed: false
    )
    return try finish(
        invocation,
        value: body,
        text: "upload \(body.uploadId)\njob \(body.jobId) \(body.jobType) \(body.jobStatus)\nnot deployed"
    )
}

private func readImportContent(at path: String) throws -> JSONValue {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else {
        throw CLIFailure.usage("content file is missing")
    }
    let data: Data
    do {
        data = try Data(contentsOf: URL(fileURLWithPath: path))
    } catch {
        throw CLIFailure.usage("content file is missing")
    }
    do {
        return try JSONDecoder().decode(JSONValue.self, from: data)
    } catch {
        throw CLIFailure.usage("content file is not JSON")
    }
}

private func discoveredFiles(report: DiscoveryReport, layout: DiscoveryLayout, root: URL) throws -> [UstarArchive.File] {
    var digests: [String: String] = [:]
    var files: [UstarArchive.File] = []
    for node in report.nodes where node.kind == "file" {
        guard let logicalRoot = LogicalRoot(rawValue: node.logicalRoot) else {
            throw CLIFailure.usage("import logical root is unknown")
        }
        if let previous = digests[node.relativePath] {
            if previous != node.sha256 {
                throw CLIFailure.usage("import path has conflicting digests")
            }
            continue
        }
        digests[node.relativePath] = node.sha256
        let name = Data(node.relativePath.utf8)
        guard !name.isEmpty, name.count <= 100 else {
            throw CLIFailure.usage("import path is too long")
        }
        let fileURL = layout.anchorDirectory(for: logicalRoot).appending(path: node.relativePath)
        let bytes = try readRegularFile(at: fileURL, under: root)
        files.append(UstarArchive.File(path: node.relativePath, bytes: bytes))
    }
    if files.isEmpty { throw CLIFailure.usage("import apply found no files") }
    if files.count > UstarArchive.maxFiles { throw CLIFailure.usage("import apply found too many files") }
    return files
}

private func readRegularFile(at url: URL, under root: URL) throws -> Data {
    let rootPath = root.standardizedFileURL.path
    let path = url.standardizedFileURL.path
    let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
    guard path == rootPath || path.hasPrefix(prefix) else {
        throw CLIFailure.usage("import file escapes the selected root")
    }
    let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    if fd < 0 { throw CLIFailure.usage("import file is not a regular file") }
    defer { _ = Darwin.close(fd) }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 65_536)
    while true {
        let count = Darwin.read(fd, &buffer, buffer.count)
        if count == 0 { break }
        if count < 0 { throw CLIFailure.usage("import file could not be read") }
        data.append(buffer, count: count)
    }
    return data
}

func createAsset(_ invocation: Invocation, client: HubAPIClient) async throws -> CLIResult {
    let externalId = optionalFlag(invocation, "source-external-id")
    let sourceName = optionalFlag(invocation, "source-name")
    if externalId != nil && sourceName == nil {
        throw CLIFailure.usage("--source-external-id requires --source-name")
    }
    let request = CreateAssetRequest(
        kind: try requireKind(try flag(invocation, "kind")),
        slug: try requireSlug(try flag(invocation, "slug")),
        title: try flag(invocation, "title"),
        description: optionalFlag(invocation, "description"),
        tags: invocation.tags,
        favorite: invocation.favorite,
        source: sourceName.map { AssetSourceBody(name: $0, externalId: externalId) }
    )
    try requireToken(invocation)
    let asset: Asset
    do {
        asset = try await client.createAsset(request, idempotencyKey: invocation.idempotencyKey)
    } catch let error as HubClientError {
        throw mapClientError(error, deploy: false)
    }
    let text = """
    id: \(asset.id.raw)
    kind: \(asset.kind.raw)
    slug: \(asset.slug)
    title: \(asset.title)
    saved on the server; not deployed
    """
    return try finish(invocation, value: asset, text: text)
}

func addBinding(_ invocation: Invocation, client: HubAPIClient) async throws -> CLIResult {
    let scope = try requireScope(try flag(invocation, "scope"), name: "scope")
    let projectId: String?
    if let raw = optionalFlag(invocation, "project-id") {
        projectId = try requireIdentifier(raw, name: "project-id")
    } else {
        projectId = nil
    }
    if scope == "project" && projectId == nil { throw CLIFailure.usage("project scope requires --project-id") }
    if scope == "user" && projectId != nil { throw CLIFailure.usage("user scope does not take --project-id") }
    let selector = optionalFlag(invocation, "selector") ?? "followLatest"
    guard selector == "pinned" || selector == "followLatest" else {
        throw CLIFailure.usage("selector must be pinned or followLatest")
    }
    let revisionId: String?
    if let raw = optionalFlag(invocation, "revision-id") {
        revisionId = try requireIdentifier(raw, name: "revision-id")
    } else {
        revisionId = nil
    }
    if selector == "pinned" && revisionId == nil { throw CLIFailure.usage("pinned selector requires --revision-id") }
    if selector == "followLatest" && revisionId != nil { throw CLIFailure.usage("followLatest selector does not take --revision-id") }
    let enabled = try parseEnabled(optionalFlag(invocation, "enabled"))
    try requireToken(invocation)
    let request = BindingCreateRequest(
        assetId: try requireIdentifier(try flag(invocation, "asset-id"), name: "asset-id"),
        scope: scope,
        projectId: projectId,
        targets: [
            BindingTargetBody(
                product: try requireProduct(try flag(invocation, "product")),
                surface: try requireScope(try flag(invocation, "surface"), name: "surface"),
                nativeEntry: try flag(invocation, "native-entry")
            ),
        ],
        revisionSelector: RevisionSelectorBody(kind: selector, revisionId: revisionId),
        enabled: enabled,
        generation: try requireDecimal(try flag(invocation, "generation"), name: "generation"),
        requiredSemantics: nil
    )
    let binding: Binding
    do {
        binding = try await client.createBinding(request, idempotencyKey: invocation.idempotencyKey)
    } catch let error as HubClientError {
        throw mapClientError(error, deploy: false)
    }
    if invocation.flags["subscribe-this-device"] == "true" {
        return try await subscribeCreatedBinding(invocation, client: client, binding: binding)
    }
    let text = """
    id: \(binding.id.raw)
    assetId: \(binding.assetId.raw)
    scope: \(binding.scope.raw)
    generation: \(binding.generation.raw)
    bound on the server; not deployed
    """
    return try finish(invocation, value: binding, text: text)
}

func planDeployment(_ invocation: Invocation, client: HubAPIClient) async throws -> CLIResult {
    let relativePath = try flag(invocation, "relative-path")
    if relativePath.hasPrefix("/") || relativePath.contains("..") || relativePath.contains("\0") {
        throw CLIFailure.usage("relative-path must stay inside the logical root")
    }
    let readers = (invocation.flags["discovered-readers"] ?? "")
        .split(separator: ",")
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
    let request = CreateDeploymentPlanBody(
        deviceId: try requireIdentifier(try flag(invocation, "device-id"), name: "device-id"),
        localInstanceId: try requireIdentifier(try flag(invocation, "local-instance-id"), name: "local-instance-id"),
        targetGroupId: try requireTargetGroup(try flag(invocation, "target-group-id")),
        logicalPath: LogicalPathBody(root: try flag(invocation, "logical-root"), relativePath: relativePath),
        expectedExistingState: ExpectedExistingStateBody(
            kind: invocation.flags["expected-kind"] ?? "absent",
            digest: nil,
            identity: nil,
            mode: nil,
            linkTarget: nil
        ),
        localMappingGeneration: try requireDecimal(try flag(invocation, "local-mapping-generation"), name: "local-mapping-generation"),
        rootIdentityDigest: try requireDigest(try flag(invocation, "root-identity-digest"), name: "root-identity-digest"),
        discoveredReaders: readers
    )
    try requireToken(invocation)
    let plan: DeploymentPlan
    do {
        plan = try await client.createDeploymentPlan(request, idempotencyKey: invocation.idempotencyKey)
    } catch let error as HubClientError {
        throw mapClientError(error, deploy: true)
    }
    let text = """
    id: \(plan.id.raw)
    operations: \(plan.operations.count)
    diagnostics: \(plan.diagnostics.count)
    planned; not deployed
    """
    return try finish(invocation, value: plan, text: text)
}

func applyDeployment(_ invocation: Invocation, client: HubAPIClient) async throws -> CLIResult {
    let bytes = try readPlanFile(try flag(invocation, "plan-file"))
    let plan = try loadPlan(from: bytes)
    if invocation.token != nil {
        let body = beginBody(plan)
        do {
            _ = try await client.beginDeployment(planId: plan.id.raw, request: body, idempotencyKey: invocation.idempotencyKey)
        } catch let error as HubClientError {
            throw mapClientError(error, deploy: true)
        }
    }
    let outcome = DeploymentCore(stateDirectory: invocation.stateDirectory).apply(
        plan: plan,
        context: DeploymentContext(
            layout: DiscoveryLayout(
                projectRoot: invocation.stateDirectory.appendingPathComponent("project", isDirectory: true),
                homeRoot: invocation.stateDirectory.appendingPathComponent("home", isDirectory: true)
            ),
            begin: .preconditionFailed(CompilerGate.productRefusal),
            now: Date()
        )
    )
    // This entry has no payload, so an open skill profile still does not write agent directories.
    if !CompilerGate.deployableProfiles.isEmpty && outcome.profileDeployable && outcome.code == nil {
        let summary = ApplySummary(status: outcome.status, profileDeployable: true, filesWritten: outcome.filesWritten.count)
        let text = """
        status: \(outcome.status)
        profileDeployable: true
        filesWritten: \(outcome.filesWritten.count)
        """
        return try finish(invocation, value: summary, text: text)
    }
    throw refusedByGate(outcome)
}

private struct ApplySummary: Encodable {
    var status: String
    var profileDeployable: Bool
    var filesWritten: Int
}

func deploymentStatus(_ invocation: Invocation, client: HubAPIClient) async throws -> CLIResult {
    let deviceId = try requireIdentifier(try flag(invocation, "device-id"), name: "device-id")
    try requireToken(invocation)
    let state: DesiredState
    do {
        state = try await client.desiredState(deviceId: deviceId)
    } catch let error as HubClientError {
        throw mapClientError(error, deploy: true)
    }
    let text = """
    deviceId: \(state.deviceId.raw)
    cursor: \(state.cursor.raw)
    bindings: \(state.bindings.count)
    subscriptions: \(state.subscriptions.count)
    deviceProjects: \(state.deviceProjects.count)
    agentProfiles: \(state.agentProfiles.count)
    artifacts: \(state.artifacts.count)
    desired state; not a local deployment
    """
    return try finish(invocation, value: state, text: text)
}

private struct IssuedSession: Encodable {
    var token: String
}

func login(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
    if invocation.password.isEmpty {
        throw CLIFailure.unauthenticated("AGENT_HUB_PASSWORD is not set")
    }
    let displayName = (optionalFlag(invocation, "display-name") ?? invocation.displayNameFromEnvironment)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    if displayName.isEmpty {
        throw CLIFailure.usage("display name is required via --display-name or AGENT_HUB_DISPLAY_NAME")
    }
    let anonymous = HubAPIClient(baseURL: invocation.baseURL, bearerToken: nil, session: session)
    let response: LoginResponse
    do {
        response = try await anonymous.login(LoginRequest(displayName: displayName, password: invocation.password))
    } catch let error as HubClientError {
        throw mapClientError(error, deploy: false)
    }
    let text = """
    session token issued
    not a device PAT
    not deployed
    token: \(response.token)
    """
    return try finish(invocation, value: IssuedSession(token: response.token), text: text)
}

private func beginBody(_ plan: DeploymentPlan) -> BeginDeploymentBody {
    func refs(_ items: [GenerationRef]) -> [GenerationRefBody] {
        items.map { GenerationRefBody(id: $0.id.raw, generation: $0.generation.raw) }
    }
    return BeginDeploymentBody(
        planDigest: plan.planDigest.raw,
        ownerSetDigest: plan.ownerSetDigest.raw,
        generations: GenerationSnapshotBody(
            bindings: refs(plan.generations.bindings),
            subscriptions: refs(plan.generations.subscriptions),
            deviceProjects: refs(plan.generations.deviceProjects),
            agentProfiles: refs(plan.generations.agentProfiles)
        ),
        localMappingGeneration: plan.localMappingGeneration.raw,
        rootIdentityDigest: plan.rootIdentityDigest.raw,
        ownershipBaseline: nil,
        transactionPreimage: nil
    )
}

private func refusedByGate(_ outcome: DeploymentOutcome) -> CLIFailure {
    let code = CompilerGate.deployableProfiles.isEmpty ? "PRECONDITION_FAILED" : (outcome.code ?? "PRECONDITION_FAILED")
    let message = outcome.message.isEmpty ? CompilerGate.productRefusal : outcome.message
    return CLIFailure(
        exitCode: processExitCode(forServerCode: code, fallback: 7),
        errorCode: code,
        message: message,
        details: .object([
            "status": .string(outcome.status),
            "profileDeployable": .bool(false),
            "filesWritten": .number(Double(outcome.filesWritten.count)),
            "deployed": .bool(false),
        ])
    )
}

private func parseEnabled(_ value: String?) throws -> Bool {
    switch value {
    case nil, "true":
        return true
    case "false":
        return false
    default:
        throw CLIFailure.usage("--enabled must be true or false")
    }
}
