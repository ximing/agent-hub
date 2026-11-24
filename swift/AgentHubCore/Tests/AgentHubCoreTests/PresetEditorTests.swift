import Foundation
import XCTest
@testable import AgentHubCore

final class PresetEditorTests: XCTestCase {
    func testTableChangesOnlyValueTokens() throws {
        let original = "# e\u{301} 😀\r\n  [ tui . presets . 4 ] # slot\r\n  input\t= 'old'  # input note\r\nlabel = \"before\"\t# label note\r\nextra = {enabled = true, items = [1, 2]}\r\n[other]\r\nlast = \"é\""
        let output = try PresetEditor.update(text: original, slot: 4, input: "中😀", label: "after")
        let expected = original.replacingOccurrences(of: "'old'", with: "\"中😀\"")
            .replacingOccurrences(of: "\"before\"", with: "\"after\"")
        assertBytes(output, expected)
        XCTAssertFalse(output.hasSuffix("\n"))
        try assertValues(output, input: "中😀", label: "after")
        let patches = try PresetPatchPlanner(text: original, slot: 4).plan(input: "中😀", label: "after")
        XCTAssertEqual(patches.count, 2)
        XCTAssertEqual(patches.map { String(decoding: Array(original.utf8)[$0.range], as: UTF8.self) }, ["'old'", "\"before\""])
        try assertPreserved(original, output: output, patches: patches)
    }

    func testDottedFormsAndMissingEitherKey() throws {
        for (header, prefix) in [("", "tui . presets . 4 . "), ("[tui]\n", "presets.4."), ("[tui.presets]\n", "4."), ("[tui.presets.4]\n", "")] {
            for existing in ["input", "label"] {
                let original = header + prefix + existing + " = 'original' # owned value comment\nnote = 'outside'\n[other]\nkeep = true"
                let output = try PresetEditor.update(text: original, slot: 4, input: "new input", label: "new label")
                try assertValues(output, input: "new input", label: "new label")
                XCTAssertTrue(output.contains(" # owned value comment\n"))
                XCTAssertTrue(output.contains("note = 'outside'\n[other]\nkeep = true"))
                let plan = try PresetPatchPlanner(text: original, slot: 4).plan(input: "new input", label: "new label")
                try assertPreserved(original, output: output, patches: plan)
                let baseline = baseline(try PresetEditor.snapshot(text: original, slot: 4))
                let restored = try PresetEditor.restore(text: output, slot: 4, baseline: baseline)
                let snapshot = try PresetEditor.snapshot(text: restored, slot: 4)
                XCTAssertEqual(snapshot.input, existing == "input" ? "original" : nil)
                XCTAssertEqual(snapshot.label, existing == "label" ? "original" : nil)
                XCTAssertTrue(restored.contains("# owned value comment"))
                XCTAssertTrue(restored.contains("note = 'outside'\n[other]\nkeep = true"))
            }
        }
    }

    func testMissingBothKeysAndNoTable() throws {
        for original in ["", "# config", "other = 'stay'\r\n", "[tui.presets.4] # exists\r\nnote = 'stay'", "tui.presets.4.note = 'stay'", "[tui]\npresets.4.note = 'stay'\n"] {
            let before = try PresetEditor.snapshot(text: original, slot: 4)
            let output = try PresetEditor.update(text: original, slot: 4, input: "prompt", label: "label")
            try assertValues(output, input: "prompt", label: "label")
            let patches = try PresetPatchPlanner(text: original, slot: 4).plan(input: "prompt", label: "label")
            XCTAssertTrue(patches.allSatisfy { $0.range.isEmpty })
            try assertPreserved(original, output: output, patches: patches)
            let restored = try PresetEditor.restore(text: output, slot: 4, baseline: baseline(before))
            let after = try TomlSyntaxValidating.snapshot(text: restored, slot: 4)
            XCTAssertFalse(after.inputPresent)
            XCTAssertFalse(after.labelPresent)
            XCTAssertEqual(after.tableExisted, before.tableExisted)
            if original.contains("stay") { XCTAssertTrue(restored.contains("'stay'")) }
            if original.contains("#") { XCTAssertTrue(restored.contains(original.contains("# config") ? "# config" : "# exists")) }
        }
    }

    func testRestoreAddsOriginalMissingFromCurrent() throws {
        let before = "[tui.presets.4]\ninput='original'\nlabel='original label'\n"
        let current = "[tui.presets.4] # keep header\n# user removed managed keys\nnote = 'added later'"
        let output = try PresetEditor.restore(text: current, slot: 4, baseline: baseline(try PresetEditor.snapshot(text: before, slot: 4)))
        try assertValues(output, input: "original", label: "original label")
        XCTAssertTrue(output.contains("# keep header"))
        XCTAssertTrue(output.contains("# user removed managed keys\nnote = 'added later'"))
    }

    func testRestoreDropsOnlyOwnedTokensAndPreservesComments() throws {
        let current = "# leading\r\n  [tui.presets.4] # header comment\r\n# inside comment\r\n input = 'managed'  # input comment\r\nlabel = 'managed label'\t# label comment\r\n\r\n[other]\r\nkeep=true"
        let absent = PresetSnapshot(input: nil, label: nil, inputPresent: false, labelPresent: false, tableExisted: false)
        let output = try PresetEditor.restore(text: current, slot: 4, baseline: baseline(absent))
        assertBytes(output, "# leading\r\n   # header comment\r\n# inside comment\r\n   # input comment\r\n\t# label comment\r\n\r\n[other]\r\nkeep=true")
        XCTAssertFalse(try TomlSyntaxValidating.snapshot(text: output, slot: 4).tableExisted)
    }

    func testRestoreKeepsTableWhenUnmanagedKeyOrSubtableWasAdded() throws {
        let absent = PresetSnapshot(input: nil, label: nil, inputPresent: false, labelPresent: false, tableExisted: false)
        for tail in ["note='later'\n", "[tui.presets.4.extra]\nkeep=true\n"] {
            let current = "[tui.presets.4]\ninput='managed' # preserve\nlabel='managed'\n" + tail
            let output = try PresetEditor.restore(text: current, slot: 4, baseline: baseline(absent))
            XCTAssertTrue(output.contains("[tui.presets.4]"))
            XCTAssertTrue(output.contains(tail))
            XCTAssertTrue(output.contains("# preserve"))
            XCTAssertFalse(try PresetEditor.snapshot(text: output, slot: 4).inputPresent)
        }
    }

    func testEscapesAndUnicodeAreComparedAsUTF8() throws {
        let before = "[tui.presets.4]\ninput = \"\\u00e9\"\nlabel = \"e\\u0301\"\nnote='e\u{301}'"
        let snapshot = try PresetEditor.snapshot(text: before, slot: 4)
        assertBytes(try XCTUnwrap(snapshot.input), "é")
        assertBytes(try XCTUnwrap(snapshot.label), "e\u{301}")
        XCTAssertEqual(snapshot.input, snapshot.label) // Swift equality normalizes.
        XCTAssertFalse(PresetPatchPlanner.sameBytes(snapshot.input, snapshot.label))
        let input = "e\u{301}😀\"\\\n\r\t\0\u{7F}\u{1B}\u{8}\u{C}"
        let output = try PresetEditor.update(text: before, slot: 4, input: input, label: "é")
        try assertValues(output, input: input, label: "é")
        XCTAssertTrue(output.hasSuffix("note='e\u{301}'"))
        let restored = try PresetEditor.restore(text: output, slot: 4, baseline: baseline(snapshot))
        try assertValues(restored, input: "é", label: "e\u{301}")
    }

    func testRejectsUnsupportedValidSyntaxAndDecoys() throws {
        let forms = [
            "note = \"\"\"\n[tui.presets.4]\ninput = 'fake'\n\"\"\"\n",
            "note = '''\n[tui.presets.4]\ninput = 'fake'\n'''\n",
            "[\"tui\".presets.4]\ninput='old'\nlabel='old'",
            "\"tui\".presets.4.input='old'\ntui.presets.4.label='old'",
            "tui={presets={4={input='old',label='old'}}}",
            "[tui.presets.4]\ninput=\"\"\"old\"\"\"\nlabel='old'",
            "items = [\n'fake [tui.presets.4]',\n]\n",
            "[[servers]]\nname='x'\n",
        ]
        for original in forms {
            _ = try TomlSyntaxValidating.snapshot(text: original, slot: 4)
            XCTAssertThrowsError(try PresetEditor.update(text: original, slot: 4, input: "new", label: "new")) { error in
                XCTAssertEqual(error as? PresetEditError, .unsupportedSyntax, original)
            }
            XCTAssertThrowsError(try PresetEditor.snapshot(text: original, slot: 4))
        }
    }

    func testCommentsAndSingleLineStringDecoysDoNotAffectLocation() throws {
        let original = "# [tui.presets.4]\n# input='fake'\nnote = '[tui.presets.4] input=\"fake\" # fake'\n[unrelated]\ninput='outside'\n[tui.presets.4] # ''' fake multiline in comment\ninput = 'old' # \"\"\"\nlabel = \"escaped \\\" # and = sign\"\n"
        let output = try PresetEditor.update(text: original, slot: 4, input: "real", label: "real label")
        try assertValues(output, input: "real", label: "real label")
        XCTAssertTrue(output.hasPrefix(original.components(separatedBy: "[tui.presets.4] #")[0]))
        XCTAssertTrue(output.contains("# ''' fake multiline in comment"))
        XCTAssertTrue(output.contains("# \"\"\""))
    }

    func testRejectsInvalidUnmanagedRegionAndDuplicatesForEveryEntry() throws {
        let badRegions = ["unmanaged=01", "unmanaged=[{nested=01}]", "unmanaged=\"\\q\"", "unmanaged=[{nested=\"\\uD800\"}]", "unmanaged=\"control\u{1}\"", "# control\u{7F}", "unmanaged=1\nunmanaged=2", "[other]\na=1\n[other]\nb=2", "tui.presets.4.input='duplicate'", "[tui.presets.4]\nnote='duplicate table'"]
        let good = "[tui.presets.4]\ninput='old'\nlabel='old'\n"
        for bad in badRegions {
            let original = bad + "\n" + good
            XCTAssertThrowsError(try PresetEditor.snapshot(text: original, slot: 4), bad)
            XCTAssertThrowsError(try PresetEditor.update(text: original, slot: 4, input: "new", label: "new"), bad)
            XCTAssertThrowsError(try PresetEditor.restore(text: original, slot: 4, baseline: baseline(try PresetEditor.snapshot(text: good, slot: 4))), bad)
        }
    }

    func testOnlySlotsZeroThroughNine() throws {
        for slot in [0, 9] {
            let output = try PresetEditor.update(text: "", slot: slot, input: "i", label: "l")
            XCTAssertEqual(try PresetEditor.snapshot(text: output, slot: slot).input, "i")
        }
        for slot in [-1, 10, Int.max] {
            XCTAssertThrowsError(try PresetEditor.update(text: "", slot: slot, input: "i", label: "l")) { error in
                XCTAssertEqual(error as? PresetEditError, .invalidSlot)
            }
        }
    }

    func testRejectsNonStringManagedValueAndConflictingNamespace() {
        for source in ["[tui.presets.4]\ninput=42", "tui.presets.4.label=['a']"] {
            XCTAssertThrowsError(try PresetEditor.snapshot(text: source, slot: 4)) { error in
                XCTAssertEqual(error as? PresetEditError, .unquoted)
            }
        }
        XCTAssertThrowsError(try PresetEditor.update(text: "tui=true", slot: 4, input: "i", label: "l")) { error in
            XCTAssertEqual(error as? PresetEditError, .unsupportedSyntax)
        }
    }

    func testInvalidBaselineAndInvalidPatchFailClosed() throws {
        var invalid = baseline(PresetSnapshot(input: nil, label: nil, inputPresent: false, labelPresent: false, tableExisted: false))
        invalid.originalInputPresent = true
        XCTAssertThrowsError(try PresetEditor.restore(text: "", slot: 4, baseline: invalid))
        XCTAssertThrowsError(try PresetPatchPlanner.apply(patches: [PresetPatch(range: 0..<2, replacement: []), PresetPatch(range: 1..<3, replacement: [])], to: Array("abc".utf8)))
        XCTAssertThrowsError(try PresetPatchPlanner.apply(patches: [PresetPatch(range: 1..<2, replacement: [])], to: Array("é".utf8)))
    }

    private func baseline(_ snapshot: PresetSnapshot) -> OwnershipBaseline {
        OwnershipBaseline(baselineId: "fixture", logicalRoot: "codexUserPresetSlot", relativePath: "4", originallyPresent: snapshot.inputPresent || snapshot.labelPresent, fileOriginallyPresent: true, originalInputPresent: snapshot.inputPresent, originalLabelPresent: snapshot.labelPresent, originalInput: snapshot.input, originalLabel: snapshot.label, tableExisted: snapshot.tableExisted, ownerIds: [], digest: "fixture", createdAt: "fixture")
    }

    private func assertValues(_ text: String, input: String, label: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let snapshot = try TomlSyntaxValidating.snapshot(text: text, slot: 4)
        assertBytes(try XCTUnwrap(snapshot.input), input, file: file, line: line)
        assertBytes(try XCTUnwrap(snapshot.label), label, file: file, line: line)
    }

    private func assertBytes(_ lhs: String, _ rhs: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(Array(lhs.utf8), Array(rhs.utf8), file: file, line: line)
    }

    // Independent byte oracle walks unchanged intervals in both documents.
    private func assertPreserved(_ text: String, output: String, patches: [PresetPatch], file: StaticString = #filePath, line: UInt = #line) throws {
        let before = Array(text.utf8), after = Array(output.utf8)
        var oldOffset = 0, newOffset = 0
        for patch in patches.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            let count = patch.range.lowerBound - oldOffset
            XCTAssertEqual(Array(before[oldOffset..<patch.range.lowerBound]), Array(after[newOffset..<(newOffset + count)]), file: file, line: line)
            oldOffset = patch.range.upperBound
            newOffset += count + patch.replacement.count
        }
        XCTAssertEqual(Array(before[oldOffset...]), Array(after[newOffset...]), file: file, line: line)
    }
}
