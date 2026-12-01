import ArgumentParser
import Foundation

enum CLICompatibilityAdapter {
    private static let globalValues: Set<String> = ["base-url", "token", "request-id", "idempotency-key", "state-directory"]

    // Boolean flags do not take a value. A command still has to declare the flag before ArgumentParser accepts it.
    static let boolFlags: Set<String> = [
        "json", "favorite", "yes", "link", "sync-metadata", "local-only", "replace-selected",
        "persist", "diagnostics", "include-head", "clear-description", "clear-tags", "unfavorite",
        "clear-source", "initial", "subscribe-this-device", "all", "confirm", "once", "watch",
        "raw", "pending", "include-deleted", "overwrite", "detailed", "clear-version",
    ]

    // Repeated long options. tag/filter/set already exist. agent and var are the shared repeated forms.
    static let repeatableValues: Set<String> = ["tag", "filter", "set", "agent", "var"]

    // Frozen legacy option universe, used ONLY to recover the old failure requestId:
    // an unknown lexical option used to invalidate even an explicit request-id.
    // Option validity and per-command membership are owned by the typed commands.
    // New flags stay out of this set.
    private static let legacyValues: Set<String> = [
        "base-url", "token", "request-id", "idempotency-key", "state-directory",
        "kind", "q", "cursor", "slug", "title", "description", "source-name", "source-external-id",
        "asset-id", "scope", "generation", "product", "surface", "native-entry", "project-id",
        "selector", "revision-id", "enabled", "device-id", "local-instance-id", "target-group-id",
        "local-mapping-generation", "root-identity-digest", "logical-root", "relative-path",
        "expected-kind", "discovered-readers", "plan-file", "display-name", "tag",
    ]

    struct Normalized {
        var arguments: [String]
        var globalArguments: [String]
        var valueNames: Set<String>
        var hasOptionShapedCommandWord: Bool
    }

    // Legacy options can precede/interleave the two command words. Move option
    // tokens to the leaf without interpreting values or discovering command names.
    // All long value options share the old duplicate/empty/leading-dash policy.
    static func normalize(_ arguments: [String]) throws -> Normalized {
        var words: [String] = []
        var options: [String] = []
        var globals: [String] = []
        var seen: Set<String> = []
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if argument == "--" {
                words.append(contentsOf: arguments.dropFirst(index + 1))
                break
            }
            if argument.hasPrefix("--") {
                let parts = argument.dropFirst(2).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let name = String(parts[0])
                if name.isEmpty { throw CLIFailure.usage("unknown option \(argument)") }
                if let rejection = sensitiveRejection(name) {
                    throw CLIFailure.usage(rejection)
                }
                if boolFlags.contains(name) {
                    if parts.count == 2 { throw CLIFailure.usage("--\(name) does not take a value") }
                    options.append(argument)
                } else {
                    var tokens = [argument]
                    if parts.count == 2 {
                        if parts[1].isEmpty { throw CLIFailure.usage("--\(name) requires a value") }
                    } else {
                        guard index + 1 < arguments.count, !arguments[index + 1].hasPrefix("-") else {
                            throw CLIFailure.usage("--\(name) requires a value")
                        }
                        index += 1
                        tokens.append(arguments[index])
                    }
                    if !repeatableValues.contains(name), seen.contains(name) { throw CLIFailure.usage("duplicate --\(name)") }
                    seen.insert(name)
                    options.append(contentsOf: tokens)
                    if globalValues.contains(name) { globals.append(contentsOf: tokens) }
                }
            } else if argument.hasPrefix("-") {
                throw CLIFailure.usage("unknown option \(argument)")
            } else {
                words.append(argument)
            }
            index += 1
        }
        let trailing = words.count > 2 ? ["--"] + Array(words.dropFirst(2)) : []
        return Normalized(
            arguments: Array(words.prefix(2)) + options + trailing,
            globalArguments: globals,
            valueNames: seen,
            hasOptionShapedCommandWord: words.prefix(2).contains { $0.hasPrefix("-") }
        )
    }

    static func sensitiveRejection(_ name: String) -> String? {
        switch name {
        case "password":
            return "do not pass a password flag; set AGENT_HUB_PASSWORD in the environment"
        case "github-token":
            return "do not pass a GitHub token flag; write the token to stdin"
        case "oidc-code", "code":
            return "do not pass an OIDC code flag; the CLI must receive the callback itself"
        default:
            return nil
        }
    }

    struct Context {
        var baseURL: URL
        var token: String?
        var requestId: String
        var idempotencyKey: String
        var stateDirectory: URL
    }

    static func context(_ options: GlobalOptions, environment: [String: String]) throws -> Context {
        let base = options.baseURL ?? environment["AGENT_HUB_BASE_URL"] ?? "http://127.0.0.1:3040"
        guard let url = URL(string: base), let scheme = url.scheme, scheme == "http" || scheme == "https" else {
            throw CLIFailure.usage("base URL must be http or https")
        }
        let token = try credential(options.token ?? environment["AGENT_HUB_TOKEN"])
        let requestId = try headerValue(options.requestId ?? environment["AGENT_HUB_REQUEST_ID"] ?? UUID().uuidString, name: "request id")
        let key = try headerValue(options.idempotencyKey ?? UUID().uuidString, name: "idempotency key")
        let directory: URL
        if let path = options.stateDirectory {
            if path.isEmpty || path.contains("\0") { throw CLIFailure.usage("state directory is invalid") }
            directory = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("agent-hub-cli", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
        }
        return Context(baseURL: url, token: token, requestId: requestId, idempotencyKey: key, stateDirectory: directory)
    }

    static func failureRequestId(arguments: [String], environment: [String: String]) -> String {
        if let normalized = try? normalize(arguments), normalized.valueNames.isSubset(of: legacyValues),
           let globals = try? GlobalOptions.parse(normalized.globalArguments),
           let context = try? context(globals, environment: environment) {
            return context.requestId
        }
        return environment["AGENT_HUB_REQUEST_ID"] ?? "cli"
    }

    static func requestsHelp(_ arguments: [String]) -> Bool {
        // Intentionally precedes syntax, environment and even the -- separator.
        arguments.contains("--help") || arguments.contains("-h") || arguments == ["help"]
    }
}
