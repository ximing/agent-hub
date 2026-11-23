import Foundation

public struct CodexPreset: Equatable, Sendable {
    public let slot: Int
    public let label: String
    public let input: String

    public init(from decoder: Decoder, strict: Bool) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if strict { try decoder.rejectUnknownKeys(Set(CodingKeys.allCases.map(\.rawValue))) }
        slot = try container.decodeRequired(Int.self, forKey: .slot)
        label = try container.decodeRequired(String.self, forKey: .label)
        input = try container.decodeRequired(String.self, forKey: .input)
        guard (0...9).contains(slot) else { throw corrupt("Codex preset slot must be 0-9") }
        guard utf8ByteLength(input) <= 8000 else { throw corrupt("Codex preset input exceeds 8000 UTF-8 bytes") }
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case slot, label, input }
}

extension CodexPreset: Decodable {
    public init(from decoder: Decoder) throws { try self.init(from: decoder, strict: false) }
}

public struct NativeEntry: Equatable, Sendable, Decodable {
    public let claudeCommand: Bool
    public let grokCommand: Bool
    public let codexPreset: Bool

    public init(from decoder: Decoder, strict: Bool) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if strict { try decoder.rejectUnknownKeys(Set(CodingKeys.allCases.map(\.rawValue))) }
        claudeCommand = try container.decodeRequired(Bool.self, forKey: .claudeCommand)
        grokCommand = try container.decodeRequired(Bool.self, forKey: .grokCommand)
        codexPreset = try container.decodeRequired(Bool.self, forKey: .codexPreset)
    }

    public init(from decoder: Decoder) throws { try self.init(from: decoder, strict: false) }

    enum CodingKeys: String, CodingKey, CaseIterable { case claudeCommand, grokCommand, codexPreset }
}

public struct CommandParameter: Equatable, Sendable, Decodable {
    public let name: String
    public let description: String?
    public let required: Bool
    public let valueType: String

    public init(from decoder: Decoder, strict: Bool) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if strict { try decoder.rejectUnknownKeys(Set(CodingKeys.allCases.map(\.rawValue))) }
        name = try container.decodeRequired(String.self, forKey: .name)
        description = try container.decodeRequiredNullable(String.self, forKey: .description)
        required = try container.decodeRequired(Bool.self, forKey: .required)
        valueType = try container.decodeRequired(String.self, forKey: .valueType)
        guard !name.isEmpty, !valueType.isEmpty else { throw corrupt("command parameter is empty") }
    }

    public init(from decoder: Decoder) throws { try self.init(from: decoder, strict: false) }

    enum CodingKeys: String, CodingKey, CaseIterable { case name, description, required, valueType }
}

public struct CommandContent: Equatable, Sendable, Decodable {
    public let callName: String
    public let description: String?
    public let argumentHint: String?
    public let body: String
    public let parameters: [CommandParameter]
    public let invocation: String
    public let disableModelInvocation: Bool
    public let nativeEntry: NativeEntry
    public let codexPreset: CodexPreset?

    public init(from decoder: Decoder, strict: Bool) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if strict { try decoder.rejectUnknownKeys(Set(CodingKeys.allCases.map(\.rawValue))) }
        let kind = try container.decodeRequired(String.self, forKey: .kind)
        guard kind == "command" else { throw corrupt("command content kind must be command") }
        callName = try container.decodeRequired(String.self, forKey: .callName)
        description = try container.decodeRequiredNullable(String.self, forKey: .description)
        argumentHint = try container.decodeRequiredNullable(String.self, forKey: .argumentHint)
        body = try container.decodeRequired(String.self, forKey: .body)
        var parameterContainer = try container.nestedUnkeyedContainer(forKey: .parameters)
        var parameters: [CommandParameter] = []
        while !parameterContainer.isAtEnd {
            parameters.append(try CommandParameter(from: parameterContainer.superDecoder(), strict: strict))
        }
        self.parameters = parameters
        invocation = try container.decodeRequired(String.self, forKey: .invocation)
        disableModelInvocation = try container.decodeRequired(Bool.self, forKey: .disableModelInvocation)
        nativeEntry = try NativeEntry(from: container.superDecoder(forKey: .nativeEntry), strict: strict)
        if try container.decodeNil(forKey: .codexPreset) {
            codexPreset = nil
        } else {
            codexPreset = try CodexPreset(from: container.superDecoder(forKey: .codexPreset), strict: strict)
        }
        guard matches(callName, pattern: #"^[a-z0-9]+(?:-[a-z0-9]+)*$"#) else { throw corrupt("invalid command callName") }
        guard !body.isEmpty else { throw corrupt("command body is empty") }
        guard invocation == "userOnly" else { throw corrupt("command invocation must be userOnly") }
        guard disableModelInvocation else { throw corrupt("command disableModelInvocation must be true") }
        if nativeEntry.codexPreset != (codexPreset != nil) {
            throw corrupt("codexPreset must be present only when nativeEntry.codexPreset is true")
        }
        if codexPreset != nil && !parameters.isEmpty {
            throw corrupt("Codex presets cannot express command parameters")
        }
    }

    public init(from decoder: Decoder) throws { try self.init(from: decoder, strict: false) }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case kind, callName, description, argumentHint, body, parameters, invocation, disableModelInvocation, nativeEntry, codexPreset
    }
}

public struct CommandContentRequest: Equatable, Sendable, Decodable {
    public let content: CommandContent
    public init(from decoder: Decoder) throws { content = try CommandContent(from: decoder, strict: true) }
}

public struct RequiredSemantics: Equatable, Sendable, Decodable {
    public let invocation: PreservedValue<InvocationMode>
    public let toolAuthorization: Bool
    public let subAgent: Bool
    public let dynamicPreprocess: Bool

    public init(from decoder: Decoder, strict: Bool) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if strict { try decoder.rejectUnknownKeys(Set(CodingKeys.allCases.map(\.rawValue))) }
        invocation = try container.decodePreserved(InvocationMode.self, forKey: .invocation, strict: strict)
        toolAuthorization = try container.decodeRequired(Bool.self, forKey: .toolAuthorization)
        subAgent = try container.decodeRequired(Bool.self, forKey: .subAgent)
        dynamicPreprocess = try container.decodeRequired(Bool.self, forKey: .dynamicPreprocess)
    }

    public init(from decoder: Decoder) throws { try self.init(from: decoder, strict: false) }

    enum CodingKeys: String, CodingKey, CaseIterable { case invocation, toolAuthorization, subAgent, dynamicPreprocess }
}

public struct OptionalExtension: Equatable, Sendable, Decodable {
    public let key: String
    public let value: String?
    public let source: String?
    public let unresolved: Bool

    public init(from decoder: Decoder, strict: Bool) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if strict { try decoder.rejectUnknownKeys(Set(CodingKeys.allCases.map(\.rawValue))) }
        key = try container.decodeRequired(String.self, forKey: .key)
        value = try container.decodeRequiredNullable(String.self, forKey: .value)
        source = try container.decodeRequiredNullable(String.self, forKey: .source)
        unresolved = try container.decodeRequired(Bool.self, forKey: .unresolved)
        guard !key.isEmpty else { throw corrupt("extension key is empty") }
    }

    public init(from decoder: Decoder) throws { try self.init(from: decoder, strict: false) }

    enum CodingKeys: String, CodingKey, CaseIterable { case key, value, source, unresolved }
}

public struct SkillFile: Equatable, Sendable, Decodable {
    public let relativePath: String
    public let byteLength: Int
    public let digest: Sha256Hex
    public let mediaType: String
    public let executable: Bool
    public let text: String?

    public init(from decoder: Decoder, strict: Bool) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if strict { try decoder.rejectUnknownKeys(Set(CodingKeys.allCases.map(\.rawValue))) }
        relativePath = try container.decodeRequired(String.self, forKey: .relativePath)
        byteLength = try container.decodeRequired(Int.self, forKey: .byteLength)
        digest = try container.decodeRequired(Sha256Hex.self, forKey: .digest)
        mediaType = try container.decodeRequired(String.self, forKey: .mediaType)
        executable = try container.decodeRequired(Bool.self, forKey: .executable)
        text = try container.decodeRequiredNullable(String.self, forKey: .text)
        if let issue = LogicalPaths.relativeIssue(relativePath) { throw corrupt(issue) }
        guard byteLength >= 0, !mediaType.isEmpty else { throw corrupt("invalid skill file") }
    }

    public init(from decoder: Decoder) throws { try self.init(from: decoder, strict: false) }

    enum CodingKeys: String, CodingKey, CaseIterable { case relativePath, byteLength, digest, mediaType, executable, text }
}

public struct SkillContent: Equatable, Sendable, Decodable {
    public let description: String
    public let requiredSemantics: RequiredSemantics
    public let optionalExtensions: [OptionalExtension]
    public let files: [SkillFile]

    public init(from decoder: Decoder, strict: Bool) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if strict { try decoder.rejectUnknownKeys(Set(CodingKeys.allCases.map(\.rawValue))) }
        let kind = try container.decodeRequired(String.self, forKey: .kind)
        guard kind == "skill" else { throw corrupt("skill content kind must be skill") }
        description = try container.decodeRequired(String.self, forKey: .description)
        requiredSemantics = try RequiredSemantics(from: container.superDecoder(forKey: .requiredSemantics), strict: strict)
        optionalExtensions = try Self.decodeNested(OptionalExtension.self, from: container, forKey: .optionalExtensions, strict: strict)
        files = try Self.decodeNested(SkillFile.self, from: container, forKey: .files, strict: strict)
        guard !description.isEmpty else { throw corrupt("skill description is empty") }
        guard files.contains(where: { $0.relativePath == "SKILL.md" || $0.relativePath.hasSuffix("/SKILL.md") }) else {
            throw corrupt("skill package requires a SKILL.md file")
        }
    }

    public init(from decoder: Decoder) throws { try self.init(from: decoder, strict: false) }

    enum CodingKeys: String, CodingKey, CaseIterable { case kind, description, requiredSemantics, optionalExtensions, files }
}

public struct SkillContentRequest: Equatable, Sendable, Decodable {
    public let content: SkillContent
    public init(from decoder: Decoder) throws { content = try SkillContent(from: decoder, strict: true) }
}

public struct PromptVariable: Equatable, Sendable, Decodable {
    public let name: String
    public let description: String?
    public let required: Bool

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeRequired(String.self, forKey: .name)
        description = try container.decodeRequiredNullable(String.self, forKey: .description)
        required = try container.decodeRequired(Bool.self, forKey: .required)
        guard matches(name, pattern: #"^[A-Za-z_][A-Za-z0-9_]*$"#) else { throw corrupt("invalid prompt variable") }
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case name, description, required }
}

public struct PromptContent: Equatable, Sendable, Decodable {
    public let description: String?
    public let body: String
    public let variables: [PromptVariable]

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decodeRequired(String.self, forKey: .kind)
        guard kind == "prompt" else { throw corrupt("prompt content kind must be prompt") }
        description = try container.decodeRequiredNullable(String.self, forKey: .description)
        body = try container.decodeRequired(String.self, forKey: .body)
        variables = try container.decodeRequired([PromptVariable].self, forKey: .variables)
        guard !body.isEmpty else { throw corrupt("prompt body is empty") }
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case kind, description, body, variables }
}

public struct RuleTarget: Equatable, Sendable, Decodable {
    public let product: PreservedValue<AgentProduct>
    public let nativeEntry: String

    public init(from decoder: Decoder, strict: Bool) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if strict { try decoder.rejectUnknownKeys(Set(CodingKeys.allCases.map(\.rawValue))) }
        product = try container.decodePreserved(AgentProduct.self, forKey: .product, strict: strict)
        nativeEntry = try container.decodeRequired(String.self, forKey: .nativeEntry)
        guard !nativeEntry.isEmpty else { throw corrupt("nativeEntry is empty") }
    }

    public init(from decoder: Decoder) throws { try self.init(from: decoder, strict: false) }

    enum CodingKeys: String, CodingKey, CaseIterable { case product, nativeEntry }
}

public struct PerTargetOption: Equatable, Sendable, Decodable {
    public let target: String
    public let pathPatterns: [String]?
    public let matchBase: PreservedValue<MatchBase>?
    public let triggerEvents: [PreservedValue<RuleTriggerEvent>]?
    public let notes: String?

    public init(from decoder: Decoder, strict: Bool) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if strict { try decoder.rejectUnknownKeys(Set(CodingKeys.allCases.map(\.rawValue))) }
        target = try container.decodeRequired(String.self, forKey: .target)
        pathPatterns = try container.decodeRequiredNullable([String].self, forKey: .pathPatterns)
        matchBase = try container.decodeRequiredNullablePreserved(MatchBase.self, forKey: .matchBase, strict: strict)
        triggerEvents = try container.decodeRequiredNullablePreservedArray(RuleTriggerEvent.self, forKey: .triggerEvents, strict: strict)
        notes = try container.decodeRequiredNullable(String.self, forKey: .notes)
        guard !target.isEmpty else { throw corrupt("per-target option target is empty") }
        if let pathPatterns, pathPatterns.contains(where: \.isEmpty) { throw corrupt("empty path pattern") }
    }

    public init(from decoder: Decoder) throws { try self.init(from: decoder, strict: false) }

    enum CodingKeys: String, CodingKey, CaseIterable { case target, pathPatterns, matchBase, triggerEvents, notes }
}

public struct RuleContent: Equatable, Sendable, Decodable {
    public let body: String
    public let pathPatterns: [String]
    public let matchBase: PreservedValue<MatchBase>
    public let triggerEvents: [PreservedValue<RuleTriggerEvent>]
    public let scope: PreservedValue<BindingScope>
    public let targets: [RuleTarget]
    public let perTargetOptions: [PerTargetOption]

    public init(from decoder: Decoder, strict: Bool) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if strict { try decoder.rejectUnknownKeys(Set(CodingKeys.allCases.map(\.rawValue))) }
        let kind = try container.decodeRequired(String.self, forKey: .kind)
        guard kind == "rule" else { throw corrupt("rule content kind must be rule") }
        body = try container.decodeRequired(String.self, forKey: .body)
        pathPatterns = try container.decodeRequired([String].self, forKey: .pathPatterns)
        matchBase = try container.decodePreserved(MatchBase.self, forKey: .matchBase, strict: strict)
        triggerEvents = try container.decodePreservedArray(RuleTriggerEvent.self, forKey: .triggerEvents, strict: strict)
        scope = try container.decodePreserved(BindingScope.self, forKey: .scope, strict: strict)
        targets = try Self.decodeNested(RuleTarget.self, from: container, forKey: .targets, strict: strict)
        perTargetOptions = try Self.decodeNested(PerTargetOption.self, from: container, forKey: .perTargetOptions, strict: strict)
        guard !body.isEmpty, !pathPatterns.isEmpty, !triggerEvents.isEmpty else { throw corrupt("rule is missing conditional fields") }
        guard pathPatterns.allSatisfy({ !$0.isEmpty }) else { throw corrupt("empty path pattern") }
    }

    public init(from decoder: Decoder) throws { try self.init(from: decoder, strict: false) }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case kind, body, pathPatterns, matchBase, triggerEvents, scope, targets, perTargetOptions
    }
}

public struct RuleContentRequest: Equatable, Sendable, Decodable {
    public let content: RuleContent
    public init(from decoder: Decoder) throws { content = try RuleContent(from: decoder, strict: true) }
}

public enum AssetContent: Equatable, Sendable {
    case command(CommandContent)
    case skill(SkillContent)
    case prompt(PromptContent)
    case rule(RuleContent)
    case unknown(String)

    public var kindRaw: String {
        switch self {
        case .command: return "command"
        case .skill: return "skill"
        case .prompt: return "prompt"
        case .rule: return "rule"
        case let .unknown(raw): return raw
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: KindKey.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "command":
            self = .command(try CommandContent(from: decoder, strict: false))
        case "skill":
            self = .skill(try SkillContent(from: decoder, strict: false))
        case "prompt":
            self = .prompt(try PromptContent(from: decoder))
        case "rule":
            self = .rule(try RuleContent(from: decoder, strict: false))
        default:
            self = .unknown(kind)
        }
    }

    enum KindKey: String, CodingKey { case kind }
}

extension AssetContent: Decodable {}

extension SkillContent {
    fileprivate static func decodeNested<T: Decodable>(_ type: T.Type, from container: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys, strict: Bool) throws -> [T] {
        _ = strict
        return try container.decodeRequired([T].self, forKey: key)
    }
}

extension RuleContent {
    fileprivate static func decodeNested<T: Decodable>(_ type: T.Type, from container: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys, strict: Bool) throws -> [T] {
        _ = strict
        return try container.decodeRequired([T].self, forKey: key)
    }
}
