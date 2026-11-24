import Foundation
import TOMLDecoder
import XCTest

final class ValidationTests: XCTestCase {
    struct Fixture: Decodable {
        var name: String
        var text: String
        var valid: Bool
        var input: String?
        var label: String?
    }

    func testFullDocumentCorpus() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "fixtures", withExtension: "json"))
        let fixtures = try JSONDecoder().decode([Fixture].self, from: Data(contentsOf: url))
        for fixture in fixtures {
            if fixture.valid {
                do {
                    let root = try TOMLTable(source: fixture.text)
                    // Structure alone leaves leaves lazy; force all values.
                    let _: [String: Any] = try Dictionary(root)
                    if let input = fixture.input, let label = fixture.label {
                        let slot = try root.table(forKey: "tui").table(forKey: "presets").table(forKey: "4")
                        XCTAssertEqual(Array(try slot.string(forKey: "input").utf8), Array(input.utf8), fixture.name)
                        XCTAssertEqual(Array(try slot.string(forKey: "label").utf8), Array(label.utf8), fixture.name)
                    }
                } catch {
                    XCTFail("\(fixture.name): \(error)")
                }
            } else {
                XCTAssertThrowsError(try fullyValidate(fixture.text), fixture.name)
            }
        }
        print("RR14T corpus: \(fixtures.filter(\.valid).count) valid + \(fixtures.filter { !$0.valid }.count) invalid")
    }

    func testRawUTF8Rejection() {
        XCTAssertThrowsError(try TOMLTable(source: [UInt8](arrayLiteral: 0x61, 0x3d, 0x22, 0xff, 0x22)))
    }

    func testStructureOnlyIsNotFullValidation() throws {
        let root = try TOMLTable(source: "unmanaged = 01\n")
        XCTAssertThrowsError(try Dictionary<String, Any>(root))
    }

    private func fullyValidate(_ text: String) throws {
        let _: [String: Any] = try Dictionary(TOMLTable(source: text))
    }
}
