import AgentHubUI
import XCTest

final class LocalPreferencesTests: XCTestCase {
    func testServiceURLAllowsHTTPAndHTTPS() {
        XCTAssertEqual(HubLocalPreferences.validatedServiceURL(" http://127.0.0.1:3040 \n")?.absoluteString, "http://127.0.0.1:3040")
        XCTAssertNotNil(HubLocalPreferences.validatedServiceURL("https://example.com/hub"))
        XCTAssertNotNil(HubLocalPreferences.validatedServiceURL("http://[::1]:3040"))
    }

    func testServiceURLRejectsCredentialsAndNonBaseURLs() {
        for value in ["", "localhost:3040", "file:///tmp/hub", "https://", "https://user:secret@example.com", "https://example.com?token=secret", "https://example.com#fragment", "http://localhost:99999"] {
            XCTAssertNil(HubLocalPreferences.validatedServiceURL(value), value)
        }
    }
}
