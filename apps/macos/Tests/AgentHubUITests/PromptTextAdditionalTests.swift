import AgentHubUI
import XCTest

final class PromptTextAdditionalTests: XCTestCase {
    func testNamesKeepFirstOccurrenceOrderAndIgnoreMalformedPlaceholders() {
        let body = "{{topic}} {{other}} {{topic}} {{9bad}} {{bad-name}} {{ bad }} {{}} {topic} {{two words}}"
        XCTAssertEqual(PromptText.names(in: body), ["topic", "other"])
    }

    func testRenderReplacesEveryOccurrenceOnceWithoutRescanningValues() {
        let rendered = PromptText.render(
            body: "{{topic}} + {{topic}} + {{other}}",
            variables: [
                draft("topic", value: "$1\\{{other}}", required: true),
                draft("other", value: "{{topic}}", required: false),
            ]
        )
        XCTAssertEqual(rendered.text, "$1\\{{other}} + $1\\{{other}} + {{topic}}")
        XCTAssertEqual(rendered.missingRequired, [])
    }

    func testMalformedPlaceholdersRemainLiteral() {
        let body = "{{9bad}}|{{bad-name}}|{{ bad }}|{{}}|{{valid}}"
        let rendered = PromptText.render(body: body, variables: [draft("valid", value: "ok")])
        XCTAssertEqual(rendered.text, "{{9bad}}|{{bad-name}}|{{ bad }}|{{}}|ok")
    }

    func testDuplicateDeclarationsUseFirstValueAndValidationConsistently() {
        let rendered = PromptText.render(
            body: "{{topic}} {{topic}}",
            variables: [
                draft("topic", value: "first", required: false),
                draft("topic", value: "", required: true),
            ]
        )
        XCTAssertEqual(rendered.text, "first first")
        XCTAssertEqual(rendered.missingRequired, [])

        let blocked = PromptText.render(
            body: "{{topic}}",
            variables: [
                draft("topic", value: "", required: true),
                draft("topic", value: "ignored", required: false),
            ]
        )
        XCTAssertEqual(blocked.text, "{{topic}}")
        XCTAssertEqual(blocked.missingRequired, ["topic"])
    }

    func testMissingRequiredNamesAreUniqueAndOptionalEmptyValuesAreAllowed() {
        let rendered = PromptText.render(
            body: "{{required}} {{optional}} {{required}}",
            variables: [
                draft("required", value: "", required: true),
                draft("required", value: "", required: true),
                draft("optional", value: "", required: false),
                draft("unused", value: "", required: true),
                draft("unused", value: "", required: true),
            ]
        )
        XCTAssertEqual(rendered.text, "{{required}}  {{required}}")
        XCTAssertEqual(rendered.missingRequired, ["required", "unused"])
    }

    func testSlugifyNormalizesBoundariesAndSeparators() {
        XCTAssertEqual(PromptText.slugify("  Hello,   SwiftUI 6!  "), "hello-swiftui-6")
        XCTAssertEqual(PromptText.slugify("--already--valid--"), "already-valid")
        XCTAssertEqual(PromptText.slugify("你好，Agent"), "agent")
        XCTAssertEqual(PromptText.slugify("你好 🚀"), "")
        XCTAssertEqual(PromptText.slugify(""), "")
    }

    func testSlugValidationRequiresOneCompleteASCIIKebabValue() {
        for valid in ["a", "0", "agent-hub", "a0-9b"] {
            XCTAssertTrue(PromptText.isSlug(valid), valid)
        }
        for invalid in ["", "-agent", "agent-", "agent--hub", "Agent", "agent_hub", "agent hub", "agent\n", "你好"] {
            XCTAssertFalse(PromptText.isSlug(invalid), String(reflecting: invalid))
        }
    }

    func testVariableNameValidationRequiresOneCompleteASCIIIdentifier() {
        for valid in ["topic", "_topic", "Topic2", "_"] {
            XCTAssertTrue(PromptText.isVariableName(valid), valid)
        }
        for invalid in ["", "2topic", "two-words", "two words", "topic\n", "主题"] {
            XCTAssertFalse(PromptText.isVariableName(invalid), String(reflecting: invalid))
        }
    }

    private func draft(_ name: String, value: String, required: Bool = false) -> VariableDraft {
        VariableDraft(name: name, value: value, required: required, detail: nil, manual: false)
    }
}
