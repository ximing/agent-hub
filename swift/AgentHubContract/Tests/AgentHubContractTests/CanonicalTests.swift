import AgentHubContract
import Foundation
import XCTest

final class CanonicalTests: XCTestCase {
    func testOwnerSetCrossLanguageVectors() throws {
        for vector in try fixtures().ownerSetCases {
            let inputs = vector.members.map(\.input)
            XCTAssertEqual(ContractCanonical.ownerSetDigest(inputs), vector.digest, vector.name)
            XCTAssertEqual(ContractCanonical.ownerSetDigest(Array(inputs.reversed())), vector.digest, vector.name)
        }
    }

    func testArtifactTreeCrossLanguageVectors() throws {
        for vector in try fixtures().artifactTreeCases {
            let entries = vector.entries.map(\.entry)
            XCTAssertEqual(ContractCanonical.artifactTreeDigestV1(entries), vector.digest, vector.name)
            XCTAssertEqual(ContractCanonical.artifactTreeDigestV1(Array(entries.reversed())), vector.digest, vector.name)
        }
    }

    func testAllFiveOwnerFieldsRemainPublicAndMutable() throws {
        let vectors = try fixtures().ownerSetCases
        let base = try XCTUnwrap(vectors.first { $0.name == "base" })
        let original = try XCTUnwrap(base.members.first).input
        let fields: [(String, WritableKeyPath<OwnerSetDigestInput, String>)] = [
            ("ownerId", \.ownerId),
            ("generation", \.generation),
            ("resolvedRevisionId", \.resolvedRevisionId),
            ("digest", \.digest),
            ("semantics", \.semantics),
        ]
        for (name, keyPath) in fields {
            let changed = try XCTUnwrap(vectors.first { $0.name == "changed-" + name })
            var input = original
            input[keyPath: keyPath] = try XCTUnwrap(changed.members.first).input[keyPath: keyPath]
            XCTAssertEqual(ContractCanonical.ownerSetDigest([input]), changed.digest, name)
            XCTAssertNotEqual(changed.digest, base.digest, name)
        }
    }

    func testRawGenerationsAreNotNumericValues() {
        var input = OwnerSetDigestInput(
            ownerId: "owner", generation: "01", resolvedRevisionId: "revision", digest: "raw", semantics: "apply"
        )
        let leadingZero = ContractCanonical.ownerSetDigest([input])
        input.generation = "1"
        XCTAssertNotEqual(ContractCanonical.ownerSetDigest([input]), leadingZero)
        input.generation = "9007199254740992"
        let large = ContractCanonical.ownerSetDigest([input])
        input.generation = "9007199254740993"
        XCTAssertNotEqual(ContractCanonical.ownerSetDigest([input]), large)
    }

    func testOwnerUnicodeIsNotNormalized() throws {
        let vectors = try fixtures().ownerSetCases
        let composed = try XCTUnwrap(vectors.first { $0.name == "composed" })
        let decomposed = try XCTUnwrap(vectors.first { $0.name == "decomposed" })
        XCTAssertNotEqual(
            ContractCanonical.ownerSetDigest(composed.members.map(\.input)),
            ContractCanonical.ownerSetDigest(decomposed.members.map(\.input))
        )
    }

    func testDuplicateOwnerMembersContributeSeparateLines() throws {
        let vectors = try fixtures().ownerSetCases
        let single = try XCTUnwrap(vectors.first { $0.name == "base" })
        let duplicate = try XCTUnwrap(vectors.first { $0.name == "duplicate-members" })
        XCTAssertEqual(duplicate.members.count, 2)
        XCTAssertEqual(ContractCanonical.ownerSetDigest(duplicate.members.map(\.input)), duplicate.digest)
        XCTAssertNotEqual(duplicate.digest, single.digest)
    }

    func testTreeRetainsBothCanonicallyEquivalentPaths() throws {
        let vector = try XCTUnwrap(fixtures().artifactTreeCases.first { $0.name == "unicode-raw-paths" })
        let entries = vector.entries.map(\.entry)
        let composed = try XCTUnwrap(entries.first { Array($0.path.utf8) == Array("\u{E9}.txt".utf8) })
        let decomposed = try XCTUnwrap(entries.first { Array($0.path.utf8) == Array("e\u{301}.txt".utf8) })
        XCTAssertEqual(composed.path, decomposed.path) // Swift String's canonical equivalence.
        XCTAssertNotEqual(Array(composed.path.utf8), Array(decomposed.path.utf8))
        XCTAssertEqual(entries.count, 4)
        XCTAssertEqual(ContractCanonical.artifactTreeDigestV1(entries), vector.digest)
        let collapsed = entries.filter { Array($0.path.utf8) != Array(decomposed.path.utf8) }
        XCTAssertNotEqual(ContractCanonical.artifactTreeDigestV1(collapsed), vector.digest)
    }

    func testTreeTextAndRawPathAffectDigest() throws {
        let vectors = try fixtures().artifactTreeCases
        let original = try XCTUnwrap(vectors.first { $0.name == "unicode-raw-paths" })
        let changed = try XCTUnwrap(vectors.first { $0.name == "changed-text" })
        let composed = try XCTUnwrap(vectors.first { $0.name == "composed-path" })
        let decomposed = try XCTUnwrap(vectors.first { $0.name == "decomposed-path" })
        XCTAssertNotEqual(original.digest, changed.digest)
        XCTAssertNotEqual(composed.digest, decomposed.digest)
        var entry = ArtifactTreeDigestEntry(path: "a", text: "")
        let emptyText = ContractCanonical.artifactTreeDigestV1([entry])
        entry.text = "\n"
        XCTAssertNotEqual(ContractCanonical.artifactTreeDigestV1([entry]), emptyText)
        let withLF = ContractCanonical.artifactTreeDigestV1([entry])
        entry.path = "b"
        XCTAssertNotEqual(ContractCanonical.artifactTreeDigestV1([entry]), withLF)
    }

    func testEmptyInputsHashTheEmptyDocument() {
        let emptySHA256 = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        XCTAssertEqual(ContractCanonical.ownerSetDigest([]), emptySHA256)
        XCTAssertEqual(ContractCanonical.artifactTreeDigestV1([]), emptySHA256)
    }

    private func fixtures() throws -> CanonicalFixtures {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        // Function vectors use .fixture so the existing .json wire-schema scanners remain unchanged.
        let url = root.appendingPathComponent("tests/fixtures/contract/canonical-v1.fixture")
        return try JSONDecoder().decode(CanonicalFixtures.self, from: Data(contentsOf: url))
    }
}

private struct CanonicalFixtures: Decodable {
    let ownerSetCases: [OwnerVector]
    let artifactTreeCases: [TreeVector]

    struct OwnerVector: Decodable {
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

        var input: OwnerSetDigestInput {
            OwnerSetDigestInput(
                ownerId: ownerId, generation: generation, resolvedRevisionId: resolvedRevisionId,
                digest: digest, semantics: semantics
            )
        }
    }

    struct TreeVector: Decodable {
        let name: String
        let entries: [Entry]
        let digest: String
    }

    struct Entry: Decodable {
        let path: String
        let text: String

        var entry: ArtifactTreeDigestEntry { ArtifactTreeDigestEntry(path: path, text: text) }
    }
}
