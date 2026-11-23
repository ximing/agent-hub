import CryptoKit
import Foundation

enum OwnerSetDigest {
    static func hex(_ members: [OwnerSetMember]) -> String {
        let lines = members.map(line).sorted(by: utf16Precedes)
        let document = lines.joined(separator: "\n")
        let digest = SHA256.hash(data: Data(document.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Raw UTF-16 code units, matching JavaScript `Array.sort`. No normalization.
    private static func utf16Precedes(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf16)
        let right = Array(rhs.utf16)
        let count = min(left.count, right.count)
        for index in 0..<count {
            if left[index] != right[index] { return left[index] < right[index] }
        }
        return left.count < right.count
    }

    private static func line(_ member: OwnerSetMember) -> String {
        let fields = [
            jsonString(member.ownerId.raw),
            jsonString(member.generation.raw),
            jsonString(member.resolvedRevisionId.raw),
            jsonString(member.digest.raw),
            jsonString(member.semantics),
        ]
        return "[" + fields.joined(separator: ",") + "]"
    }

    /// JSON.stringify of one string. Matches the digest document, including quote escapes.
    private static func jsonString(_ value: String) -> String {
        var encoded = "\""
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x22:
                encoded += "\\\""
            case 0x5C:
                encoded += "\\\\"
            case 0x08:
                encoded += "\\b"
            case 0x0C:
                encoded += "\\f"
            case 0x0A:
                encoded += "\\n"
            case 0x0D:
                encoded += "\\r"
            case 0x09:
                encoded += "\\t"
            case 0x00...0x1F:
                encoded += String(format: "\\u%04x", scalar.value)
            default:
                encoded.unicodeScalars.append(scalar)
            }
        }
        encoded += "\""
        return encoded
    }
}
