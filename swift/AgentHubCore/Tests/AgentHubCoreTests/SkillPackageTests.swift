import AgentHubCore
import Foundation
import XCTest

final class SkillPackageTests: XCTestCase {
    private var directories: [URL] = []

    override func tearDown() async throws {
        for url in directories {
            try? FileManager.default.removeItem(at: url)
        }
        directories = []
    }

    func testGitHubSkillURLParserAcceptsInwitForms() {
        let expected = GitHubSkillLocation(
            owner: "ximing",
            repo: "inwit",
            ref: "master",
            directory: "skills/inwit"
        )
        let urls = [
            "https://github.com/ximing/inwit/blob/master/skills/inwit",
            "https://github.com/ximing/inwit/tree/master/skills/inwit",
            "https://github.com/ximing/inwit/blob/master/skills/inwit/SKILL.md",
            "https://github.com/ximing/inwit/tree/master/skills/inwit/",
            "http://www.github.com/ximing/inwit.git/blob/master/skills/inwit/SKILL.md?plain=1#readme",
        ]
        for url in urls {
            XCTAssertEqual(GitHubSkillURLParser.parse(url), .success(expected), url)
        }
    }

    func testFrontmatterParsesFoldedInwitDescription() {
        let parsed = SkillFrontmatterParser.parse(foldedInwitSkill())
        XCTAssertEqual(parsed.issues, [])
        XCTAssertEqual(parsed.name, "inwit")
        XCTAssertNil(parsed.disableModelInvocation)
        XCTAssertEqual(
            parsed.description,
            "Operate the Inwit learning app over HTTP: capture notes, create documents, chat-to-cards, review queues, search, topics, maps, and jobs.\n"
        )
        XCTAssertTrue(parsed.description?.contains("Operate the Inwit learning app over HTTP") == true)
        XCTAssertTrue(parsed.body.contains("# Inwit"))
        XCTAssertTrue(parsed.body.contains("body"))
    }

    func testFrontmatterParsesScalarsAndBlockChomping() {
        let quoted = SkillFrontmatterParser.parse("""
        ---
        name: "inwit"
        description: 'it''s fine'
        disable-model-invocation: false
        ---

        Body
        """)
        XCTAssertEqual(quoted.issues, [])
        XCTAssertEqual(quoted.name, "inwit")
        XCTAssertEqual(quoted.description, "it's fine")
        XCTAssertEqual(quoted.disableModelInvocation, false)
        XCTAssertTrue(quoted.body.contains("Body"))

        let folded = SkillFrontmatterParser.parse("""
        ---
        name: inwit
        description: >-
          alpha
          beta
        ---
        """)
        XCTAssertEqual(folded.description, "alpha beta")

        let literal = SkillFrontmatterParser.parse("""
        ---
        name: inwit
        description: |
          one
          two
        ---
        """)
        XCTAssertEqual(literal.description, "one\ntwo\n")

        let stripped = SkillFrontmatterParser.parse("""
        ---
        name: inwit
        description: |-
          one
          two
        ---
        """)
        XCTAssertEqual(stripped.description, "one\ntwo")

        let paragraph = SkillFrontmatterParser.parse("""
        ---
        name: inwit
        description: >
          alpha

          beta
        ---
        """)
        XCTAssertEqual(paragraph.description, "alpha\nbeta\n")
    }

    func testFrontmatterFailureStillReturnsBody() {
        let parsed = SkillFrontmatterParser.parse("""
        ---
        name: [unterminated
        ---

        marker
        """)
        XCTAssertFalse(parsed.issues.isEmpty)
        XCTAssertNil(parsed.name)
        XCTAssertTrue(parsed.body.contains("marker"))

        let unclosed = SkillFrontmatterParser.parse("---\nname: inwit\nno close")
        XCTAssertFalse(unclosed.issues.isEmpty)
        XCTAssertTrue(unclosed.body.contains("name: inwit"))
    }

    func testLocalDirectoryReadsExecutableBitAndPreservesText() throws {
        let root = try makeRoot("not-the-slug")
        let skill = foldedInwitSkill()
        try skill.write(to: root.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        let scripts = root.appendingPathComponent("scripts", isDirectory: true)
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        let executable = scripts.appendingPathComponent("inwit.mjs")
        try "console.log(1)\n".write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let shell = scripts.appendingPathComponent("run.sh")
        try "echo hi\n".write(to: shell, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: shell.path)
        let references = root.appendingPathComponent("references", isDirectory: true)
        try FileManager.default.createDirectory(at: references, withIntermediateDirectories: true)
        try "# Open\n".write(to: references.appendingPathComponent("open.md"), atomically: true, encoding: .utf8)
        try "junk".write(to: root.appendingPathComponent(".DS_Store"), atomically: true, encoding: .utf8)
        try "junk".write(to: references.appendingPathComponent(".DS_Store"), atomically: true, encoding: .utf8)

        let draft = try LocalSkillDirectory.read(url: root)
        XCTAssertEqual(draft.suggestedSlug, "inwit")
        XCTAssertTrue(draft.description.contains("Operate the Inwit learning app over HTTP"))
        XCTAssertEqual(draft.file("SKILL.md")?.text, skill)
        XCTAssertEqual(
            draft.files.map(\.relativePath),
            ["SKILL.md", "references/open.md", "scripts/inwit.mjs", "scripts/run.sh"]
        )
        XCTAssertEqual(draft.file("scripts/inwit.mjs")?.executable, true)
        XCTAssertEqual(draft.file("scripts/inwit.mjs")?.mediaType, "text/javascript")
        XCTAssertEqual(draft.file("scripts/run.sh")?.executable, false)
        XCTAssertEqual(draft.file("scripts/run.sh")?.mediaType, "text/x-shellscript")
        XCTAssertEqual(draft.file("references/open.md")?.mediaType, "text/markdown")
        XCTAssertEqual(draft.file("SKILL.md")?.executable, false)
    }

    func testLocalDirectoryRejectsSymlinkAndMissingSkillMarkdown() throws {
        let linked = try makeRoot("linked-skill")
        try "---\nname: inwit\ndescription: \"Hello\"\n---\n".write(
            to: linked.appendingPathComponent("SKILL.md"),
            atomically: true,
            encoding: .utf8
        )
        try FileManager.default.createSymbolicLink(
            atPath: linked.appendingPathComponent("leak.txt").path,
            withDestinationPath: "missing-target"
        )
        XCTAssertThrowsError(try LocalSkillDirectory.read(url: linked)) { error in
            XCTAssertEqual(error as? SkillIntakeError, .symlinkRejected(path: "leak.txt"))
        }

        let alias = linked.deletingLastPathComponent().appendingPathComponent("skill-alias-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: linked)
        directories.append(alias)
        XCTAssertThrowsError(try LocalSkillDirectory.read(url: alias)) { error in
            guard case .symlinkRejected = error as? SkillIntakeError else {
                return XCTFail("expected symlink rejection, got \(error)")
            }
        }

        let missing = try makeRoot("missing-skill")
        let docs = missing.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try "---\nname: inwit\ndescription: \"Hello\"\n---\n".write(
            to: docs.appendingPathComponent("SKILL.md"),
            atomically: true,
            encoding: .utf8
        )
        XCTAssertThrowsError(try LocalSkillDirectory.read(url: missing)) { error in
            XCTAssertEqual(error as? SkillIntakeError, .missingSkillMarkdown)
        }
    }

    func testLocalDirectoryRejectsNonUTF8AndCarriageReturnButKeepsInvalidFrontmatter() throws {
        let broken = try makeRoot("bad-bytes")
        try "---\nname: inwit\ndescription: \"Hello\"\n---\n".write(
            to: broken.appendingPathComponent("SKILL.md"),
            atomically: true,
            encoding: .utf8
        )
        try Data([0xff, 0xfe]).write(to: broken.appendingPathComponent("bad.bin"))
        XCTAssertThrowsError(try LocalSkillDirectory.read(url: broken)) { error in
            XCTAssertEqual(error as? SkillIntakeError, .notUTF8(path: "bad.bin"))
        }

        let cr = try makeRoot("cr-skill")
        try "---\nname: inwit\ndescription: \"Hello\"\n---\n".write(
            to: cr.appendingPathComponent("SKILL.md"),
            atomically: true,
            encoding: .utf8
        )
        try Data("line\r\n".utf8).write(to: cr.appendingPathComponent("notes.txt"))
        XCTAssertThrowsError(try LocalSkillDirectory.read(url: cr)) { error in
            XCTAssertEqual(error as? SkillIntakeError, .carriageReturn(path: "notes.txt"))
        }

        let fallback = try makeRoot("fallback-dir")
        try "hello\n".write(to: fallback.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        let draft = try LocalSkillDirectory.read(url: fallback)
        XCTAssertEqual(draft.suggestedSlug, "fallback-dir")
        XCTAssertEqual(draft.description, "")
        XCTAssertEqual(draft.file("SKILL.md")?.text, "hello\n")
    }

    func testGitHubImportUsesInjectedSource() async throws {
        let skill = foldedInwitSkill()
        let source = FakeGitHubSource(
            entries: [
                entry("README.md", "100644", "blob"),
                entry("other/link", "120000", "blob"),
                entry("skills/inwit-extra/SKILL.md", "100644", "blob"),
                entry("skills/inwit", "040000", "tree"),
                entry("skills/inwit/.DS_Store", "100644", "blob"),
                entry("skills/inwit/SKILL.md", "100644", "blob"),
                entry("skills/inwit/scripts", "040000", "tree"),
                entry("skills/inwit/scripts/inwit.mjs", "100755", "blob"),
                entry("skills/inwit/references", "040000", "tree"),
                entry("skills/inwit/references/open.md", "100644", "blob"),
            ],
            blobs: [
                "skills/inwit/SKILL.md": skill,
                "skills/inwit/scripts/inwit.mjs": "console.log(1)\n",
                "skills/inwit/references/open.md": "# Open\n",
            ]
        )
        let draft = try await GitHubSkillImporter.importPackage(
            urlString: "https://github.com/ximing/inwit/blob/master/skills/inwit/SKILL.md",
            source: source
        )
        XCTAssertEqual(draft.suggestedSlug, "inwit")
        XCTAssertTrue(draft.description.contains("Operate the Inwit learning app over HTTP"))
        XCTAssertEqual(draft.file("SKILL.md")?.text, skill)
        XCTAssertEqual(
            draft.files.map(\.relativePath),
            ["SKILL.md", "references/open.md", "scripts/inwit.mjs"]
        )
        XCTAssertEqual(draft.file("scripts/inwit.mjs")?.executable, true)
        XCTAssertEqual(draft.file("scripts/inwit.mjs")?.mediaType, "text/javascript")
        XCTAssertEqual(draft.file("SKILL.md")?.executable, false)
        XCTAssertEqual(draft.file("references/open.md")?.mediaType, "text/markdown")
        XCTAssertEqual(draft.file("references/open.md")?.text, "# Open\n")
    }

    func testGitHubImportRejectsSymlinkAndMissingSkillMarkdownWithoutFetching() async {
        let symlink = FakeGitHubSource(
            entries: [
                entry("skills/inwit/SKILL.md", "100644", "blob"),
                entry("skills/inwit/scripts/link", "120000", "blob"),
            ],
            blobs: [:]
        )
        do {
            _ = try await GitHubSkillImporter.importPackage(
                urlString: "https://github.com/ximing/inwit/tree/master/skills/inwit",
                source: symlink
            )
            XCTFail("symlink must be rejected")
        } catch let error as SkillIntakeError {
            XCTAssertEqual(error, .symlinkRejected(path: "scripts/link"))
        } catch {
            XCTFail("unexpected error \(error)")
        }

        let missing = FakeGitHubSource(
            entries: [entry("skills/inwit/references/open.md", "100644", "blob")],
            blobs: [:]
        )
        do {
            _ = try await GitHubSkillImporter.importPackage(
                urlString: "https://github.com/ximing/inwit/blob/master/skills/inwit",
                source: missing
            )
            XCTFail("missing SKILL.md must be rejected")
        } catch let error as SkillIntakeError {
            XCTAssertEqual(error, .missingSkillMarkdown)
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    func testEditorUpdatesFilesWithoutRecomputingMetadata() throws {
        let draft = SkillPackageEditor.manualDraft(slug: "inwit", description: "Hello")
        XCTAssertEqual(draft.files.map(\.relativePath), ["SKILL.md"])
        XCTAssertFalse(draft.files[0].text.contains("disable-model-invocation"))

        let withScript = try SkillPackageEditor.addingFile(
            draft,
            relativePath: "scripts/inwit.mjs",
            text: "console.log(1)\n",
            executable: true
        )
        let withReference = try SkillPackageEditor.addingFile(
            withScript,
            relativePath: "references/open.md",
            text: "# Open\n",
            executable: false
        )
        XCTAssertEqual(
            withReference.files.map(\.relativePath),
            ["SKILL.md", "references/open.md", "scripts/inwit.mjs"]
        )
        XCTAssertEqual(withReference.suggestedSlug, "inwit")
        XCTAssertEqual(withReference.description, "Hello")
        XCTAssertEqual(withReference.file("scripts/inwit.mjs")?.mediaType, "text/javascript")
        XCTAssertEqual(withReference.file("scripts/inwit.mjs")?.executable, true)

        let replaced = try SkillPackageEditor.replacingFile(withReference, relativePath: "SKILL.md", text: "changed\n")
        XCTAssertEqual(replaced.file("SKILL.md")?.text, "changed\n")
        XCTAssertEqual(replaced.file("SKILL.md")?.byteLength, "changed\n".utf8.count)
        XCTAssertEqual(replaced.file("SKILL.md")?.mediaType, "text/markdown")
        XCTAssertEqual(replaced.suggestedSlug, "inwit")
        XCTAssertEqual(replaced.description, "Hello")

        let executable = try SkillPackageEditor.settingExecutable(replaced, relativePath: "references/open.md", executable: true)
        XCTAssertEqual(executable.file("references/open.md")?.executable, true)
        XCTAssertEqual(executable.file("references/open.md")?.text, "# Open\n")

        let removed = try SkillPackageEditor.removingFile(executable, relativePath: "references/open.md")
        XCTAssertNil(removed.file("references/open.md"))
        XCTAssertThrowsError(try SkillPackageEditor.removingFile(removed, relativePath: "SKILL.md")) { error in
            XCTAssertEqual(error as? SkillIntakeError, .cannotRemoveSkillMarkdown)
        }
        XCTAssertThrowsError(try SkillPackageEditor.replacingFile(removed, relativePath: "missing.txt", text: "x")) { error in
            XCTAssertEqual(error as? SkillIntakeError, .invalidRelativePath("missing.txt"))
        }
        for path in ["../nope", "/abs", "a\\b", "a//b", ""] {
            XCTAssertThrowsError(try SkillPackageEditor.addingFile(removed, relativePath: path, text: "x", executable: false)) { error in
                XCTAssertEqual(error as? SkillIntakeError, .invalidRelativePath(path), path)
            }
        }
        XCTAssertThrowsError(
            try SkillPackageEditor.addingFile(removed, relativePath: "scripts/inwit.mjs", text: "again\n", executable: false)
        ) { error in
            XCTAssertEqual(error as? SkillIntakeError, .invalidRelativePath("scripts/inwit.mjs"))
        }
        let huge = String(repeating: "a", count: SkillPackageLimits.maxFileBytes + 1)
        XCTAssertThrowsError(try SkillPackageEditor.addingFile(removed, relativePath: "big.txt", text: huge, executable: false)) { error in
            XCTAssertEqual(
                error as? SkillIntakeError,
                .fileTooLarge(path: "big.txt", byteLength: SkillPackageLimits.maxFileBytes + 1)
            )
        }
    }

    private func foldedInwitSkill() -> String {
        """
        ---
        name: inwit
        description: >
          Operate the Inwit learning app over HTTP: capture notes, create documents,
          chat-to-cards, review queues, search, topics, maps, and jobs.
        ---

        # Inwit
        body
        """
    }

    private func makeRoot(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("agent-hub-skill-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        directories.append(url.deletingLastPathComponent())
        return url
    }

    private func entry(_ path: String, _ mode: String, _ type: String) -> GitHubTreeEntry {
        GitHubTreeEntry(path: path, mode: mode, type: type)
    }
}

private struct FakeGitHubSource: GitHubRepositorySource, Sendable {
    var entries: [GitHubTreeEntry]
    var blobs: [String: String]

    func tree(owner: String, repo: String, ref: String) async throws -> [GitHubTreeEntry] {
        guard owner == "ximing", repo == "inwit", ref == "master" else {
            throw SkillIntakeError.transport("unexpected tree \(owner)/\(repo)@\(ref)")
        }
        return entries
    }

    func blobText(owner: String, repo: String, ref: String, path: String) async throws -> String {
        guard owner == "ximing", repo == "inwit", ref == "master" else {
            throw SkillIntakeError.transport("unexpected blob \(owner)/\(repo)@\(ref)")
        }
        guard let text = blobs[path] else {
            throw SkillIntakeError.transport("unexpected blob \(path)")
        }
        return text
    }
}
