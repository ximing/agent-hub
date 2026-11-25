@testable import AgentHubAppUI
import AgentHubCore
import AgentHubUI
import Foundation
import XCTest

@MainActor
private final class FakeDirectoryPanel: DirectoryPanelPresenting {
    var result: DirectoryPanelResult
    var requests: [DirectorySelectionRequest] = []

    init(_ result: DirectoryPanelResult) { self.result = result }

    func present(_ request: DirectorySelectionRequest) -> DirectoryPanelResult {
        requests.append(request)
        return result
    }
}

@MainActor
final class DirectorySelectionTests: XCTestCase {
    func testSingleSelectionForSkillAndDiscoveryPreservesTheSelectedURL() throws {
        let url = temporaryURL("selected")
        for purpose in [DirectorySelectionPurpose.skillImport, .discoveryRoot, .pluginInstall] {
            let panel = FakeDirectoryPanel(.selected([url]))
            let result = try DirectorySelectionService(panel: panel).select(.init(
                purpose: purpose, selection: .single, initialDirectory: url, prompt: "选择"
            ))
            XCTAssertEqual(result, [url])
            XCTAssertEqual(panel.requests.count, 1)
            XCTAssertEqual(panel.requests.first?.initialDirectory, url)
            XCTAssertEqual(panel.requests.first?.prompt, "选择")
        }
    }

    func testProjectDraftAcceptsMultiplePathsWithoutReadingOrAcquiringScope() throws {
        // These paths deliberately do not exist. A path draft must not probe them.
        let urls = [temporaryURL("worktree-a"), temporaryURL("worktree-b")]
        let panel = FakeDirectoryPanel(.selected(urls))
        let selected = try DirectorySelectionService(panel: panel).select(.init(
            purpose: .projectPathDraft, selection: .multiple, initialDirectory: nil, prompt: "添加路径草稿"
        ))
        XCTAssertEqual(selected, urls)
        XCTAssertEqual(panel.requests.count, 1)
        panel.result = .selected([urls[0]])
        XCTAssertEqual(try DirectorySelectionService(panel: panel).select(.init(
            purpose: .projectPathDraft, selection: .single, initialDirectory: nil, prompt: "选择"
        )), [urls[0]])
    }

    func testMultipleSelectionForReadPurposesIsRejectedBeforePresentingPanel() {
        let panel = FakeDirectoryPanel(.selected([temporaryURL("a"), temporaryURL("b")]))
        let service = DirectorySelectionService(panel: panel)
        for purpose in [DirectorySelectionPurpose.skillImport, .discoveryRoot, .pluginInstall] {
            XCTAssertThrowsError(try service.select(.init(
                purpose: purpose, selection: .multiple, initialDirectory: nil, prompt: "选择"
            ))) { XCTAssertTrue($0 is DirectorySelectionError) }
        }
        XCTAssertTrue(panel.requests.isEmpty)
    }

    func testUnexpectedPanelResultsCannotBeCommitted() {
        let panel = FakeDirectoryPanel(.selected([]))
        let service = DirectorySelectionService(panel: panel)
        for result in [DirectoryPanelResult.selected([]), .selected([temporaryURL("a"), temporaryURL("b")]),
                       .selected([URL(string: "https://example.invalid/directory")!])] {
            panel.result = result
            XCTAssertThrowsError(try service.select(.init(
                purpose: .discoveryRoot, selection: .single, initialDirectory: nil, prompt: "选择"
            )))
        }
    }

    func testCancelledSkillSelectionPreservesActualDraftAndDoesNotReadOrRequest() async throws {
        let fake = FakeHub()
        let app = try await makeModelTestApp(fake: fake)
        app.editor.beginNewDraft(kind: .skill)
        app.editor.addSkillFile(relativePath: "notes.txt", text: "keep\n", executable: false)
        app.editor.noteSkillIntake("keep existing failure")
        let original = app.editor.skillFiles
        let panel = FakeDirectoryPanel(.cancelled)
        if let selected = try DirectorySelectionService(panel: panel).select(.init(
            purpose: .skillImport, selection: .single, initialDirectory: nil, prompt: "选择"
        )), let url = selected.first {
            XCTFail("cancelled selection must not reach a read")
            app.editor.importLocalSkillDirectory(url: url)
        }
        XCTAssertEqual(app.editor.skillFiles, original)
        XCTAssertEqual(app.editor.skillIntakeMessage, "keep existing failure")
        XCTAssertTrue(fake.revisionRequests.isEmpty)
    }

    func testCancelledDiscoveryAndProjectSelectionPreservePathsAndFailure() throws {
        let panel = FakeDirectoryPanel(.cancelled)
        for purpose in [DirectorySelectionPurpose.discoveryRoot, .projectPathDraft] {
            var paths = [temporaryURL("existing")]
            let previous = paths
            var message = "keep existing failure"
            var scanRequests = 0
            if let selected = try DirectorySelectionService(panel: panel).select(.init(
                purpose: purpose, selection: purpose == .projectPathDraft ? .multiple : .single,
                initialDirectory: paths.first, prompt: "选择"
            )) {
                paths = selected
                message = ""
                scanRequests += 1
            }
            XCTAssertEqual(paths, previous)
            XCTAssertEqual(message, "keep existing failure")
            XCTAssertEqual(scanRequests, 0)
        }
    }

    private func temporaryURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("rr11-\(UUID())-\(name)", isDirectory: true)
    }
}
