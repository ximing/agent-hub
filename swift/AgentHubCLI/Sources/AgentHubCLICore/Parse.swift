import AgentHubContract
import AgentHubCore
import Foundation

struct Invocation {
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

private let valueFlags: Set<String> = [
    "base-url", "token", "request-id", "idempotency-key", "state-directory",
    "kind", "q", "cursor", "slug", "title", "description", "source-name", "source-external-id",
    "asset-id", "scope", "generation", "product", "surface", "native-entry", "project-id",
    "selector", "revision-id", "enabled",
    "device-id", "local-instance-id", "target-group-id", "local-mapping-generation",
    "root-identity-digest", "logical-root", "relative-path", "expected-kind", "discovered-readers",
    "plan-file", "display-name", "tag",
]

func parseInvocation(arguments: [String], environment: [String: String]) throws -> Invocation {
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
            guard valueFlags.contains(name) else {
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
    return Invocation(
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
        throw CLIFailure.usage("product must be claude, grok, codex, or antigravity")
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
