@testable import AgentHubCLICore
import Foundation
import XCTest

final class ParserCompatibilityTests: XCTestCase {
    // Capture the old acceptance boundary before replacing the production parser.
    // These are syntax tests: business validation and HTTP behavior stay in CLITests.
    private let commands: [([String], Set<String>)] = [
        (["assets", "search"], ["kind", "q", "cursor"]),
        (["assets", "create"], ["kind", "slug", "title", "description", "source-name", "source-external-id"]),
        (["bindings", "add"], ["asset-id", "scope", "generation", "product", "surface", "native-entry", "project-id", "selector", "revision-id", "enabled"]),
        (["deploy", "plan"], ["device-id", "local-instance-id", "target-group-id", "local-mapping-generation", "root-identity-digest", "logical-root", "relative-path", "expected-kind", "discovered-readers"]),
        (["deploy", "apply"], ["plan-file"]),
        (["deploy", "status"], ["device-id"]),
        (["auth", "login"], ["display-name"]),
    ]
    private let globals: Set<String> = ["base-url", "token", "request-id", "idempotency-key", "state-directory"]
    private let environment = [
        "AGENT_HUB_BASE_URL": "https://environment.test", "AGENT_HUB_TOKEN": "env-token",
        "AGENT_HUB_REQUEST_ID": "env-request", "AGENT_HUB_PASSWORD": "fixture-password",
        "AGENT_HUB_DISPLAY_NAME": "Environment Name",
    ]

    func testSevenCommandsAndOptionPlacementAgainstLegacy() throws {
        for (path, names) in commands {
            try compare(path)
            for name in names.union(globals).union(["tag"]) {
                let value = name == "base-url" ? "https://flag.test" : "fixture"
                for index in 0...path.count {
                    var arguments = path
                    arguments.insert(contentsOf: ["--\(name)", value], at: index)
                    try compare(arguments)
                    arguments = path
                    arguments.insert("--\(name)=\(value)", at: index)
                    try compare(arguments)
                }
            }
            try compare(path + ["--json", "--json", "--favorite", "--favorite", "--tag=a", "--tag", "b"])
            try compare(["--"] + path)
            try compare([path[0], "--", path[1]])
            try compare(path + ["--"])
            try compare(path + ["--", "--json"])
            try compare(path + ["extra"])
            for name in Set(commands.flatMap { $0.1 }).subtracting(names) {
                try compare(path + ["--\(name)=fixture"])
            }
        }
    }

    func testValueAndDuplicateBoundariesAgainstLegacy() throws {
        let singleValues = Set(commands.flatMap { $0.1 }).union(globals)
        for name in singleValues {
            let path = commands.first { $0.1.contains(name) }?.0 ?? ["assets", "search"]
            let value = name == "base-url" ? "https://flag.test" : "fixture"
            try compare(path + ["--\(name)=\(value)", "--\(name)", value])
            try compare(path + ["--\(name)="])
            try compare(path + ["--\(name)"])
            try compare(path + ["--\(name)", "-value"])
            try compare(path + ["--\(name)", ""])
            try compare(path + ["--\(name)=-value"])
        }
        for tail in [
            ["--tag="], ["--tag", ""], ["--tag=-value"], ["--tag", "--"],
            ["--json=true"], ["--favorite=false"], ["--password", "secret"], ["--password=secret"],
            ["-x"], ["--unknown=x"], ["--unknown", "x"],
        ] {
            try compare(["assets", "search"] + tail)
        }
        for path in [[], ["assets"], ["help"], ["Assets", "search"], ["deploy", "unknown"], ["assets", "search", "search"]] {
            try compare(path)
        }
        for arguments in [
            ["--", "--json", "assets", "search"], ["--", "assets", "--json", "search"],
            ["assets", "--", "--favorite", "search"], ["assets", "--", "--tag=x", "search"],
            ["--", "--base-url=x", "assets", "search"], ["assets", "search", "--q=a=b"],
            ["assets", "search", "--q=--"], ["help", "assets"], ["assets", "help"],
            ["assets", "search", "--experimental-dump-help"], ["--generate-completion-script=bash"],
        ] { try compare(arguments) }
    }

    func testEnvironmentAndExplicitOverridesAgainstLegacy() throws {
        for arguments in [
            ["assets", "search"],
            ["--base-url=https://flag.test", "--token=flag-token", "--request-id=flag-request", "--idempotency-key=key", "--state-directory=/tmp/rr-07-fixture", "auth", "login"],
            ["assets", "search", "--token="],
            ["assets", "search", "--request-id=line\nbreak"],
        ] { try compare(arguments) }
        for overrides in [
            ["AGENT_HUB_BASE_URL": "file:///tmp"], ["AGENT_HUB_TOKEN": ""],
            ["AGENT_HUB_TOKEN": "bad\rheader"], ["AGENT_HUB_REQUEST_ID": "bad\0header"],
        ] {
            try compare(["assets", "search"], environment: environment.merging(overrides) { _, new in new })
        }
    }

    private func compare(_ arguments: [String], environment override: [String: String]? = nil, file: StaticString = #filePath, line: UInt = #line) throws {
        let env = override ?? environment
        let legacy = Result { () throws -> LegacyInvocation in
            let value = try legacyParseInvocation(arguments: arguments, environment: env)
            guard let allowed = commands.first(where: { $0.0 == value.command })?.1,
                  Set(value.flags.keys).isSubset(of: allowed.union(globals)) else {
                throw CLIFailure.usage("unknown command or unexpected option")
            }
            return value
        }
        let current = Result { try parseInvocation(arguments: arguments, environment: env) }
        switch (legacy, current) {
        case let (.success(old), .success(new)):
            let parent = try XCTUnwrap(RootCommand.configuration.subcommands.first { group in
                group.configuration.subcommands.contains { ObjectIdentifier($0) == ObjectIdentifier(type(of: new.command)) }
            })
            let path = [parent.configuration.commandName, type(of: new.command).configuration.commandName].compactMap { $0 }
            XCTAssertEqual(path, old.command, "\(arguments)", file: file, line: line)
            XCTAssertEqual(new.flags, old.flags, "\(arguments)", file: file, line: line)
            XCTAssertEqual(new.tags, old.tags, file: file, line: line)
            XCTAssertEqual(new.favorite, old.favorite, file: file, line: line)
            XCTAssertEqual(new.json, old.json, file: file, line: line)
            XCTAssertEqual(new.baseURL, old.baseURL, file: file, line: line)
            XCTAssertEqual(new.token, old.token, file: file, line: line)
            XCTAssertEqual(new.requestId, old.requestId, file: file, line: line)
            XCTAssertEqual(new.password, old.password, file: file, line: line)
            XCTAssertEqual(new.displayNameFromEnvironment, old.displayNameFromEnvironment, file: file, line: line)
            if old.flags["idempotency-key"] != nil { XCTAssertEqual(new.idempotencyKey, old.idempotencyKey, file: file, line: line) }
            if old.flags["state-directory"] != nil { XCTAssertEqual(new.stateDirectory, old.stateDirectory, file: file, line: line) }
        case let (.failure(old as CLIFailure), .failure(new as CLIFailure)):
            XCTAssertEqual(new.errorCode, old.errorCode, "\(arguments)", file: file, line: line)
            XCTAssertEqual(new.exitCode, old.exitCode, file: file, line: line)
        default:
            XCTFail("Acceptance changed for \(arguments): legacy \(legacy), current \(current)", file: file, line: line)
        }
    }
}
