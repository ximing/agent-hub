import AgentHubContract
import Foundation

/// Builds the strict skill revision content object from a local skill package. This is not an install.
public enum SkillRevisionContent {
    public static func json(from draft: SkillPackageDraft) throws -> JSONValue {
        guard let skill = draft.files.first(where: isSkillMarkdown) else {
            throw HubClientError.invalidRequest("技能包缺少 SKILL.md。")
        }
        let parsed = SkillFrontmatterParser.parse(skill.text)
        let frontmatter = parsed.description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fallback = draft.description.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = !frontmatter.isEmpty ? frontmatter : (!fallback.isEmpty ? fallback : "Imported skill")
        let files = draft.files.sorted { $0.relativePath < $1.relativePath }.map(fileValue)
        return .object([
            "kind": .string("skill"),
            "description": .string(description),
            "requiredSemantics": .object([
                "invocation": .string("userOnly"),
                "toolAuthorization": .bool(false),
                "subAgent": .bool(false),
                "dynamicPreprocess": .bool(false),
            ]),
            "optionalExtensions": .array([]),
            "files": .array(files),
        ])
    }

    private static func isSkillMarkdown(_ file: SkillPackageFile) -> Bool {
        file.relativePath == "SKILL.md" || file.relativePath.hasSuffix("/SKILL.md")
    }

    private static func fileValue(_ file: SkillPackageFile) -> JSONValue {
        .object([
            "relativePath": .string(file.relativePath),
            "byteLength": .number(Double(file.byteLength)),
            "digest": .string(HubDigest.sha256Hex(Data(file.text.utf8))),
            "mediaType": .string(file.mediaType),
            "executable": .bool(file.executable),
            "text": .string(file.text),
        ])
    }
}
