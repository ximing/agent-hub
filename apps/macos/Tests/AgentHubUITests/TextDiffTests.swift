import AgentHubUI
import XCTest

final class TextDiffTests: XCTestCase {
    func testReplacementAndInsertionProduceUnifiedLinesAndStats() {
        let diff = TextDiff(old: "Start\nOld\nEnd", new: "Start\nNew\nAdded\nEnd")
        XCTAssertEqual(
            diff.lines.map { ($0.prefix, $0.text) }.map { "\($0.0)\($0.1)" },
            [" Start", "-Old", "+New", "+Added", " End"]
        )
        XCTAssertEqual(diff.additions, 2)
        XCTAssertEqual(diff.deletions, 1)
        XCTAssertTrue(diff.hasChanges)

        XCTAssertEqual(diff.lines[1].oldLineNumber, 2)
        XCTAssertNil(diff.lines[1].newLineNumber)
        XCTAssertNil(diff.lines[2].oldLineNumber)
        XCTAssertEqual(diff.lines[2].newLineNumber, 2)
        XCTAssertEqual(diff.lines[4].oldLineNumber, 3)
        XCTAssertEqual(diff.lines[4].newLineNumber, 4)
        XCTAssertEqual(Set(diff.lines.map(\.id)).count, diff.lines.count)
    }

    func testUnchangedBodyIsAllContextIncludingInteriorBlankLine() {
        let diff = TextDiff(old: "same\n\nlast", new: "same\n\nlast")
        XCTAssertEqual(diff.lines.map(\.kind), [.context, .context, .context])
        XCTAssertEqual(diff.lines.map(\.text), ["same", "", "last"])
        XCTAssertEqual(diff.additions, 0)
        XCTAssertEqual(diff.deletions, 0)
        XCTAssertFalse(diff.hasChanges)
    }

    func testEmptyBodiesDoNotCreatePhantomLines() {
        let bothEmpty = TextDiff(old: "", new: "")
        XCTAssertTrue(bothEmpty.lines.isEmpty)
        XCTAssertFalse(bothEmpty.hasChanges)

        let added = TextDiff(old: "", new: "first\nsecond")
        XCTAssertEqual(added.lines.map(\.kind), [.addition, .addition])
        XCTAssertEqual(added.lines.map(\.text), ["first", "second"])
        XCTAssertEqual(added.lines.map(\.newLineNumber), [1, 2])

        let deleted = TextDiff(old: "first\nsecond", new: "")
        XCTAssertEqual(deleted.lines.map(\.kind), [.deletion, .deletion])
        XCTAssertEqual(deleted.lines.map(\.text), ["first", "second"])
        XCTAssertEqual(deleted.lines.map(\.oldLineNumber), [1, 2])
    }

    func testFinalNewlineDoesNotAddAnExtraContextLine() {
        let diff = TextDiff(old: "one\n", new: "one\n")
        XCTAssertEqual(diff.lines.count, 1)
        XCTAssertEqual(diff.lines[0].kind, .context)
        XCTAssertEqual(diff.lines[0].text, "one")
        XCTAssertTrue(diff.lines[0].hasNewline)
    }

    func testFinalNewlineOnlyChangeIsVisible() {
        let diff = TextDiff(old: "one", new: "one\n")
        XCTAssertEqual(diff.lines.map(\.kind), [.deletion, .addition])
        XCTAssertEqual(diff.lines.map(\.text), ["one", "one"])
        XCTAssertEqual(diff.lines.map(\.hasNewline), [false, true])
        XCTAssertEqual(diff.additions, 1)
        XCTAssertEqual(diff.deletions, 1)
    }

    func testAddedAndDeletedTrailingBlankLinesAreRetained() {
        let added = TextDiff(old: "one\n", new: "one\n\n")
        XCTAssertEqual(added.lines.map(\.kind), [.context, .addition])
        XCTAssertEqual(added.lines[1].text, "")
        XCTAssertEqual(added.lines[1].newLineNumber, 2)
        XCTAssertTrue(added.lines[1].hasNewline)

        let deleted = TextDiff(old: "one\n\n", new: "one\n")
        XCTAssertEqual(deleted.lines.map(\.kind), [.context, .deletion])
        XCTAssertEqual(deleted.lines[1].text, "")
        XCTAssertEqual(deleted.lines[1].oldLineNumber, 2)
        XCTAssertTrue(deleted.lines[1].hasNewline)
    }

    func testBlankBodyIsDifferentFromEmptyBody() {
        let diff = TextDiff(old: "", new: "\n")
        XCTAssertEqual(diff.lines.count, 1)
        XCTAssertEqual(diff.lines[0].kind, .addition)
        XCTAssertEqual(diff.lines[0].text, "")
        XCTAssertTrue(diff.lines[0].hasNewline)
    }

    func testRepeatedLinesHaveDeterministicDeletionBeforeAddition() {
        let diff = TextDiff(old: "a\nb\n", new: "b\na\n")
        XCTAssertEqual(diff.lines.map { $0.prefix + $0.text }, ["-a", " b", "+a"])
        XCTAssertEqual(diff.additions, 1)
        XCTAssertEqual(diff.deletions, 1)
    }
}
