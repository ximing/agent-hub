import CryptoKit
import Foundation

/// Raw canonical input, separate from validated wire models. No field is normalized.
public struct OwnerSetDigestInput: Equatable, Sendable {
    public var ownerId: String
    public var generation: String
    public var resolvedRevisionId: String
    public var digest: String
    public var semantics: String

    public init(
        ownerId: String,
        generation: String,
        resolvedRevisionId: String,
        digest: String,
        semantics: String
    ) {
        self.ownerId = ownerId
        self.generation = generation
        self.resolvedRevisionId = resolvedRevisionId
        self.digest = digest
        self.semantics = semantics
    }
}

/// A raw path and its UTF-8 text, retained as an entry rather than a dictionary key.
/// This preserves distinct spellings such as `é.txt` and `e\u{0301}.txt`.
public struct ArtifactTreeDigestEntry: Equatable, Sendable {
    public var path: String
    public var text: String

    public init(path: String, text: String) {
        self.path = path
        self.text = text
    }
}

public enum ContractCanonical {
    /// JSON arrays of all five raw fields, sorted by the complete encoded UTF-16 line,
    /// joined with LF and hashed as UTF-8. Retains duplicate members and raw generations.
    /// The empty input is SHA-256 of the empty document; there is no trailing LF.
    public static func ownerSetDigest(_ inputs: [OwnerSetDigestInput]) -> String {
        let lines = inputs.map(ownerSetLine).sorted(by: utf16Precedes)
        return sha256Hex(lines.joined(separator: "\n"))
    }

    /// V1 server artifact content identity: sort raw paths by UTF-16, then hash the
    /// LF-joined `path + " " + sha256(UTF8(text))` lines, without a trailing LF.
    /// Every entry contributes a line, including canonically equivalent path spellings.
    /// Callers validate paths and uniqueness separately; no local manifest is migrated.
    /// The empty input is SHA-256 of the empty document.
    public static func artifactTreeDigestV1(_ entries: [ArtifactTreeDigestEntry]) -> String {
        let lines = entries.sorted { utf16Precedes($0.path, $1.path) }.map {
            $0.path + " " + sha256Hex($0.text)
        }
        return sha256Hex(lines.joined(separator: "\n"))
    }

    /// Raw UTF-16 code units, matching JavaScript `Array.sort`. No normalization.
    private static func utf16Precedes(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf16.lexicographicallyPrecedes(rhs.utf16)
    }

    private static func sha256Hex(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func ownerSetLine(_ input: OwnerSetDigestInput) -> String {
        let fields = [
            jsonString(input.ownerId),
            jsonString(input.generation),
            jsonString(input.resolvedRevisionId),
            jsonString(input.digest),
            jsonString(input.semantics),
        ]
        return "[" + fields.joined(separator: ",") + "]"
    }

    /// JSON.stringify of one valid Unicode string, including its exact control escapes.
    private static func jsonString(_ value: String) -> String {
        var encoded = "\""
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x22: encoded += "\\\""
            case 0x5C: encoded += "\\\\"
            case 0x08: encoded += "\\b"
            case 0x0C: encoded += "\\f"
            case 0x0A: encoded += "\\n"
            case 0x0D: encoded += "\\r"
            case 0x09: encoded += "\\t"
            case 0x00...0x1F: encoded += String(format: "\\u%04x", scalar.value)
            default: encoded.unicodeScalars.append(scalar)
            }
        }
        encoded += "\""
        return encoded
    }
}
