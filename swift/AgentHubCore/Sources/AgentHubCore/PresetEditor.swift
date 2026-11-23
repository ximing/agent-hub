import Foundation

enum PresetEditError: Error, Equatable {
    case ambiguous
    case unquoted
    case invalidSlot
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
        let located = try locate(text: text, slot: slot)
        let lines = split(text)
        let input = try value(lines: lines, indexes: located.inputLines, dotted: located.dottedInput)
        let label = try value(lines: lines, indexes: located.labelLines, dotted: located.dottedLabel)
        return PresetSnapshot(
            input: input,
            label: label,
            inputPresent: !located.inputLines.isEmpty || !located.dottedInput.isEmpty,
            labelPresent: !located.labelLines.isEmpty || !located.dottedLabel.isEmpty,
            tableExisted: located.header != nil || !located.dottedInput.isEmpty || !located.dottedLabel.isEmpty
        )
    }

    static func update(text: String, slot: Int, input: String, label: String) throws -> String {
        let located = try locate(text: text, slot: slot)
        var lines = split(text)
        if located.usesDots {
            lines = replace(lines, indexes: located.dottedInput, key: "tui.presets.\(slot).input", value: input, present: !located.dottedInput.isEmpty)
            lines = replace(lines, indexes: located.dottedLabel, key: "tui.presets.\(slot).label", value: label, present: !located.dottedLabel.isEmpty)
            if located.dottedInput.isEmpty || located.dottedLabel.isEmpty {
                return try update(text: join(lines), slot: slot, input: input, label: label)
            }
            return join(lines)
        }
        if let header = located.header {
            lines = rewriteTable(lines, located: located, header: header, input: input, label: label, slot: slot)
            return join(lines)
        }
        var appended = text
        if !appended.isEmpty && !appended.hasSuffix("\n") {
            appended += "\n"
        }
        appended += """
        [tui.presets.\(slot)]
        input = \(quote(input))
        label = \(quote(label))
        """
        if !appended.hasSuffix("\n") {
            appended += "\n"
        }
        return appended
    }

    static func restore(text: String, slot: Int, baseline: OwnershipBaseline) throws -> String {
        let located = try locate(text: text, slot: slot)
        var lines = split(text)
        let inputKey = located.usesDots ? "tui.presets.\(slot).input" : "input"
        let labelKey = located.usesDots ? "tui.presets.\(slot).label" : "label"
        let inputIndexes = located.usesDots ? located.dottedInput : located.inputLines
        let labelIndexes = located.usesDots ? located.dottedLabel : located.labelLines
        lines = restoreKey(
            lines,
            indexes: inputIndexes,
            key: inputKey,
            present: baseline.originalInputPresent,
            value: baseline.originalInput
        )
        lines = restoreKey(
            lines,
            indexes: labelIndexes,
            key: labelKey,
            present: baseline.originalLabelPresent,
            value: baseline.originalLabel
        )
        if baseline.tableExisted == false {
            lines = dropEmptyTable(lines, slot: slot)
        }
        return join(lines)
    }

    private struct Located {
        var header: Int?
        var inputLines: [Int]
        var labelLines: [Int]
        var dottedInput: [Int]
        var dottedLabel: [Int]
        var usesDots: Bool { !dottedInput.isEmpty || !dottedLabel.isEmpty }
    }

    private static func locate(text: String, slot: Int) throws -> Located {
        guard (0...9).contains(slot) else { throw PresetEditError.invalidSlot }
        let table = "tui.presets.\(slot)"
        var located = Located(header: nil, inputLines: [], labelLines: [], dottedInput: [], dottedLabel: [])
        var section: String?
        for (index, line) in split(text).enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            if trimmed.hasPrefix("["), trimmed.hasSuffix("]") {
                section = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                if section == table { located.header = index }
                continue
            }
            guard let key = assignmentKey(trimmed) else { continue }
            if section == nil {
                if key == "\(table).input" { located.dottedInput.append(index) }
                if key == "\(table).label" { located.dottedLabel.append(index) }
            } else if section == table {
                if key == "input" { located.inputLines.append(index) }
                if key == "label" { located.labelLines.append(index) }
            }
        }
        if located.inputLines.count > 1 || located.labelLines.count > 1
            || located.dottedInput.count > 1 || located.dottedLabel.count > 1
            || (!located.inputLines.isEmpty && !located.dottedInput.isEmpty)
            || (!located.labelLines.isEmpty && !located.dottedLabel.isEmpty)
        {
            throw PresetEditError.ambiguous
        }
        return located
    }

    private static func value(lines: [String], indexes: [Int], dotted: [Int]) throws -> String? {
        let all = indexes + dotted
        guard let index = all.first else { return nil }
        guard let parsed = assignmentValue(lines[index]) else { throw PresetEditError.unquoted }
        return parsed
    }

    private static func rewriteTable(
        _ lines: [String],
        located: Located,
        header: Int,
        input: String,
        label: String,
        slot: Int
    ) -> [String] {
        var output: [String] = []
        var wroteInput = !located.inputLines.isEmpty
        var wroteLabel = !located.labelLines.isEmpty
        for (index, line) in lines.enumerated() {
            if located.inputLines.contains(index) {
                output.append("input = \(quote(input))")
                continue
            }
            if located.labelLines.contains(index) {
                output.append("label = \(quote(label))")
                continue
            }
            output.append(line)
            if index == header {
                if !wroteInput {
                    output.append("input = \(quote(input))")
                    wroteInput = true
                }
                if !wroteLabel {
                    output.append("label = \(quote(label))")
                    wroteLabel = true
                }
            }
        }
        _ = slot
        return output
    }

    private static func replace(_ lines: [String], indexes: [Int], key: String, value: String, present: Bool) -> [String] {
        var output: [String] = []
        var inserted = present
        for (index, line) in lines.enumerated() {
            if indexes.contains(index) {
                output.append("\(key) = \(quote(value))")
                inserted = true
                continue
            }
            output.append(line)
        }
        if !inserted {
            output.append("\(key) = \(quote(value))")
        }
        return output
    }

    private static func restoreKey(
        _ lines: [String],
        indexes: [Int],
        key: String,
        present: Bool,
        value: String?
    ) -> [String] {
        var output: [String] = []
        var restored = false
        for (index, line) in lines.enumerated() {
            if indexes.contains(index) {
                if present, let value, !restored {
                    output.append("\(key) = \(quote(value))")
                    restored = true
                }
                continue
            }
            output.append(line)
        }
        return output
    }

    private static func dropEmptyTable(_ lines: [String], slot: Int) -> [String] {
        let header = "[tui.presets.\(slot)]"
        var output: [String] = []
        var index = 0
        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if trimmed == header {
                var cursor = index + 1
                var keys = 0
                while cursor < lines.count {
                    let next = lines[cursor].trimmingCharacters(in: .whitespaces)
                    if next.hasPrefix("[") && next.hasSuffix("]") { break }
                    if !next.isEmpty && !next.hasPrefix("#") && next.contains("=") {
                        keys += 1
                    }
                    cursor += 1
                }
                if keys == 0 {
                    index = cursor
                    continue
                }
            }
            output.append(lines[index])
            index += 1
        }
        return output
    }

    private static func assignmentKey(_ trimmed: String) -> String? {
        guard let eq = trimmed.firstIndex(of: "=") else { return nil }
        let key = trimmed[..<eq].trimmingCharacters(in: .whitespaces)
        return key.isEmpty ? nil : key
    }

    private static func assignmentValue(_ line: String) -> String? {
        guard let eq = line.firstIndex(of: "=") else { return nil }
        let raw = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
        return unquote(raw)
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
            default: out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
        return out
    }

    private static func unquote(_ raw: String) -> String? {
        guard raw.count >= 2, raw.first == "\"", raw.last == "\"" else { return nil }
        var out = ""
        var escaping = false
        let body = raw.dropFirst().dropLast()
        for scalar in body.unicodeScalars {
            if escaping {
                switch scalar.value {
                case 0x6E: out.append("\n")
                case 0x72: out.append("\r")
                case 0x74: out.append("\t")
                default: out.unicodeScalars.append(scalar)
                }
                escaping = false
                continue
            }
            if scalar.value == 0x5C {
                escaping = true
                continue
            }
            out.unicodeScalars.append(scalar)
        }
        if escaping { return nil }
        return out
    }

    private static func split(_ text: String) -> [String] {
        if text.isEmpty { return [] }
        var lines = text.components(separatedBy: "\n")
        if text.hasSuffix("\n") {
            lines.removeLast()
        }
        return lines
    }

    private static func join(_ lines: [String]) -> String {
        if lines.isEmpty { return "" }
        return lines.joined(separator: "\n") + "\n"
    }
}
