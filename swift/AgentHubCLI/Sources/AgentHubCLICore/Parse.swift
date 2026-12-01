import AgentHubContract
import AgentHubCore
import ArgumentParser
import Foundation

struct Invocation: Sendable {
    var json: Bool
    var baseURL: URL
    var token: String?
    var requestId: String
    var idempotencyKey: String
    var stateDirectory: URL
    var command: any CLICommand
    var flags: [String: String]
    var tags: [String]
    var favorite: Bool
    var password: String
    var displayNameFromEnvironment: String
    /// Set at parse time from the flag or `AGENT_HUB_TOKEN`. Adoption must not overwrite this.
    var explicitToken: String? = nil
    var pluginContext: PluginCLIContext? = nil
    var environment: [String: String] = [:]
    /// Set by `parseInvocation`. Nil only when a unit test parses without a runtime.
    var runtime: CLIRuntime? = nil

    func client(session: URLSession) -> HubAPIClient {
        let makeClient = runtime?.makeClient ?? CLIRuntime.defaultMakeClient
        return makeClient(baseURL, token, session)
    }
}

func parseInvocation(arguments: [String], environment: [String: String], runtime: CLIRuntime? = nil) throws -> Invocation {
    let normalized = try CLICompatibilityAdapter.normalize(arguments)
    // A flag-looking word after -- is a literal, never a newly moved option.
    guard !normalized.hasOptionShapedCommandWord else {
        throw CLIFailure.usage("unknown command; run agent-hub --help")
    }
    let command: any CLICommand
    do {
        guard let parsed = try RootCommand.parseAsRoot(normalized.arguments) as? any CLICommand else {
            throw CLIFailure.usage("unknown command; run agent-hub --help")
        }
        command = parsed
    } catch let failure as CLIFailure {
        throw failure
    } catch {
        // ArgumentParser may quote unexpected argv. A malformed secret command
        // must not echo a value accidentally supplied after the secret key.
        if normalized.arguments.prefix(2) == ["plugins", "config"] {
            throw CLIFailure.usage("invalid plugins config arguments; use --secret key to read a value from stdin")
        }
        if normalized.arguments.prefix(2) == ["github", "token-set"] {
            throw CLIFailure.usage("github token-set reads one line from stdin and does not take the token as an argument")
        }
        throw CLIFailure.usage(RootCommand.message(for: error))
    }
    try rejectRepeatedSingleAgent(command, arguments: normalized.arguments)
    let options = command.globals
    let context = try CLICompatibilityAdapter.context(options, environment: environment)
    var invocation = Invocation(
        json: options.json,
        baseURL: context.baseURL,
        token: context.token,
        requestId: context.requestId,
        idempotencyKey: context.idempotencyKey,
        stateDirectory: context.stateDirectory,
        command: command,
        flags: options.values.merging(command.values) { _, value in value },
        tags: options.tag,
        favorite: options.favorite,
        password: environment["AGENT_HUB_PASSWORD"] ?? "",
        displayNameFromEnvironment: environment["AGENT_HUB_DISPLAY_NAME"] ?? "",
        explicitToken: context.token
    )
    invocation.runtime = runtime
    return invocation
}

/// `normalize` keeps repeated `--agent` for a future array option. Commands that still store one string must not drop the extra value.
private func rejectRepeatedSingleAgent(_ command: any CLICommand, arguments: [String]) throws {
    var count = 0
    for argument in arguments {
        if argument == "--" { break }
        if argument == "--agent" || argument.hasPrefix("--agent=") { count += 1 }
    }
    guard count > 1 else { return }
    if command is AdoptInstallationCommand {
        throw CLIFailure.usage("duplicate --agent")
    }
}

func credential(_ value: String?) throws -> String? {
    guard let value else { return nil }
    if value.isEmpty { throw CLIFailure.usage("token is empty") }
    return try headerValue(value, name: "token")
}

func headerValue(_ value: String, name: String) throws -> String {
    if value.isEmpty || value.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\0" }) {
        throw CLIFailure.usage("\(name) contains a forbidden character")
    }
    return value
}

func flag(_ invocation: Invocation, _ name: String) throws -> String {
    guard let value = invocation.flags[name], !value.isEmpty else {
        throw CLIFailure.usage("--\(name) is required")
    }
    return value
}

func optionalFlag(_ invocation: Invocation, _ name: String) -> String? {
    guard let value = invocation.flags[name], !value.isEmpty else { return nil }
    return value
}

func requireIdentifier(_ value: String, name: String) throws -> String {
    guard Id.isValid(value) else { throw CLIFailure.usage("\(name) must be a UUID") }
    return value
}

func requireDecimal(_ value: String, name: String) throws -> String {
    guard DecimalString.isValid(value) else { throw CLIFailure.usage("\(name) must be a decimal string") }
    return value
}

func requireDigest(_ value: String, name: String) throws -> String {
    guard Sha256Hex.isValid(value) else { throw CLIFailure.usage("\(name) must be a lowercase sha256 hex") }
    return value
}

func requireKind(_ value: String) throws -> String {
    guard AssetKind(rawValue: value) != nil else {
        throw CLIFailure.usage("kind must be command, skill, prompt, or rule")
    }
    return value
}

func requireScope(_ value: String, name: String) throws -> String {
    guard BindingScope(rawValue: value) != nil else {
        throw CLIFailure.usage("\(name) must be user or project")
    }
    return value
}

func requireProduct(_ value: String) throws -> String {
    guard AgentProduct(rawValue: value) != nil else {
        throw CLIFailure.usage("product must be \(AgentProduct.allCases.map(\.rawValue).joined(separator: ", "))")
    }
    return value
}

func requireSlug(_ value: String) throws -> String {
    guard value.range(of: #"^[a-z0-9]+(?:-[a-z0-9]+)*$"#, options: .regularExpression) != nil else {
        throw CLIFailure.usage("slug must be lowercase words separated by single hyphens")
    }
    return value
}

func requireTargetGroup(_ value: String) throws -> String {
    if value.isEmpty || value.count > 200 || value.contains("/") || value.contains("\\") || value.contains("..") || value.contains("\0") {
        throw CLIFailure.usage("target-group-id must not be a path")
    }
    return value
}
