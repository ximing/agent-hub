import XCTest
@testable import AgentHubCore

private final class CaptureTransport: HTTPTransport, @unchecked Sendable {
    var request: URLRequest?
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        self.request = request
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (Data(), response)
    }
}

final class UploadClientTests: XCTestCase {
    func testUploadBodyWritesNullBaseRevision() throws {
        let request = CreateUploadRequest(
            assetId: "22222222-2222-4222-8222-222222222222",
            baseRevisionId: nil,
            contentDigest: "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
            byteLength: 4,
            fileCount: 1,
            content: .object([:])
        )
        let data = try JSONEncoder().encode(request)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertTrue(object["baseRevisionId"] is NSNull)
        XCTAssertEqual(object["byteLength"] as? Int, 4)
        XCTAssertEqual(object["fileCount"] as? Int, 1)
    }

    func testPresignedPutStripsHubAuthorization() async throws {
        let capture = CaptureTransport()
        let client = HubAPIClient(
            baseURL: URL(string: "http://127.0.0.1:3040")!,
            bearerToken: "pat-secret",
            transport: capture,
            uploadTransport: capture
        )
        try await client.putUploadBytes(Data("body".utf8), to: "http://127.0.0.1:9000/bucket/object")
        let sent = try XCTUnwrap(capture.request)
        XCTAssertEqual(sent.httpMethod, "PUT")
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Content-Type"), "application/octet-stream")
        XCTAssertNil(sent.value(forHTTPHeaderField: "Authorization"))
        XCTAssertFalse(String(data: sent.httpBody ?? Data(), encoding: .utf8) == "pat-secret")
    }
}
