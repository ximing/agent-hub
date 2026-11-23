import Foundation

/// Same UTF-16 line order as `OwnerSetDigest` in AgentHubContract.
/// `[ownerId, generation, resolvedRevisionId, digest, semantics]`, LF-joined, lowercase SHA-256.
public enum OwnerSetCanonical {
    public struct Member: Equatable, Sendable {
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

    public static func hex(_ members: [Member]) -> String {
        let lines = members.map(line).sorted(by: utf16Precedes)
        return HubDigest.sha256Hex(Data(lines.joined(separator: "\n").utf8))
    }

    private static func utf16Precedes(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf16)
        let right = Array(rhs.utf16)
        let count = min(left.count, right.count)
        for index in 0..<count where left[index] != right[index] {
            return left[index] < right[index]
        }
        return left.count < right.count
    }

    private static func line(_ member: Member) -> String {
        let fields = [
            jsonString(member.ownerId),
            jsonString(member.generation),
            jsonString(member.resolvedRevisionId),
            jsonString(member.digest),
            jsonString(member.semantics),
        ]
        return "[" + fields.joined(separator: ",") + "]"
    }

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
