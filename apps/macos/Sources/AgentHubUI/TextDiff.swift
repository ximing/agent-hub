import Foundation

/// A deterministic, line-oriented unified diff suitable for read-only SwiftUI views.
public struct TextDiff: Equatable, Sendable {
    public struct Line: Equatable, Identifiable, Sendable {
        public enum Kind: String, Equatable, Sendable {
            case context
            case addition
            case deletion
        }

        /// The zero-based position in the complete diff, unique within this result.
        public let id: Int
        public let kind: Kind
        /// Line contents without the line-feed delimiter.
        public let text: String
        public let oldLineNumber: Int?
        public let newLineNumber: Int?
        /// Whether this source line ended in `\n`, including a final line feed.
        public let hasNewline: Bool

        public var prefix: String {
            switch kind {
            case .context:
                return " "
            case .addition:
                return "+"
            case .deletion:
                return "-"
            }
        }

        fileprivate init(
            id: Int,
            kind: Kind,
            text: String,
            oldLineNumber: Int?,
            newLineNumber: Int?,
            hasNewline: Bool
        ) {
            self.id = id
            self.kind = kind
            self.text = text
            self.oldLineNumber = oldLineNumber
            self.newLineNumber = newLineNumber
            self.hasNewline = hasNewline
        }
    }

    public let lines: [Line]

    public var additions: Int {
        lines.lazy.filter { $0.kind == .addition }.count
    }

    public var deletions: Int {
        lines.lazy.filter { $0.kind == .deletion }.count
    }

    public var hasChanges: Bool {
        lines.contains { $0.kind != .context }
    }

    /// Compares two immutable bodies. Empty bodies have no lines; interior empty lines are retained.
    /// A trailing line feed is metadata on the preceding line rather than a phantom empty line.
    /// This synchronous utility has no size policy; UI callers should use `DiffService`.
    public init(old: String, new: String) {
        self.init(prepared: Prepared(old: old, new: new))
    }

    // Byte equality matters: canonically equivalent Unicode still has distinct source bytes.
    struct SourceLine: Equatable, Sendable {
        let text: String
        let hasNewline: Bool

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.hasNewline == rhs.hasNewline && lhs.text.utf8.elementsEqual(rhs.text.utf8)
        }
    }

    struct Prepared: Sendable {
        let old: [SourceLine]
        let new: [SourceLine]
        let prefixCount: Int
        let suffixCount: Int
        var oldResidualCount: Int { old.count - prefixCount - suffixCount }
        var newResidualCount: Int { new.count - prefixCount - suffixCount }

        init(old: String, new: String) {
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

    init(prepared: Prepared) {
        lines = Self.compare(prepared)
    }

    private static func sourceLines(in text: String) -> [SourceLine] {
        guard !text.isEmpty else { return [] }
        // Split LF bytes, not Characters: CRLF is one Swift grapheme cluster.
        let parts = text.utf8.split(separator: 10, omittingEmptySubsequences: false)
        let endsWithNewline = text.utf8.last == 10
        let count = parts.count - (endsWithNewline ? 1 : 0)
        return (0..<count).map { index in
            SourceLine(text: String(decoding: parts[index], as: UTF8.self),
                       hasNewline: index < count - 1 || endsWithNewline)
        }
    }

    private static func compare(_ prepared: Prepared) -> [Line] {
        let old = prepared.old
        let new = prepared.new
        let prefix = prepared.prefixCount
        let oldEnd = old.count - prepared.suffixCount
        let newEnd = new.count - prepared.suffixCount
        // The standard library chooses equivalent retained-line paths (including repeated lines).
        // Within each resulting edit block, emit deletions before additions. No move inference.
        // Worst-case difference time remains quadratic; DiffService gates the residual size.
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
            result.append(Line(id: result.count, kind: kind, text: source.text,
                               oldLineNumber: oldNumber, newLineNumber: newNumber,
                               hasNewline: source.hasNewline))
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
