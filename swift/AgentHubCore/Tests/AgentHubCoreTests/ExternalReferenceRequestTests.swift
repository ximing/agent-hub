import AgentHubContract
import AgentHubCore
import Foundation
import XCTest

final class ExternalReferenceRequestTests: XCTestCase {
    func testCreateMatchesStrictServerSchemaWithoutContent() throws {
        let reference = try ExternalReference(pluginId: "example-skills", externalId: "123", externalName: "sample",
            upstreamVersion: nil, expectedDigest: nil, locatorHints: [:])
        let request = CreateAssetRequest(kind: "skill", slug: "sample", title: "Sample", description: nil,
            tags: [], favorite: false, source: nil, storageMode: .externalReference, externalReference: reference)
        let body = try object(request)
        XCTAssertEqual(Set(body.keys), ["kind", "slug", "title", "description", "tags", "favorite", "source", "storageMode", "externalReference"])
        XCTAssertEqual(body["storageMode"] as? String, "externalReference")
        XCTAssertTrue(body["description"] is NSNull)
        let ref = try XCTUnwrap(body["externalReference"] as? [String: Any])
        XCTAssertEqual(Set(ref.keys), ["pluginId", "externalId", "externalName", "upstreamVersion", "expectedDigest", "locatorHints"])
        XCTAssertTrue(ref["upstreamVersion"] is NSNull)
        XCTAssertTrue(ref["expectedDigest"] is NSNull)
        var invalid = request
        invalid.kind = "command"
        XCTAssertThrowsError(try JSONEncoder().encode(invalid))
        invalid = request; invalid.storageMode = .hosted
        XCTAssertThrowsError(try JSONEncoder().encode(invalid))
        invalid = request; invalid.externalReference = nil
        XCTAssertThrowsError(try JSONEncoder().encode(invalid))
    }

    func testReferencePatchOmitsImmutableIdentityAndPreservesNullableFields() throws {
        let patch = UpdateAssetRequest(externalReference: ExternalReferenceUpdate(externalName: "renamed",
            upstreamVersion: .null, expectedDigest: .value(try JSONDecoder().decode(Sha256Hex.self,
                from: JSONEncoder().encode(String(repeating: "a", count: 64)))), locatorHints: [:]))
        let body = try object(patch)
        XCTAssertEqual(Set(body.keys), ["externalReference"])
        let ref = try XCTUnwrap(body["externalReference"] as? [String: Any])
        XCTAssertEqual(Set(ref.keys), ["externalName", "upstreamVersion", "expectedDigest", "locatorHints"])
        XCTAssertTrue(ref["upstreamVersion"] is NSNull)
        XCTAssertEqual(ref["expectedDigest"] as? String, String(repeating: "a", count: 64))
        XCTAssertEqual(try object(ExternalReferenceUpdate()).count, 0)
        XCTAssertThrowsError(try JSONEncoder().encode(ExternalReferenceUpdate(locatorHints:
            Dictionary(uniqueKeysWithValues: (0...16).map { ("key\($0)", "value") }))))
    }

    func testListSendsStorageModeFilter() async throws {
        let client = HubAPIClient(baseURL: URL(string: "https://hub.test")!, bearerToken: "test", transport: FilterTransport())
        let page = try await client.listAssets(AssetListQuery(kind: "skill", storageMode: .externalReference))
        XCTAssertTrue(page.items.isEmpty)
    }

    private func object<T: Encodable>(_ value: T) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
    }
}

private struct FilterTransport: HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertTrue(query.contains(URLQueryItem(name: "storageMode", value: "externalReference")))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test")
        return (Data(#"{"items":[],"nextCursor":null}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}
