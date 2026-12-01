import Foundation

/// A deterministic, line-oriented unified diff. Empty bodies have no lines.
/// A trailing line feed belongs to the preceding line. Callers that need a size cap use `BoundedTextDiff`.
public struct TextDiff: Equatable, Sendable {
    public struct Line: Equatable, Identifiable, Sendable {
        public enum Kind: String, Equatable, Sendable {
            case context
            case addition
            case deletion
        }

        public let id: Int
        public let kind: Kind
        public let text: String
        public let oldLineNumber: Int?
        public let newLineNumber: Int?
        public let hasNewline: Bool

        public var prefix: String {
            switch kind {
            case .context: return " "
            case .addition: return "+"
            case .deletion: return "-"
            }
        }

        fileprivate init(id: Int, kind: Kind, text: String, oldLineNumber: Int?, newLineNumber: Int?, hasNewline: Bool) {
            self.id = id
            self.kind = kind
            self.text = text
            self.oldLineNumber = oldLineNumber
            self.newLineNumber = newLineNumber
            self.hasNewline = hasNewline
        }
    }

    public let lines: [Line]

    public var additions: Int { lines.lazy.filter { $0.kind == .addition }.count }
    public var deletions: Int { lines.lazy.filter { $0.kind == .deletion }.count }
    public var hasChanges: Bool { lines.contains { $0.kind != .context } }

    public init(old: String, new: String) {
        self.init(prepared: Prepared(old: old, new: new))
    }

    struct SourceLine: Equatable, Sendable {
        let text: String
        let hasNewline: Bool

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.hasNewline == rhs.hasNewline && lhs.text.utf8.elementsEqual(rhs.text.utf8)
        }
    }

    public struct Prepared: Sendable {
        let old: [SourceLine]
        let new: [SourceLine]
        public let prefixCount: Int
        public let suffixCount: Int
        public var oldResidualCount: Int { old.count - prefixCount - suffixCount }
        public var newResidualCount: Int { new.count - prefixCount - suffixCount }

        public init(old: String, new: String) {
            self.old = TextDiff.sourceLines(in: old)
            self.new = TextDiff.sourceLines(in: new)
            var prefix = 0
            while prefix < self.old.count && prefix < self.new.count && self.old[prefix] == self.new[prefix] {
                prefix += 1
            }
            var suffix = 0
            while suffix < self.old.count - prefix && suffix < self.new.count - prefix
                && self.old[self.old.count - suffix - 1] == self.new[self.new.count - suffix - 1] {
                suffix += 1
            }
            prefixCount = prefix
            suffixCount = suffix
        }
    }

    public init(prepared: Prepared) {
        lines = Self.compare(prepared)
    }

    static func sourceLines(in text: String) -> [SourceLine] {
        guard !text.isEmpty else { return [] }
        let parts = text.utf8.split(separator: 10, omittingEmptySubsequences: false)
        let endsWithNewline = text.utf8.last == 10
        let count = parts.count - (endsWithNewline ? 1 : 0)
        return (0..<count).map { index in
            SourceLine(
                text: String(decoding: parts[index], as: UTF8.self),
                hasNewline: index < count - 1 || endsWithNewline
            )
        }
    }

    private static func compare(_ prepared: Prepared) -> [Line] {
        let old = prepared.old
        let new = prepared.new
        let prefix = prepared.prefixCount
        let oldEnd = old.count - prepared.suffixCount
        let newEnd = new.count - prepared.suffixCount
        let changes = Array(new[prefix..<newEnd]).difference(from: Array(old[prefix..<oldEnd]))
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in changes {
            switch change {
            case .remove(let offset, _, _): removed.insert(prefix + offset)
            case .insert(let offset, _, _): inserted.insert(prefix + offset)
            }
        }
        var result: [Line] = []
        result.reserveCapacity(old.count + inserted.count)
        var oldIndex = 0
        var newIndex = 0
        func append(_ kind: Line.Kind, _ source: SourceLine, oldNumber: Int?, newNumber: Int?) {
            result.append(Line(
                id: result.count, kind: kind, text: source.text,
                oldLineNumber: oldNumber, newLineNumber: newNumber, hasNewline: source.hasNewline
            ))
        }
        while oldIndex < old.count || newIndex < new.count {
            if removed.contains(oldIndex) {
                append(.deletion, old[oldIndex], oldNumber: oldIndex + 1, newNumber: nil)
                oldIndex += 1
            } else if inserted.contains(newIndex) {
                append(.addition, new[newIndex], oldNumber: nil, newNumber: newIndex + 1)
                newIndex += 1
            } else {
                append(.context, old[oldIndex], oldNumber: oldIndex + 1, newNumber: newIndex + 1)
                oldIndex += 1
                newIndex += 1
            }
        }
        return result
    }
}

public enum BoundedTextDiff {
    public static let maximumInputUTF8Bytes = 2 * 1_024 * 1_024
    public static let maximumLinesPerSide = 20_000
    public static let maximumResidualProduct = 2_000_000

    public enum Limit: Equatable, Sendable {
        case inputBytes
        case lineCount
        case residualProduct
    }

    public enum Evaluation: Equatable, Sendable {
        case ready(TextDiff)
        case tooLarge(Limit)
        case canceled
    }

    public static func evaluate(old: String, new: String, isCancelled: () -> Bool = { false }) -> Evaluation {
        if isCancelled() { return .canceled }
        let oldBytes = old.utf8.count
        if oldBytes > maximumInputUTF8Bytes || new.utf8.count > maximumInputUTF8Bytes - oldBytes {
            return .tooLarge(.inputBytes)
        }
        if exceedsLineLimit(old) || exceedsLineLimit(new) { return .tooLarge(.lineCount) }
        let prepared = TextDiff.Prepared(old: old, new: new)
        if isCancelled() { return .canceled }
        if exceedsProductLimit(prepared.oldResidualCount, prepared.newResidualCount) {
            return .tooLarge(.residualProduct)
        }
        let diff = TextDiff(prepared: prepared)
        return isCancelled() ? .canceled : .ready(diff)
    }

    public static func exceedsProductLimit(_ oldCount: Int, _ newCount: Int) -> Bool {
        newCount > 0 && oldCount > maximumResidualProduct / newCount
    }

    public static func exceedsLineLimit(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        var count = 0
        for byte in text.utf8 where byte == 10 {
            count += 1
            if count > maximumLinesPerSide { return true }
        }
        if text.utf8.last != 10 { count += 1 }
        return count > maximumLinesPerSide
    }
}
