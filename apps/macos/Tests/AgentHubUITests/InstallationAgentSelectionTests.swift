import AgentHubCore
import AgentHubUI
import XCTest

final class InstallationAgentSelectionTests: XCTestCase {
    private let home = URL(fileURLWithPath: "/Users/test", isDirectory: true)
    private let project = URL(fileURLWithPath: "/Users/test/project", isDirectory: true)

    func testDistinctAgentsKeepSeparateDirectoriesInCatalogOrder() throws {
        let result = try InstallationAgentSelection.destinations(products: [.cursor, .claude, .codex], home: home, projectDirectory: nil)
        XCTAssertEqual(result.compactMap(\.installProduct), [.claude, .codex, .cursor])
        XCTAssertEqual(result.map(\.rootURL.path), [
            "/Users/test/.claude/skills",
            "/Users/test/.agents/skills",
            "/Users/test/.cursor/skills",
        ])
    }

    func testUserScopeAntigravityStaysSeparateFromSharedAgentsDirectory() throws {
        let result = try InstallationAgentSelection.destinations(products: [.antigravity, .codex], home: home, projectDirectory: nil)
        XCTAssertEqual(result.compactMap(\.installProduct), [.codex, .antigravity])
        XCTAssertEqual(result.map(\.rootURL.path), [
            "/Users/test/.agents/skills",
            "/Users/test/.gemini/config/skills",
        ])
        XCTAssertFalse(result[1].sharesAgentsSkills)
    }

    func testSharedUserDirectoryInstallsOnce() throws {
        let result = try InstallationAgentSelection.destinations(products: [.grok, .cline, .codex], home: home, projectDirectory: nil)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.installProduct, .codex)
        XCTAssertEqual(result.first?.products, [.codex, .grok, .cline])
        XCTAssertTrue(result.first?.sharesAgentsSkills == true)
        XCTAssertEqual(InstallationAgentSelection.successStatus(for: result), "已安装到 Codex、Grok、Cline。Codex、Grok、Cline 共用同一目录")
    }

    func testProjectScopeSharesCodexGrokAndAntigravity() throws {
        let result = try InstallationAgentSelection.destinations(products: [.antigravity, .grok, .codex, .claude], home: home, projectDirectory: project)
        XCTAssertEqual(result.compactMap(\.installProduct), [.claude, .codex])
        XCTAssertEqual(result[1].products, [.codex, .grok, .antigravity])
        XCTAssertEqual(result[1].rootURL.path, "/Users/test/project/.agents/skills")
        XCTAssertEqual(InstallationAgentSelection.successStatus(for: result), "已安装到 Claude、Codex、Grok、Antigravity。Codex、Grok、Antigravity 共用同一目录")
    }

    func testEmptySelectionHasNoDestination() throws {
        let result = try InstallationAgentSelection.destinations(products: [], home: home, projectDirectory: nil)
        XCTAssertTrue(result.isEmpty)
        XCTAssertEqual(InstallationAgentSelection.partialFailureMessage(destinations: result, completed: [], failed: .claude, underlying: "请先登录后安装。"), "请先登录后安装。")
    }

    func testPartialFailureNamesCompletedAgents() throws {
        let destinations = try InstallationAgentSelection.destinations(products: [.claude, .cursor], home: home, projectDirectory: nil)
        let message = InstallationAgentSelection.partialFailureMessage(destinations: destinations, completed: [.claude], failed: .cursor, underlying: "请先登录后安装。")
        XCTAssertEqual(message, "已安装到 Claude。Cursor 未安装：请先登录后安装。")
    }
}
