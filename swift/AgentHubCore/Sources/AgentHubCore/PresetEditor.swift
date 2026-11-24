import Foundation

enum PresetEditError: Error, Equatable {
    case ambiguous
    case unquoted
    case invalidSlot
    case invalidSyntax
    case unsupportedSyntax
    case invalidBaseline
    case patchVerificationFailed
}

struct PresetSnapshot: Equatable {
    var input: String?
    var label: String?
    var inputPresent: Bool
    var labelPresent: Bool
    var tableExisted: Bool
}

enum PresetEditor {
    static func snapshot(text: String, slot: Int) throws -> PresetSnapshot {
        try PresetPatchPlanner(text: text, slot: slot).snapshot
    }

    static func update(text: String, slot: Int, input: String, label: String) throws -> String {
        try PresetPatchPlanner(text: text, slot: slot).update(input: input, label: label)
    }

    static func restore(text: String, slot: Int, baseline: OwnershipBaseline) throws -> String {
        try PresetPatchPlanner(text: text, slot: slot).restore(baseline: baseline)
    }

    static func quote(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x5C: out += "\\\\"
            case 0x22: out += "\\\""
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            case 0...0x1F, 0x7F:
                out += String(format: "\\u%04X", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }
}
