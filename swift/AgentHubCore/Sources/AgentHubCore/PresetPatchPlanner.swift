import Foundation

/// Half-open UTF-8 spans in the original input. Empty ranges are insertions.
struct PresetPatch {
    var range: Range<Int>
    var replacement: [UInt8]
}

/// A deliberately restricted source locator, preceded and followed by full
/// library validation. It never interprets TOML leaf values or writes a document.
struct PresetPatchPlanner {
    let snapshot: PresetSnapshot
    let bytes: [UInt8]
    private let index: PresetSourceIndex
    private let target: [String]
    private let slot: Int

    init(text: String, slot: Int) throws {
        snapshot = try TomlSyntaxValidating.snapshot(text: text, slot: slot)
        bytes = Array(text.utf8)
        index = try PresetSourceIndex(bytes: bytes)
        target = ["tui", "presets", String(slot)]
        self.slot = slot
        // Semantic presence must have exactly one provable source assignment.
        // This also refuses managed keys hidden in inline tables.
        for (key, present) in [("input", snapshot.inputPresent), ("label", snapshot.labelPresent)] {
            guard index.assignments.filter({ $0.path == target + [key] }).count == (present ? 1 : 0) else {
                throw PresetEditError.unsupportedSyntax
            }
        }
    }

    func update(input: String, label: String) throws -> String {
        try finish(patches: plan(input: input, label: label), input: input, label: label)
    }

    func restore(baseline: OwnershipBaseline) throws -> String {
        guard (!baseline.originalInputPresent || baseline.originalInput != nil),
              (!baseline.originalLabelPresent || baseline.originalLabel != nil) else {
            throw PresetEditError.invalidBaseline
        }
        let input = baseline.originalInputPresent ? baseline.originalInput : nil
        let label = baseline.originalLabelPresent ? baseline.originalLabel : nil
        var patches = try plan(input: input, label: label)
        if !baseline.tableExisted, input == nil, label == nil,
           let header = index.headers.first(where: { $0.path == target }),
           !index.assignments.contains(where: { $0.path.starts(with: target) && $0.path != target + ["input"] && $0.path != target + ["label"] }),
           !index.headers.contains(where: { $0.path.count > target.count && $0.path.starts(with: target) }) {
            // Only the bracketed header token is owned; preserve its whitespace,
            // inline comment, following comments, blank lines and line endings.
            patches.append(PresetPatch(range: header.token, replacement: []))
        }
        return try finish(patches: patches, input: input, label: label)
    }

    /// Existing keys replace only the value token; removal owns the necessary
    /// key, equals and value tokens. All surrounding trivia stays byte-for-byte.
    func plan(input: String?, label: String?) throws -> [PresetPatch] {
        var patches: [PresetPatch] = []
        var missing: [(String, String)] = []
        for (key, value) in [("input", input), ("label", label)] {
            if let entry = index.assignments.first(where: { $0.path == target + [key] }) {
                if let value {
                    patches.append(PresetPatch(range: entry.value, replacement: Array(PresetEditor.quote(value).utf8)))
                } else {
                    patches.append(PresetPatch(range: entry.keyStart..<entry.value.upperBound, replacement: []))
                }
            } else if let value {
                missing.append((key, value))
            }
        }
        guard !missing.isEmpty else { return patches }
        let newline = index.newline
        let insertion: Int
        let keyPrefix: [String]
        var addition = ""
        if let header = index.headers.first(where: { $0.path == target }) {
            insertion = header.lineEnd
            keyPrefix = []
        } else if let sibling = index.assignments.first(where: { $0.path.starts(with: target) && $0.path.count > target.count }) {
            insertion = sibling.lineEnd
            keyPrefix = Array(target.dropFirst(sibling.context.count))
        } else {
            // A semantic table without an explicit header or bare dotted sibling
            // is an inline table (or an unsupported representation).
            guard !snapshot.tableExisted else { throw PresetEditError.unsupportedSyntax }
            insertion = bytes.count
            keyPrefix = []
            addition = "[\(target.joined(separator: "."))]\(newline)"
        }
        if insertion > 0, bytes[insertion - 1] != 0x0A { addition = newline + addition }
        addition += missing.map { (keyPrefix + [$0.0]).joined(separator: ".") + " = " + PresetEditor.quote($0.1) + newline }.joined()
        patches.append(PresetPatch(range: insertion..<insertion, replacement: Array(addition.utf8)))
        return patches
    }

    private func finish(patches: [PresetPatch], input: String?, label: String?) throws -> String {
        let output = try Self.apply(patches: patches, to: bytes)
        guard let text = String(bytes: output, encoding: .utf8) else { throw PresetEditError.patchVerificationFailed }
        let actual = try TomlSyntaxValidating.snapshot(text: text, slot: slot)
        guard Self.sameBytes(actual.input, input), Self.sameBytes(actual.label, label),
              actual.inputPresent == (input != nil), actual.labelPresent == (label != nil) else {
            throw PresetEditError.patchVerificationFailed
        }
        return text
    }

    static func sameBytes(_ lhs: String?, _ rhs: String?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): return true
        case let (lhs?, rhs?): return lhs.utf8.elementsEqual(rhs.utf8)
        default: return false
        }
    }

    static func apply(patches: [PresetPatch], to source: [UInt8]) throws -> [UInt8] {
        let sorted = patches.sorted {
            $0.range.lowerBound == $1.range.lowerBound ? $0.range.upperBound < $1.range.upperBound : $0.range.lowerBound < $1.range.lowerBound
        }
        var output: [UInt8] = []
        var cursor = 0
        for patch in sorted {
            guard patch.range.lowerBound >= cursor, patch.range.upperBound <= source.count,
                  (patch.range.lowerBound == source.count || source[patch.range.lowerBound] & 0xC0 != 0x80),
                  (patch.range.upperBound == source.count || source[patch.range.upperBound] & 0xC0 != 0x80),
                  String(bytes: source[patch.range], encoding: .utf8) != nil else {
                throw PresetEditError.patchVerificationFailed
            }
            let preserved = source[cursor..<patch.range.lowerBound]
            let start = output.count
            output.append(contentsOf: preserved)
            guard output[start...].elementsEqual(preserved) else { throw PresetEditError.patchVerificationFailed }
            output.append(contentsOf: patch.replacement)
            cursor = patch.range.upperBound
        }
        output.append(contentsOf: source[cursor...])
        return output
    }
}

private struct PresetSourceIndex {
    struct Header {
        var path: [String]
        var token: Range<Int>
        var lineEnd: Int
    }
    struct Assignment {
        var path: [String]
        var context: [String]
        var keyStart: Int
        var value: Range<Int>
        var lineEnd: Int
    }
    var headers: [Header] = []
    var assignments: [Assignment] = []
    var newline = "\n"

    init(bytes: [UInt8]) throws {
        var start = 0
        var context: [String] = []
        var sawNewline = false
        while start < bytes.count {
            let lf = bytes[start...].firstIndex(of: 0x0A)
            let lineEnd = lf.map { $0 + 1 } ?? bytes.count
            var end = lf ?? bytes.count
            if end > start, bytes[end - 1] == 0x0D { end -= 1 }
            if let lf, !sawNewline {
                newline = lf > start && bytes[lf - 1] == 0x0D ? "\r\n" : "\n"
                sawNewline = true
            }
            defer { start = lineEnd }
            var first = start
            while first < end, Self.space(bytes[first]) { first += 1 }
            if first == end || bytes[first] == 0x23 { continue }
            if bytes[first] == 0x5B {
                guard first + 1 < end, bytes[first + 1] != 0x5B,
                      let close = bytes[first..<end].firstIndex(of: 0x5D) else { throw PresetEditError.unsupportedSyntax }
                context = try Self.path(bytes[(first + 1)..<close])
                var tail = close + 1
                while tail < end, Self.space(bytes[tail]) { tail += 1 }
                guard tail == end || bytes[tail] == 0x23 else { throw PresetEditError.unsupportedSyntax }
                headers.append(Header(path: context, token: first..<(close + 1), lineEnd: lineEnd))
            } else {
                guard let equals = bytes[first..<end].firstIndex(of: 0x3D) else { throw PresetEditError.unsupportedSyntax }
                let key = try Self.path(bytes[first..<equals])
                var valueStart = equals + 1
                while valueStart < end, Self.space(bytes[valueStart]) { valueStart += 1 }
                let valueEnd = try Self.valueEnd(bytes, start: valueStart, end: end)
                assignments.append(Assignment(path: context + key, context: context, keyStart: first, value: valueStart..<valueEnd, lineEnd: lineEnd))
            }
        }
    }

    private static func space(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 }

    private static func path(_ bytes: ArraySlice<UInt8>) throws -> [String] {
        let parts = bytes.split(separator: 0x2E, omittingEmptySubsequences: false)
        return try parts.map { part in
            let key = part.drop(while: space).reversed().drop(while: space).reversed()
            guard !key.isEmpty, key.allSatisfy({ (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) || $0 == 0x5F || $0 == 0x2D }) else {
                throw PresetEditError.unsupportedSyntax
            }
            return String(decoding: key, as: UTF8.self)
        }
    }

    /// Recognize only single-line lexical boundaries. The official validator
    /// owns escapes, types and grammar. No multiline or array-table state exists.
    private static func valueEnd(_ bytes: [UInt8], start: Int, end: Int) throws -> Int {
        var i = start
        var quote: UInt8?
        var depth = 0
        while i < end {
            let byte = bytes[i]
            if let current = quote {
                if byte == 0x5C, current == 0x22 { i += 2; continue }
                if byte == current { quote = nil }
            } else {
                if byte == 0x23 { break }
                if byte == 0x22 || byte == 0x27 {
                    guard i + 2 >= end || bytes[i + 1] != byte || bytes[i + 2] != byte else { throw PresetEditError.unsupportedSyntax }
                    quote = byte
                } else if byte == 0x5B || byte == 0x7B { depth += 1 }
                else if byte == 0x5D || byte == 0x7D { depth -= 1 }
            }
            i += 1
        }
        guard quote == nil, depth == 0 else { throw PresetEditError.unsupportedSyntax }
        while i > start, space(bytes[i - 1]) { i -= 1 }
        return i
    }
}
