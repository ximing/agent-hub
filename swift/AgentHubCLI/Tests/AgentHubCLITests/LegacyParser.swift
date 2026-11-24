// Frozen RR-07 migration oracle; never used by production.
@testable import AgentHubCLICore
import AgentHubContract
import AgentHubCore
import Foundation

struct LegacyInvocation {
    var json: Bool
    var baseURL: URL
    var token: String?
    var requestId: String
    var idempotencyKey: String
    var stateDirectory: URL
    var command: [String]
    var flags: [String: String]
    var tags: [String]
    var favorite: Bool
    var password: String
    var displayNameFromEnvironment: String
}

private let legacyValueFlags: Set<String> = [
    "base-url", "token", "request-id", "idempotency-key", "state-directory",
    "kind", "q", "cursor", "slug", "title", "description", "source-name", "source-external-id",
    "asset-id", "scope", "generation", "product", "surface", "native-entry", "project-id",
    "selector", "revision-id", "enabled",
    "device-id", "local-instance-id", "target-group-id", "local-mapping-generation",
    "root-identity-digest", "logical-root", "relative-path", "expected-kind", "discovered-readers",
    "plan-file", "display-name", "tag",
]

func legacyParseInvocation(arguments: [String], environment: [String: String]) throws -> LegacyInvocation {
    var json = false
    var favorite = false
    var flags: [String: String] = [:]
    var tags: [String] = []
    var positionals: [String] = []
    var index = 0
    while index < arguments.count {
        let argument = arguments[index]
        if argument == "--" {
            positionals.append(contentsOf: arguments[(index + 1)...])
            break
        }
        if argument == "--json" {
            json = true
        } else if argument == "--favorite" {
            favorite = true
        } else if argument == "--password" || argument.hasPrefix("--password=") {
            throw CLIFailure.usage("do not pass a password flag; set AGENT_HUB_PASSWORD in the environment")
        } else if argument.hasPrefix("--") {
            let body = String(argument.dropFirst(2))
            let name: String
            let inline: String?
            if let mark = body.firstIndex(of: "=") {
                name = String(body[..<mark])
                inline = String(body[body.index(after: mark)...])
            } else {
                name = body
                inline = nil
            }
            guard legacyValueFlags.contains(name) else {
                throw CLIFailure.usage("unknown option --\(name)")
            }
            let value: String
            if let inline {
                if inline.isEmpty { throw CLIFailure.usage("--\(name) requires a value") }
                value = inline
            } else {
                guard index + 1 < arguments.count else { throw CLIFailure.usage("--\(name) requires a value") }
                index += 1
                value = arguments[index]
                if value.hasPrefix("-") { throw CLIFailure.usage("--\(name) requires a value") }
            }
            if name == "tag" {
                tags.append(value)
            } else if flags[name] != nil {
                throw CLIFailure.usage("duplicate --\(name)")
            } else {
                flags[name] = value
            }
        } else if argument.hasPrefix("-") {
            throw CLIFailure.usage("unknown option \(argument)")
        } else {
            positionals.append(argument)
        }
        index += 1
    }

    let baseText = flags["base-url"] ?? environment["AGENT_HUB_BASE_URL"] ?? "http://127.0.0.1:3040"
    guard let baseURL = URL(string: baseText), let scheme = baseURL.scheme, scheme == "http" || scheme == "https" else {
        throw CLIFailure.usage("base URL must be http or https")
    }
    let token = try credential(flags["token"] ?? environment["AGENT_HUB_TOKEN"])
    let requestId = try headerValue(flags["request-id"] ?? environment["AGENT_HUB_REQUEST_ID"] ?? UUID().uuidString, name: "request id")
    let idempotencyKey = try headerValue(flags["idempotency-key"] ?? UUID().uuidString, name: "idempotency key")
    let stateDirectory: URL
    if let path = flags["state-directory"] {
        if path.isEmpty || path.contains("\0") { throw CLIFailure.usage("state directory is invalid") }
        stateDirectory = URL(fileURLWithPath: path, isDirectory: true)
    } else {
        stateDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("agent-hub-cli", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
    }
    return LegacyInvocation(
        json: json,
        baseURL: baseURL,
        token: token,
        requestId: requestId,
        idempotencyKey: idempotencyKey,
        stateDirectory: stateDirectory,
        command: positionals,
        flags: flags,
        tags: tags,
        favorite: favorite,
        password: environment["AGENT_HUB_PASSWORD"] ?? "",
        displayNameFromEnvironment: environment["AGENT_HUB_DISPLAY_NAME"] ?? ""
    )
}

