import AgentHubContract
import Foundation

/// Invocation metadata describes the native file declaration. It is not a
/// Command default, proof of runtime behavior, or permission to bypass planning.
public enum SkillInvocationSemantics {
    public static func requiredSemantics(for markdown: String) throws -> JSONValue {
        let parsed = SkillFrontmatterParser.parse(markdown)
        guard parsed.issues.isEmpty else {
            throw HubClientError.invalidRequest("SKILL.md 元数据无效，不能判断调用方式：" + parsed.issues.joined(separator: "；"))
        }
        return .object([
            "invocation": .string(parsed.disableModelInvocation == true ? "userOnly" : "modelSelectable"),
            "toolAuthorization": .bool(false),
            "subAgent": .bool(false),
            "dynamicPreprocess": .bool(false),
        ])
    }

    /// A proposal only. Existing cloud revisions remain immutable; callers must
    /// obtain an explicit user action and publish a new revision with a Head CAS.
    /// Only invocation changes; package bytes, manifest and all other requirements survive.
    public static func correctedContentIfMismatched(_ content: SkillContent) -> JSONValue? {
        guard content.requiredSemantics.invocation.raw == "userOnly",
              let markdown = content.files.first(where: { $0.relativePath == "SKILL.md" })?.text,
              let inferred = try? requiredSemantics(for: markdown),
              case let .object(inferredFields) = inferred,
              inferredFields["invocation"] == .string("modelSelectable"),
              let data = try? JSONEncoder().encode(content),
              var proposal = try? JSONDecoder().decode(JSONValue.self, from: data),
              case var .object(fields) = proposal,
              case var .object(required)? = fields["requiredSemantics"] else { return nil }
        required["invocation"] = .string("modelSelectable")
        fields["requiredSemantics"] = .object(required)
        proposal = .object(fields)
        return proposal
    }
}
