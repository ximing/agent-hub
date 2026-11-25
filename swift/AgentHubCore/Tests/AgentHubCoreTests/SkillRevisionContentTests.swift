import AgentHubContract
import XCTest
@testable import AgentHubCore

final class SkillRevisionContentTests: XCTestCase {
    func testEncodesFrontmatterDescriptionAndSkillMarkdownDigest() throws {
        let markdown = "---\nname: demo\ndescription: Says hello\n---\nHello\n"
        let draft = SkillPackageDraft(
            suggestedSlug: "demo",
            description: "",
            files: [
                SkillPackageFile(
                    relativePath: "SKILL.md",
                    text: markdown,
                    mediaType: "text/markdown",
                    executable: false
                ),
            ]
        )
        let json = try SkillRevisionContent.json(from: draft)
        guard case let .object(object) = json else {
            return XCTFail("expected object")
        }
        XCTAssertEqual(object["kind"], .string("skill"))
        XCTAssertEqual(object["description"], .string("Says hello"))
        guard case let .object(semantics)? = object["requiredSemantics"] else {
            return XCTFail("expected semantics")
        }
        XCTAssertEqual(semantics["invocation"], .string("modelSelectable"))
        XCTAssertEqual(semantics["toolAuthorization"], .bool(false))
        XCTAssertEqual(object["optionalExtensions"], .array([]))
        guard case let .array(files)? = object["files"], let file = files.first, case let .object(fileObject) = file else {
            return XCTFail("expected SKILL.md file")
        }
        XCTAssertEqual(fileObject["relativePath"], .string("SKILL.md"))
        XCTAssertEqual(fileObject["text"], .string(markdown))
        XCTAssertEqual(fileObject["digest"], .string(HubDigest.sha256Hex(Data(markdown.utf8))))
        XCTAssertEqual(fileObject["byteLength"], .number(Double(markdown.utf8.count)))
    }

    func testMissingSkillMarkdownIsRejected() {
        let draft = SkillPackageDraft(
            suggestedSlug: "demo",
            description: "Imported skill",
            files: [
                SkillPackageFile(relativePath: "notes.txt", text: "hello", mediaType: "text/plain", executable: false),
            ]
        )
        XCTAssertThrowsError(try SkillRevisionContent.json(from: draft))
    }
}
