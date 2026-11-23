import AgentHubContract
import AgentHubCore
import Foundation

public enum AgentHubCLI {
    public static func run(
        arguments: [String],
        environment: [String: String],
        session: URLSession? = nil
    ) async -> CLIResult {
        if arguments.contains("--help") || arguments.contains("-h") || arguments == ["help"] {
            return renderHelp(code: 0)
        }
        if arguments.isEmpty {
            return renderHelp(code: 2)
        }
        let session = session ?? HubAPIClient.ephemeralSession()
        do {
            let invocation = try parseInvocation(arguments: arguments, environment: environment)
            return try await execute(invocation, session: session)
        } catch let failure as CLIFailure {
            let requestId = (try? parseInvocation(arguments: arguments, environment: environment))?.requestId
                ?? environment["AGENT_HUB_REQUEST_ID"]
                ?? "cli"
            return renderFailure(json: arguments.contains("--json"), requestId: requestId, failure: failure)
        } catch {
            return renderFailure(
                json: arguments.contains("--json"),
                requestId: environment["AGENT_HUB_REQUEST_ID"] ?? "cli",
                failure: .usage("command failed")
            )
        }
    }
}

private func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
    let client = HubAPIClient(baseURL: invocation.baseURL, bearerToken: invocation.token, session: session)
    switch invocation.command {
    case ["assets", "search"]:
        return try await searchAssets(invocation, client: client)
    case ["assets", "create"]:
        return try await createAsset(invocation, client: client)
    case ["bindings", "add"]:
        return try await addBinding(invocation, client: client)
    case ["deploy", "plan"]:
        return try await planDeployment(invocation, client: client)
    case ["deploy", "apply"]:
        return try await applyDeployment(invocation, client: client)
    case ["deploy", "status"]:
        return try await deploymentStatus(invocation, client: client)
    case ["auth", "login"]:
        return try await login(invocation, session: session)
    default:
        throw CLIFailure.usage("unknown command; run agent-hub --help")
    }
}

private func requireToken(_ invocation: Invocation) throws {
    if invocation.token == nil {
        throw CLIFailure.unauthenticated("a PAT is required; set AGENT_HUB_TOKEN or pass --token")
    }
}

private func finish<T: Encodable>(
    _ invocation: Invocation,
    value: T,
    text: String
) throws -> CLIResult {
    renderSuccess(json: invocation.json, requestId: invocation.requestId, data: try jsonValue(value), text: text)
}

private func searchAssets(_ invocation: Invocation, client: HubAPIClient) async throws -> CLIResult {
    try rejectUnknown(invocation, allowed: ["kind", "q", "cursor"])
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

private func createAsset(_ invocation: Invocation, client: HubAPIClient) async throws -> CLIResult {
    try rejectUnknown(invocation, allowed: ["kind", "slug", "title", "description", "source-name", "source-external-id"])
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

private func addBinding(_ invocation: Invocation, client: HubAPIClient) async throws -> CLIResult {
    try rejectUnknown(invocation, allowed: [
        "asset-id", "scope", "generation", "product", "surface", "native-entry", "project-id", "selector", "revision-id", "enabled",
    ])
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
    let text = """
    id: \(binding.id.raw)
    assetId: \(binding.assetId.raw)
    scope: \(binding.scope.raw)
    generation: \(binding.generation.raw)
    bound on the server; not deployed
    """
    return try finish(invocation, value: binding, text: text)
}

private func planDeployment(_ invocation: Invocation, client: HubAPIClient) async throws -> CLIResult {
    try rejectUnknown(invocation, allowed: [
        "device-id", "local-instance-id", "target-group-id", "local-mapping-generation", "root-identity-digest",
        "logical-root", "relative-path", "expected-kind", "discovered-readers",
    ])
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

private func applyDeployment(_ invocation: Invocation, client: HubAPIClient) async throws -> CLIResult {
    try rejectUnknown(invocation, allowed: ["plan-file"])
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
    // No profile is open. A begin acceptance or a fixture-shaped outcome is still not a deployment.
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

private func deploymentStatus(_ invocation: Invocation, client: HubAPIClient) async throws -> CLIResult {
    try rejectUnknown(invocation, allowed: ["device-id"])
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

private func login(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
    try rejectUnknown(invocation, allowed: ["display-name"])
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

private func rejectUnknown(_ invocation: Invocation, allowed: Set<String>) throws {
    let globals: Set<String> = ["base-url", "token", "request-id", "idempotency-key", "state-directory"]
    for name in invocation.flags.keys where !allowed.contains(name) && !globals.contains(name) {
        throw CLIFailure.usage("unexpected option --\(name)")
    }
}
