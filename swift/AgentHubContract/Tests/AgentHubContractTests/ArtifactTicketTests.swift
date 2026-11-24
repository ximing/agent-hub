import AgentHubContract
import Foundation
import XCTest

final class ArtifactTicketTests: XCTestCase {
    func testSharedTicketRoundtrip() throws {
        let object = try fixture()
        let data = try JSONSerialization.data(withJSONObject: object)
        let ticket = try JSONDecoder().decode(ArtifactDownloadTicket.self, from: data)
        try ContractDecoder.decode(schema: "ArtifactDownloadTicket", jsonValue: object)
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ticket)) as? NSDictionary
        XCTAssertEqual(encoded, object as NSDictionary)
    }

    func testAllFieldsRequiredAndNonNull() throws {
        let base = try fixture()
        for key in base.keys {
            var object = base
            object.removeValue(forKey: key)
            XCTAssertThrowsError(try decode(object), key)
            object[key] = NSNull()
            XCTAssertThrowsError(try decode(object), key)
        }
    }

    func testStrictValuesAndUnknownKeys() throws {
        let base = try fixture()
        for (key, value) in [
            ("artifactId", "revision-latest"), ("revisionId", "head"), ("digest", String(repeating: "A", count: 64)),
            ("expiresAt", "2030-02-30T00:00:00Z"), ("url", "file:///tmp/a"),
            ("url", "https://user:password@objects.test/a"), ("url", "https://objects.test/a#fragment"),
            ("latest", "true"),
        ] {
            var object = base
            object[key] = value
            XCTAssertThrowsError(try decode(object), key)
        }
    }

    private func decode(_ object: [String: Any]) throws -> ArtifactDownloadTicket {
        try JSONDecoder().decode(ArtifactDownloadTicket.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private func fixture() throws -> [String: Any] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("packages/dto/src/artifact-download.fixture"))) as! [String: Any]
        return object["ticket"] as! [String: Any]
    }
}
