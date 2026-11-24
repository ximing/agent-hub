import AgentHubUI
import XCTest

final class OidcCallbackTests: XCTestCase {
    func testCallbackReadsTheHandoffCodeAndKnownErrors() {
        let code = OidcCallback.parse(URL(string: "agenthub://oidc/callback?code=abc")!)
        XCTAssertEqual(code, .code("abc"))
        let denied = OidcCallback.parse(URL(string: "agenthub://oidc/callback?error=OIDC_DENIED")!)
        XCTAssertEqual(denied, .failure("OIDC_DENIED"))
        XCTAssertEqual(OidcCallback.parse(URL(string: "https://hub.aimo.plus/callback?code=abc")!), .invalid)
    }

    func testStartURLUsesTheHubAuthPath() throws {
        let url = try XCTUnwrap(OidcStart.url(base: URL(string: "https://hub.aimo.plus")!))
        XCTAssertEqual(url.absoluteString, "https://hub.aimo.plus/api/v1/auth/oidc/start")
    }
}
