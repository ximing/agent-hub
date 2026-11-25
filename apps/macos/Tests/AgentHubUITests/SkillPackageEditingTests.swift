import AgentHubCore
@testable import AgentHubUI
import Foundation
import XCTest

final class SkillPackageEditingTests: XCTestCase {
    func testFrontmatterDelegatesCoreDialectAndPreservesBody() {
        let valid = "---\nname: review\ndescription: >-\n  Review code\n  carefully\ndisable-model-invocation: true\n---\n\n你好 🙂\n"
        let parsed = SkillPackageEditing.frontmatter(valid)
        XCTAssertEqual(parsed.name, "review")
        XCTAssertEqual(parsed.description, "Review code carefully")
        XCTAssertEqual(parsed.disableModelInvocation, true)
        XCTAssertEqual(parsed.body, "\n你好 🙂\n")
        XCTAssertEqual(parsed.issues, [])

        for invalid in ["plain body", "---\nname: review", "---\nname: [review]\n---\nbody", valid + "\r\n", valid + "\0"] {
            XCTAssertEqual(SkillPackageEditing.frontmatter(invalid), SkillFrontmatterParser.parse(invalid))
            XCTAssertFalse(SkillPackageEditing.frontmatter(invalid).issues.isEmpty)
        }
    }

    func testPreviewKeepsParserThenSlugThenDescriptionIssueOrder() {
        let invalid = "---\nname: other\ndescription: \"\"\nname: repeated\n---\nBody\n"
        XCTAssertEqual(SkillPackageEditing.issues(files: [file("SKILL.md", invalid)], slug: "review"), [
            "description is empty",
            "YAML frontmatter repeats a key",
            "SKILL.md 的 name（other）必须等于 slug（review）。",
            "SKILL.md 的 description 不能为空。",
        ])
        XCTAssertEqual(SkillPackageEditing.issues(files: [file("nested/SKILL.md", "")], slug: "review"), [
            "所选目录不是技能根：根上没有 SKILL.md。",
        ])
        XCTAssertEqual(SkillPackageEditing.issues(files: [file("SKILL.md", "---\ndescription: Hello\n---\n")], slug: "review"), [
            "SKILL.md frontmatter 不合法：缺少 name",
        ])
    }

    func testPreviewAppendsOrderedCoreStructuralDiagnostics() {
        let markdown = SkillPackageEditor.manualTemplate(slug: "other", description: "Hello")
        let files = [file("SKILL.md", markdown), file("./bad.txt", "a\0\r\nb")]
        XCTAssertEqual(SkillPackageEditing.issues(files: files, slug: "review"), [
            "SKILL.md 的 name（other）必须等于 slug（review）。",
            "相对路径不合法：./bad.txt",
            "文件不是 UTF-8 文本：./bad.txt",
            "文件含有 CR，Skill 包只接受 LF：./bad.txt",
        ])
    }

    func testEditingPreservesMetadataUTF8AndExecutableFlag() throws {
        let original = SkillPackageEditor.manualDraft(slug: "review", description: "Hello")
        let added = try SkillPackageEditing.add(original, relativePath: "scripts/运行.sh", text: "echo 你好 🙂\n", executable: true)
        let replaced = try SkillPackageEditing.replace(added, relativePath: "scripts/运行.sh", text: "echo 再见 🙂\n")
        XCTAssertEqual(replaced.suggestedSlug, original.suggestedSlug)
        XCTAssertEqual(replaced.description, original.description)
        let script = try XCTUnwrap(replaced.file("scripts/运行.sh"))
        XCTAssertEqual(script.text, "echo 再见 🙂\n")
        XCTAssertEqual(script.byteLength, "echo 再见 🙂\n".utf8.count)
        XCTAssertEqual(script.mediaType, "text/x-shellscript")
        XCTAssertTrue(script.executable)
        let toggled = try SkillPackageEditing.setExecutable(replaced, relativePath: script.relativePath, executable: false)
        XCTAssertEqual(toggled.file(script.relativePath)?.executable, false)
        let removed = try SkillPackageEditing.remove(toggled, relativePath: script.relativePath)
        XCTAssertEqual(removed, original)
    }

    func testIntakeMessagesKeepChineseMappingAndTransportText() {
        XCTAssertEqual(SkillPackageEditing.intakeMessage(SkillIntakeError.cannotRemoveSkillMarkdown), "不能删除根上的 SKILL.md。")
        XCTAssertEqual(SkillPackageEditing.intakeMessage(SkillIntakeError.transport("not implemented upstream")), "not implemented upstream")
        XCTAssertEqual(SkillPackageEditing.intakeMessage(SkillIntakeError.notUTF8(path: "bad.txt")), "文件不是 UTF-8 文本：bad.txt")
    }

    private func file(_ path: String, _ text: String) -> SkillPackageFile {
        SkillPackageFile(relativePath: path, text: text, mediaType: "text/plain", executable: false)
    }
}

@MainActor
final class SkillPackageEditorDraftTests: XCTestCase {
    func testFailedEditsPreserveDraftSelectionBodyAndContent() {
        let session = SessionModel { _ in FakeHub() }
        let editor = AssetEditorModel(session: session)
        editor.beginNewDraft(kind: .skill)
        editor.addSkillFile(relativePath: "notes.txt", text: "original\n", executable: true)
        let files = editor.skillFiles
        let body = editor.body
        let content = editor.content
        let selection = editor.selectedSkillPath
        let failures: [(SkillIntakeError, () -> Void)] = [
            (.invalidRelativePath("C:/file"), { editor.addSkillFile(relativePath: "C:/file", text: "new", executable: false) }),
            (.invalidRelativePath("notes.txt"), { editor.addSkillFile(relativePath: "notes.txt", text: "duplicate", executable: false) }),
            (.cannotRemoveSkillMarkdown, { editor.removeSkillFile(relativePath: "SKILL.md") }),
            (.invalidRelativePath("missing.txt"), { editor.setSkillExecutable(relativePath: "missing.txt", executable: false) }),
            (.notUTF8(path: "notes.txt"), { editor.replaceSkillFile(relativePath: "notes.txt", text: "a\0b") }),
            (.carriageReturn(path: "notes.txt"), { editor.replaceSkillFile(relativePath: "notes.txt", text: "a\r\nb") }),
            (.fileTooLarge(path: "notes.txt", byteLength: SkillPackageLimits.maxFileBytes + 1), {
                editor.replaceSkillFile(relativePath: "notes.txt", text: String(repeating: "a", count: SkillPackageLimits.maxFileBytes + 1))
            }),
        ]
        for (expected, action) in failures {
            action()
            XCTAssertEqual(editor.skillIntakeMessage, expected.errorDescription)
            XCTAssertEqual(editor.skillFiles, files)
            XCTAssertEqual(editor.body, body)
            XCTAssertEqual(editor.content, content)
            XCTAssertEqual(editor.selectedSkillPath, selection)
        }
        editor.setSkillExecutable(relativePath: "notes.txt", executable: false)
        XCTAssertNil(editor.skillIntakeMessage)
        XCTAssertEqual(editor.skillFiles.first { $0.relativePath == "notes.txt" }?.executable, false)
    }

    func testChinesePlainDescriptionCanBeSavedWithoutRewritingMarkdown() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        app.editor.beginNewDraft(kind: .skill)
        app.editor.title = "渐进式展开"
        app.editor.slug = "progressive-disclosure"
        let markdown = "---\nname: progressive-disclosure\ndescription: 把目标项目改造成 Codex、Claude Code 都能渐进式加载的指令布局。\n---\n\n# 渐进式展开\n"
        let saved = try ModelTestFixtures.skillRevision(
            assetID: ModelTestIDs.skillAsset, id: ModelTestIDs.revision2, body: markdown
        )
        fake.createAssetResult = .success(try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill", head: nil))
        fake.createRevisionResult = .success(saved)
        fake.assetResults[ModelTestIDs.skillAsset] = .success(
            try ModelTestFixtures.asset(id: ModelTestIDs.skillAsset, kind: "skill", head: ModelTestIDs.revision2)
        )
        fake.revisionResults["\(ModelTestIDs.skillAsset)/\(ModelTestIDs.revision2)"] = .success(saved)
        app.editor.body = markdown
        XCTAssertEqual(app.editor.skillIssues, [])
        let revision = await app.editor.createAssetAndRevision()
        XCTAssertEqual(revision, saved)
        XCTAssertNil(app.editor.failure)
        XCTAssertEqual(fake.revisionRequests.count, 1)
        XCTAssertEqual(app.editor.body, markdown)
    }

    func testDirectBodyEditsExposeLimitsAndPreventSavingWithoutDiscardingText() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        app.editor.beginNewDraft(kind: .skill)
        app.editor.title = "Review"
        app.editor.slug = "review"
        let markdown = SkillPackageEditor.manualTemplate(slug: "review", description: "Hello")
        let oversized = markdown + String(repeating: "a", count: SkillPackageLimits.maxFileBytes + 1 - markdown.utf8.count)
        app.editor.body = oversized
        XCTAssertEqual(app.editor.skillIssues, [
            "文件超过 1 MiB：SKILL.md（1048577 字节）",
        ])
        let revision = await app.editor.createAssetAndRevision()
        XCTAssertNil(revision)
        XCTAssertEqual(app.editor.failure?.code, "INVALID_REQUEST")
        XCTAssertEqual(app.editor.failure?.message, "文件超过 1 MiB：SKILL.md（1048577 字节）")
        XCTAssertTrue(fake.revisionRequests.isEmpty)
        XCTAssertEqual(app.editor.body, oversized)
        app.editor.body = markdown
        XCTAssertEqual(app.editor.skillIssues, [])
    }
}
