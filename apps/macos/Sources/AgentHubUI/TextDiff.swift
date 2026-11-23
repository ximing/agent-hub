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
    public init(old: String, new: String) {
        let oldLines = Self.sourceLines(in: old)
        let newLines = Self.sourceLines(in: new)
        self.lines = Self.compare(oldLines, newLines)
    }

    private struct SourceLine: Equatable {
        let text: String
        let hasNewline: Bool
    }

    private static func sourceLines(in text: String) -> [SourceLine] {
        guard !text.isEmpty else {
            return []
        }
        let parts = text.split(separator: "\n", omittingEmptySubsequences: false)
        let endsWithNewline = text.hasSuffix("\n")
        let count = parts.count - (endsWithNewline ? 1 : 0)
        return (0..<count).map { index in
            SourceLine(
                text: String(parts[index]),
                hasNewline: index < count - 1 || endsWithNewline
            )
        }
    }

    private static func compare(_ old: [SourceLine], _ new: [SourceLine]) -> [Line] {
        let columns = new.count + 1
        var lcs = Array(repeating: 0, count: (old.count + 1) * columns)

        if !old.isEmpty && !new.isEmpty {
            for oldIndex in stride(from: old.count - 1, through: 0, by: -1) {
                for newIndex in stride(from: new.count - 1, through: 0, by: -1) {
                    let index = oldIndex * columns + newIndex
                    if old[oldIndex] == new[newIndex] {
                        lcs[index] = lcs[(oldIndex + 1) * columns + newIndex + 1] + 1
                    } else {
                        lcs[index] = max(
                            lcs[(oldIndex + 1) * columns + newIndex],
                            lcs[oldIndex * columns + newIndex + 1]
                        )
                    }
                }
            }
        }

        var result: [Line] = []
        var oldIndex = 0
        var newIndex = 0

        func append(_ kind: Line.Kind, _ source: SourceLine, oldNumber: Int?, newNumber: Int?) {
            result.append(
                Line(
                    id: result.count,
                    kind: kind,
                    text: source.text,
                    oldLineNumber: oldNumber,
                    newLineNumber: newNumber,
                    hasNewline: source.hasNewline
                )
            )
        }

        while oldIndex < old.count || newIndex < new.count {
            if oldIndex < old.count, newIndex < new.count, old[oldIndex] == new[newIndex] {
                append(.context, old[oldIndex], oldNumber: oldIndex + 1, newNumber: newIndex + 1)
                oldIndex += 1
                newIndex += 1
            } else if oldIndex < old.count,
                      newIndex == new.count
                        || lcs[(oldIndex + 1) * columns + newIndex] >= lcs[oldIndex * columns + newIndex + 1] {
                // On an LCS tie, emit the deletion first so replacements read as `-` then `+`.
                append(.deletion, old[oldIndex], oldNumber: oldIndex + 1, newNumber: nil)
                oldIndex += 1
            } else {
                append(.addition, new[newIndex], oldNumber: nil, newNumber: newIndex + 1)
                newIndex += 1
            }
        }
        return result
    }
}
