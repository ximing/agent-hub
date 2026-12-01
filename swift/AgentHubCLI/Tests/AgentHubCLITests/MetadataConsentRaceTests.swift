import AgentHubContract
import AgentHubCore
import Foundation
import XCTest
@testable import AgentHubCLICore

/// Revoke lands inside listAssets, before create. The next metadata lane still sends.
final class MetadataConsentRaceTests: XCTestCase {
    func testRevokeDuringListSkipsThatEntryAndStillPublishesTheNext() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("metadata-consent-race-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home", isDirectory: true)
        let state = root.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let source = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("---\nname: sample-skill\ndescription: upstream\n---\nBody.\n".utf8).write(to: source.appendingPathComponent("SKILL.md"))
        let record = try await LocalExternalSkillInstaller(stateDirectory: state).apply(LocalExternalSkillInstallRequest(
            pluginID: "example-skills", externalID: "external-1", externalName: "sample", title: "Sample", sourceDirectory: source,
            authorization: ManagedInstallationAuthorization(home: home, product: .claude)))
        let account = "11111111-1111-4111-8111-111111111111"
        let service = "https://example.test"
        let reference = try ExternalReference(pluginId: "example-skills", externalId: "revoke-me", externalName: "sample",
            upstreamVersion: nil, expectedDigest: nil, locatorHints: [:])
        let revoked = ExternalMetadataEntry(id: "entry-revoke", installationID: "revoked-install", identity: .localOnly,
            serviceURL: service, accountID: account, hubAssetID: nil, slug: "revoked-skill", title: "Revoked", tags: [], note: "", reference: reference)
        let policy = PluginManifest.MetadataSyncPolicy(allowTitle: false, allowTags: false, allowDescription: false, allowDigest: false)
        let kept = try ExternalMetadataSync.makeEntry(record: record, policy: policy, title: record.slug, tags: [], note: "",
            pluginID: "example-skills", externalID: "external-1", externalName: "sample", upstreamVersion: nil,
            digest: record.outputDigest, locatorHints: [:], serviceURL: service, accountID: account)
        let outbox = ExternalMetadataOutboxStore(home: home)
        try outbox.enqueue(revoked)
        try outbox.enqueue(kept)
        let transport = ConsentRaceTransport(home: home)
        let client = HubAPIClient(baseURL: URL(string: service)!, bearerToken: "synthetic-token", transport: transport)
        let context = PluginCLIContext(registry: PluginRegistryStore(directory: root.appendingPathComponent("plugins"), credentials: InMemoryCredentialStore()),
            home: home, installationDirectory: state)
        let items = await pendingMetadataSyncItems(context: context, client: client, service: service, account: account, isCurrent: { true })
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].status, .skipped)
        XCTAssertEqual(items[0].message, "元数据授权已撤销，未发送。")
        XCTAssertEqual(items[0].wrote, false)
        XCTAssertEqual(items[1].status, .completed, items[1].message)
        XCTAssertEqual(items[1].wrote, true)
        XCTAssertFalse(items[1].stopsLaterLanes)
        let calls = transport.calls
        XCTAssertEqual(calls.filter { $0.hasPrefix("POST ") }.count, 1)
        XCTAssertTrue(calls.filter { $0.hasPrefix("PATCH ") }.isEmpty)
        XCTAssertNil(try outbox.load().consents["revoked-install"])
        XCTAssertNotNil(try outbox.load().consents[record.id])
    }
}

private final class ConsentRaceTransport: HTTPTransport, @unchecked Sendable {
    let home: URL
    private let lock = NSLock()
    private var recorded: [String] = []
    init(home: URL) { self.home = home }
    var calls: [String] { lock.withLock { recorded } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let method = request.httpMethod ?? ""
        let path = request.url?.path ?? ""
        lock.withLock { recorded.append("\(method) \(path)") }
        let url = try XCTUnwrap(request.url)
        if method == "GET", path == "/api/v1/assets" {
            try ExternalMetadataOutboxStore(home: home).revoke(installationID: "revoked-install")
            return (Data(#"{"items":[],"nextCursor":null}"#.utf8), response(url, 200))
        }
        if method == "POST", path == "/api/v1/assets" {
            let body = """
            {"id":"22222222-2222-4222-8222-222222222222","kind":"skill","storageMode":"externalReference","externalReference":{"pluginId":"example-skills","externalId":"external-1","externalName":"sample","upstreamVersion":null,"expectedDigest":null,"locatorHints":{}},"slug":"sample-skill","title":"sample","description":null,"tags":[],"favorite":false,"headRevisionId":null,"source":null,"createdAt":"2026-11-20T10:00:00Z","updatedAt":"2026-11-20T10:00:00Z"}
            """
            return (Data(body.utf8), response(url, 201))
        }
        throw URLError(.badServerResponse)
    }

    private func response(_ url: URL, _ status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
    }
}
