import AgentHubContract
import AgentHubCore
import Foundation
import XCTest

final class OwnerSetCanonicalTests: XCTestCase {
    func testCompatibilityEntryPointMatchesAllCrossLanguageVectors() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("tests/fixtures/contract/canonical-v1.fixture")
        let fixtures = try JSONDecoder().decode(Fixtures.self, from: Data(contentsOf: url))
        for vector in fixtures.ownerSetCases {
            let members = vector.members.map {
                OwnerSetCanonical.Member(
                    ownerId: $0.ownerId, generation: $0.generation, resolvedRevisionId: $0.resolvedRevisionId,
                    digest: $0.digest, semantics: $0.semantics
                )
            }
            XCTAssertEqual(OwnerSetCanonical.hex(members), vector.digest, vector.name)
            XCTAssertEqual(OwnerSetCanonical.hex(Array(members.reversed())), vector.digest, vector.name)
            XCTAssertEqual(OwnerSetCanonical.hex(members), ContractCanonical.ownerSetDigest(members), vector.name)
        }
    }

    func testLegacyMemberInitializerAndMutablePropertiesRemainAvailable() {
        var member = OwnerSetCanonical.Member(
            ownerId: "owner", generation: "01", resolvedRevisionId: "revision", digest: "raw", semantics: "apply"
        )
        member.ownerId = "changed owner"
        member.generation = "9007199254740993"
        member.resolvedRevisionId = "changed revision"
        member.digest = "changed digest"
        member.semantics = "changed semantics"
        let contractInput: OwnerSetDigestInput = member
        XCTAssertEqual(member, contractInput)
        XCTAssertEqual(OwnerSetCanonical.hex([member]), ContractCanonical.ownerSetDigest([contractInput]))
        XCTAssertEqual(member.ownerId, "changed owner")
        XCTAssertEqual(member.generation, "9007199254740993")
        XCTAssertEqual(member.resolvedRevisionId, "changed revision")
        XCTAssertEqual(member.digest, "changed digest")
        XCTAssertEqual(member.semantics, "changed semantics")
    }

    func testCompatibilityEntryPointAcceptsAnEmptyArray() {
        XCTAssertEqual(
            OwnerSetCanonical.hex([]),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
    }

    private struct Fixtures: Decodable {
        let ownerSetCases: [Vector]

        struct Vector: Decodable {
            let name: String
            let members: [Member]
            let digest: String
        }

        struct Member: Decodable {
            let ownerId: String
            let generation: String
            let resolvedRevisionId: String
            let digest: String
            let semantics: String
        }
    }
}
