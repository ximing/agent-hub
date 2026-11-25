import AgentHubContract
import XCTest
@testable import AgentHubCore

final class SkillInvocationSemanticsTests: XCTestCase {
    private func markdown(_ declaration: String = "") -> String {
        "---\nname: review\ndescription: 渐进式披露\n" + declaration + "---\n\nRead references only when needed.\n"
    }
    private func invocation(_ text: String) throws -> JSONValue? {
        guard case let .object(fields) = try SkillInvocationSemantics.requiredSemantics(for: text) else { return nil }
        return fields["invocation"]
    }
    func testOrdinaryImportedSkillDoesNotAcquireCommandInvocationRestriction() throws {
        XCTAssertEqual(try invocation(markdown()), .string("modelSelectable"))
        XCTAssertEqual(try invocation(markdown("disable-model-invocation: false\n")), .string("modelSelectable"))
        XCTAssertEqual(try invocation(markdown("disable-model-invocation: true\n")), .string("userOnly"))
    }
    func testMalformedInvocationIsNotSilentlyTreatedAsUnrestricted() {
        XCTAssertThrowsError(try invocation(markdown("disable-model-invocation: \"true\"\n")))
        XCTAssertThrowsError(try invocation(markdown("disable-model-invocation: true\ndisable-model-invocation: false\n")))
    }
    private func content(_ text: String, storedInvocation: String = "userOnly") throws -> SkillContent {
        let draft = SkillPackageDraft(suggestedSlug: "review", description: "渐进式披露", files: [
            SkillPackageFile(relativePath: "SKILL.md", text: text, mediaType: "text/markdown", executable: false),
            SkillPackageFile(relativePath: "scripts/check.sh", text: "#!/bin/sh\nprintf checked\n", mediaType: "text/plain", executable: true)
        ])
        guard case var .object(fields) = try SkillRevisionContent.json(from: draft),
              case var .object(requirements)? = fields["requiredSemantics"] else { throw HubClientError.invalidRequest("bad test content") }
        requirements["invocation"] = .string(storedInvocation)
        requirements["toolAuthorization"] = .bool(true)
        fields["requiredSemantics"] = .object(requirements)
        fields["optionalExtensions"] = .array([.object(["key": .string("future-native-field"), "value": .string("preserved"), "source": .null, "unresolved": .bool(true)])])
        return try JSONDecoder().decode(SkillContent.self, from: JSONEncoder().encode(JSONValue.object(fields)))
    }
    func testCorrectionIsOnlyAProposalAndPreservesFilesExtensionsAndOtherRequirements() throws {
        let original = try content(markdown())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let before = try encoder.encode(original)
        let proposed = try XCTUnwrap(SkillInvocationSemantics.correctedContentIfMismatched(original))
        let repaired = try JSONDecoder().decode(SkillContent.self, from: JSONEncoder().encode(proposed))
        XCTAssertEqual(original.requiredSemantics.invocation.raw, "userOnly")
        XCTAssertEqual(repaired.requiredSemantics.invocation.raw, "modelSelectable")
        XCTAssertTrue(repaired.requiredSemantics.toolAuthorization)
        XCTAssertEqual(original.files, repaired.files)
        XCTAssertEqual(original.optionalExtensions, repaired.optionalExtensions)
        XCTAssertEqual(before, try encoder.encode(original))
    }
    func testExplicitUserOnlyUnknownOrAlreadyCorrectInvocationCannotBeAutoRepaired() throws {
        XCTAssertNil(SkillInvocationSemantics.correctedContentIfMismatched(try content(markdown("disable-model-invocation: true\n"))))
        XCTAssertNil(SkillInvocationSemantics.correctedContentIfMismatched(try content(markdown(), storedInvocation: "future-invocation")))
        XCTAssertNil(SkillInvocationSemantics.correctedContentIfMismatched(try content(markdown(), storedInvocation: "modelSelectable")))
    }
}
