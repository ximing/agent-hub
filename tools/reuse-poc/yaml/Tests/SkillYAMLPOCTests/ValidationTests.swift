import AgentHubCore
import Foundation
import XCTest
import Yams

private struct Fixture: Decodable {
    let id: String
    let head: String?
    let markdown: String
    let legacyAccepted: Bool
    let name: String?
    let description: String?
    let disable: Bool?
    let body: String?
}

final class ValidationTests: XCTestCase {
    private func fixtures() throws -> [Fixture] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "fixtures", withExtension: "json"))
        return try JSONDecoder().decode([Fixture].self, from: Data(contentsOf: url))
    }

    func testLegacyAcceptanceAndExactBytes() throws {
        for fixture in try fixtures() {
            let old = SkillFrontmatterParser.parse(fixture.markdown)
            XCTAssertEqual(old.issues.isEmpty, fixture.legacyAccepted, fixture.id)
            if let name = fixture.name { XCTAssertEqual(Array(old.name!.utf8), Array(name.utf8), fixture.id) }
            if let description = fixture.description {
                XCTAssertEqual(Array(old.description!.utf8), Array(description.utf8), fixture.id)
            }
            if let disable = fixture.disable { XCTAssertEqual(old.disableModelInvocation, disable, fixture.id) }
            if fixture.head != nil || fixture.body != nil {
                XCTAssertEqual(Array(old.body.utf8), Array((fixture.body ?? "\n正文🙂 é / é\n\n尾行\n").utf8), fixture.id)
            }
        }
    }

    func testShadowComparisonRecordsCompatibilityGaps() throws {
        var matches = [String]()
        var differences = [String]()
        var broadened = [String]()
        var rejected = [String]()
        for fixture in try fixtures() where fixture.head != nil {
            let old = SkillFrontmatterParser.parse(fixture.markdown)
            do {
                // The LF immediately before the closing delimiter belongs to
                // the YAML scalar's line ending, not to the preserved body.
                let composed = try Yams.compose(yaml: fixture.head! + "\n", .default, .default, .utf8)
                let root = try XCTUnwrap(composed)
                if !fixture.legacyAccepted { broadened.append(fixture.id); continue }
                let mapping = try XCTUnwrap(root.mapping, fixture.id)
                func value(_ key: String) -> String? {
                    mapping.first { $0.key.scalar?.string == key }?.value.scalar?.string
                }
                let disable = value("disable-model-invocation").flatMap { raw -> Bool? in
                    raw == "true" ? true : raw == "false" ? false : nil
                }
                let equal = value("name").map { Array($0.utf8) } == old.name.map { Array($0.utf8) }
                    && value("description").map { Array($0.utf8) } == old.description.map { Array($0.utf8) }
                    && disable == old.disableModelInvocation
                if equal { matches.append(fixture.id) } else { differences.append(fixture.id) }
            } catch {
                rejected.append(fixture.id)
                if fixture.legacyAccepted { differences.append(fixture.id) }
            }
        }
        // These are observed semantic counterexamples, not tests that bless
        // an unsafe candidate adapter. Every fixture still goes through Core.
        XCTAssertTrue(differences.contains("plain-trailing-space"))
        XCTAssertTrue(differences.contains("folded-more-indented"))
        XCTAssertTrue(broadened.contains("anchor"))
        XCTAssertTrue(broadened.contains("quoted-key"))
        XCTAssertTrue(broadened.contains("inline-comment"))
        XCTAssertTrue(rejected.contains("duplicate-key"))
        print("SHADOW matches=\(matches.count) differences=\(differences) broadened=\(broadened.count) rejected=\(rejected.count)")
    }

    func testComposeDropsUnusedAnchorButRetainedParserKeepsItUntilRelease() throws {
        var parser: Yams.Parser? = try .init(yaml: "description: &a Hello\n", encoding: .utf8)
        let root = try XCTUnwrap(parser!.singleRoot())
        withExtendedLifetime(parser) {
            XCTAssertEqual(root.mapping?.first?.value.anchor?.rawValue, "a")
        }
        parser = nil
        XCTAssertNil(root.mapping?.first?.value.anchor)
        let composed = try XCTUnwrap(Yams.compose(yaml: "description: &a Hello\n", .default, .default, .utf8))
        XCTAssertNil(composed.mapping?.first?.value.anchor)
    }

    func testAliasAlreadyDereferencedBeforePublicInspection() throws {
        let parser = try Yams.Parser(yaml: "name: &a inwit\ndescription: *a\n", encoding: .utf8)
        let root = try XCTUnwrap(parser.singleRoot())
        let values = try XCTUnwrap(root.mapping).map(\.value)
        withExtendedLifetime(parser) {
            XCTAssertEqual(values.count, 2)
            XCTAssertEqual(values[1].scalar?.string, "inwit")
            XCTAssertNil(values[1].alias)
            XCTAssertEqual(values[0].mark?.line, values[1].mark?.line)
            XCTAssertEqual(values[0].mark?.column, values[1].mark?.column)
            XCTAssertEqual(values[1].anchor?.rawValue, "a")
        }
    }

    func testDuplicateIdentityAndTagProvenance() throws {
        for head in [
            "name: one\nname: two\n",
            "name: one\n\"name\": two\n",
            "name: one\n\"\\u006eame\": two\n",
            "\"é\": one\n\"é\": two\n",
        ] {
            XCTAssertThrowsError(try Yams.compose(yaml: head, .default, .default, .utf8), head)
        }
        let plain = try XCTUnwrap(Yams.compose(yaml: "name: one\n", .default, .default, .utf8)?.mapping?.first?.key.scalar)
        let tagged = try XCTUnwrap(Yams.compose(yaml: "!!str name: one\n", .default, .default, .utf8)?.mapping?.first?.key.scalar)
        // Duplicate checking hashes/resolves mapping keys before returning:
        // both implicit and explicit !!str now expose the same tag and style.
        XCTAssertEqual(plain.tag.rawValue, Tag.Name.str.rawValue)
        XCTAssertEqual(tagged.tag.rawValue, plain.tag.rawValue)
        XCTAssertEqual(tagged.string, plain.string)
        XCTAssertEqual(tagged.style, plain.style)
        XCTAssertEqual(tagged.mark?.line, plain.mark?.line)
        XCTAssertEqual(tagged.mark?.column, plain.mark?.column)
        let value = try XCTUnwrap(Yams.compose(yaml: "description: !!str Hello\n", .default, .default, .utf8)?.mapping?.first?.value.scalar)
        XCTAssertEqual(value.tag.rawValue, Tag.Name.str.rawValue)
    }

    func testPublicSingleRootRejectsMultipleDocumentsAndExposesNodeKinds() throws {
        XCTAssertThrowsError(try Yams.Parser(yaml: "name: inwit\n...\n---\nname: other\n", encoding: .utf8).singleRoot())
        XCTAssertNotNil(try Yams.compose(yaml: "plain", .default, .default, .utf8)?.scalar)
        XCTAssertNotNil(try Yams.compose(yaml: "[one, two]", .default, .default, .utf8)?.sequence)
        XCTAssertNotNil(try Yams.compose(yaml: "? [one, two]\n: value", .default, .default, .utf8)?.mapping?.first?.key.sequence)
    }

    func testDefaultResolverDiffersFromLegacyStringRules() throws {
        for raw in ["TRUE", "123", "2026-11-24"] {
            let old = SkillFrontmatterParser.parse("---\nname: inwit\ndescription: \(raw)\n---\n正文\n")
            XCTAssertEqual(old.issues, [])
            let node = try XCTUnwrap(Yams.compose(yaml: "description: \(raw)\n", .default, .default, .utf8)?.mapping?.first?.value)
            XCTAssertNotEqual(node.tag.rawValue, Tag.Name.str.rawValue, raw)
            XCTAssertEqual(node.scalar?.string, old.description)
        }
    }
}
