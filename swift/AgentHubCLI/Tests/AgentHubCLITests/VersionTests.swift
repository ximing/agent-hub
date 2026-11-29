import AgentHubCLICore
import XCTest

final class VersionTests: XCTestCase {
    func testVersionWorksWithoutAuthenticationOrServer() async {
        let result = await AgentHubCLI.run(arguments: ["--version"], environment: [:])
        XCTAssertEqual(result.code, 0)
        XCTAssertEqual(result.stdout, "agent-hub \(CLIVersion.current)\n")
        XCTAssertEqual(result.stderr, "")
    }
}
