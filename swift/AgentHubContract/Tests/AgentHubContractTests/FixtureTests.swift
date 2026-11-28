import Foundation
import XCTest
@testable import AgentHubContract

final class FixtureTests: XCTestCase {
    func testExternalReferenceRoundTripAndLegacyDefaults() throws {
        let external = try decodeFixture(Asset.self, name: "asset-external-reference")
        XCTAssertEqual(external.storageMode, .known(.externalReference))
        XCTAssertEqual(external.externalReference?.pluginId, "example-skills")
        XCTAssertNil(external.headRevisionId)
        XCTAssertEqual(try JSONDecoder().decode(Asset.self, from: JSONEncoder().encode(external)), external)

        let hosted = try decodeFixture(Asset.self, name: "asset")
        var object = try encodedObject(hosted)
        object.removeValue(forKey: "storageMode")
        object.removeValue(forKey: "externalReference")
        let legacy = try JSONDecoder().decode(Asset.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(legacy.storageMode, .known(.hosted))
        XCTAssertNil(legacy.externalReference)

        for invalid in [NSNull(), 123, ""] as [Any] {
            object["storageMode"] = invalid
            XCTAssertThrowsError(try JSONDecoder().decode(Asset.self, from: JSONSerialization.data(withJSONObject: object)))
        }
        object["storageMode"] = "future-storage"
        let future = try JSONDecoder().decode(Asset.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(future.storageMode, .unknown("future-storage"))
        object["storageMode"] = "hosted"
        object["externalReference"] = "invalid"
        XCTAssertThrowsError(try JSONDecoder().decode(Asset.self, from: JSONSerialization.data(withJSONObject: object)))
    }

    func testExternalReferenceValidationAndExplicitNullableFields() throws {
        let asset = try decodeFixture(Asset.self, name: "asset-external-reference")
        let reference = try XCTUnwrap(asset.externalReference)
        var object = try encodedObject(reference)
        for (key, invalid) in [
            ("pluginId", "Invalid_ID"), ("externalId", ""), ("externalName", String(repeating: "a", count: 257)),
            ("upstreamVersion", ""), ("expectedDigest", "bad-digest")
        ] {
            var invalidObject = object
            invalidObject[key] = invalid
            XCTAssertThrowsError(try JSONDecoder().decode(ExternalReference.self, from: JSONSerialization.data(withJSONObject: invalidObject)))
        }
        object.removeValue(forKey: "upstreamVersion")
        XCTAssertThrowsError(try JSONDecoder().decode(ExternalReference.self, from: JSONSerialization.data(withJSONObject: object)))
        let nullable = try ExternalReference(pluginId: "example-skills", externalId: "1001", externalName: "skill", upstreamVersion: nil, expectedDigest: nil, locatorHints: [:])
        let encoded = try encodedObject(nullable)
        XCTAssertTrue(encoded["upstreamVersion"] is NSNull)
        XCTAssertTrue(encoded["expectedDigest"] is NSNull)
        XCTAssertEqual(try JSONDecoder().decode(ExternalReference.self, from: JSONEncoder().encode(nullable)), nullable)
    }

    func testSharedFixtures() throws {
        let root = try repositoryRoot()
        let directory = root.appendingPathComponent("tests/fixtures/contract")
        let files = try fixtureFiles(in: directory)
        XCTAssertFalse(files.isEmpty)
        for file in files {
            let data = try Data(contentsOf: file)
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let name = object?["name"] as? String
            let schema = object?["schema"] as? String
            let expect = object?["expect"] as? String
            XCTAssertNotNil(object?["value"], file.path)
            guard let name, let schema, let expect, let value = object?["value"] else {
                XCTFail("malformed fixture \(file.path)")
                continue
            }
            do {
                try ContractDecoder.decode(schema: schema, jsonValue: value)
                if expect != "accept" {
                    XCTFail("\(name) (\(schema)) expected reject but accepted")
                }
            } catch {
                if expect != "reject" {
                    XCTFail("\(name) (\(schema)) expected accept but failed: \(error)")
                }
            }
        }
    }

    func testNativeSkillDirectoryRootsAreKnownAndLegacyEntryRootsRemainDistinct() throws {
        for (name, root) in [("claude-user", LogicalRoot.claudeUserSkills), ("claude-project", .claudeProjectSkills), ("antigravity-user", .antigravityUserSkills)] {
            let plan = try decodeFixture(DeploymentPlan.self, name: "deployment-plan-native-" + name)
            XCTAssertEqual(plan.operations.first?.logicalPath.root, .known(root))
            XCTAssertEqual(plan.operations.first?.kind, .known(.replaceManagedDirectory))
        }
        XCTAssertNotEqual(LogicalRoot.claudeUserSkills, .claudeUserSkillLink)
        XCTAssertNotEqual(LogicalRoot.antigravityUserSkills, .antigravityUserSkillsManifest)
        let catpaw = try decodeFixture(BindingRequest.self, name: "binding-request-catpaw")
        XCTAssertEqual(catpaw.targets.first?.product, .known(.catpaw))
        let begin = try decodeFixture(BeginDeploymentRequest.self, name: "begin-deployment-request-catpaw")
        XCTAssertEqual(begin.ownershipBaseline?.logicalPath.root, .known(.catpawUserSkills))
    }

    func testUnknownSupportIsNotCoerced() throws {
        let profile = try decodeFixture(AgentProfile.self, name: "agent-profile-experimental")
        guard case let .unknown(raw) = profile.support else {
            XCTFail("expected preserved unknown support, got \(profile.support)")
            return
        }
        XCTAssertEqual(raw, "experimental_support")
        XCTAssertNil(SupportStatus(rawValue: raw))
        for known in SupportStatus.allCases {
            if case .known(known) = profile.support {
                XCTFail("unknown support was coerced to \(known.rawValue)")
            }
        }
    }

    func testDocumentedUnknownSupportStaysKnown() throws {
        let profile = try decodeFixture(AgentProfile.self, name: "agent-profile-documented-unknown")
        guard case .known(.unknown) = profile.support else {
            XCTFail("documented unknown support was not kept as the known case: \(profile.support)")
            return
        }
    }

    func testNativeLimitedIsKnown() throws {
        let profile = try decodeFixture(AgentProfile.self, name: "agent-profile")
        guard case .known(.nativeLimited) = profile.support else {
            XCTFail("native_limited was misread: \(profile.support)")
            return
        }
        XCTAssertFalse(profile.runtimeVerified)
    }

    func testAcceptedFixturesEncodeEnumsAsStrings() throws {
        let profile = try decodeFixture(AgentProfile.self, name: "agent-profile-experimental")
        let profileObject = try encodedObject(profile)
        XCTAssertEqual(profileObject["support"] as? String, "experimental_support")
        let documented = try decodeFixture(AgentProfile.self, name: "agent-profile-documented-unknown")
        let documentedObject = try encodedObject(documented)
        XCTAssertEqual(documentedObject["support"] as? String, "unknown")
        let binding = try decodeFixture(Binding.self, name: "binding-follow-latest")
        let bindingObject = try encodedObject(binding)
        let selector = bindingObject["revisionSelector"] as? [String: Any]
        XCTAssertEqual(selector?["kind"] as? String, "followLatest")
        XCTAssertTrue(selector?["revisionId"] is NSNull)
        let plan = try decodeFixture(DeploymentPlan.self, name: "deployment-plan")
        try assertNoEnumWrapper(plan)
        try assertNoEnumWrapper(try decodeFixture(DeploymentReceipt.self, name: "deployment-receipt"))
        try assertNoEnumWrapper(try decodeFixture(SyncPage.self, name: "sync-page"))
        try assertNoEnumWrapper(try decodeFixture(HttpErrorBody.self, name: "http-error-unknown-code"))
        let request = try decodeFixture(BindingRequest.self, name: "binding-request-follow-latest")
        let requestObject = try encodedObject(request)
        let requestSelector = requestObject["revisionSelector"] as? [String: Any]
        XCTAssertEqual(requestSelector?["kind"] as? String, "followLatest")
        XCTAssertTrue(requestSelector?["revisionId"] is NSNull)
    }

    func testUtf16OwnerSetDigestIgnoresInputOrder() throws {
        let plan = try decodeFixture(DeploymentPlan.self, name: "deployment-plan-utf16-owner-set")
        let digest = OwnerSetDigest.hex(plan.ownerSet)
        XCTAssertEqual(digest, plan.ownerSetDigest.raw)
        XCTAssertEqual(OwnerSetDigest.hex(Array(plan.ownerSet.reversed())), digest)
        XCTAssertEqual(plan.ownerSet.map(\.semantics), ["\u{FFFD}", "😀", "\u{00E9}", "e\u{0301}"])
    }

    func testResponseExtraKeyAndMissingField() throws {
        _ = try decodeFixture(Me.self, name: "me-extra-key")
        XCTAssertThrowsError(try decodeFixture(AccessToken.self, name: "access-token-missing-revoked-at"))
        let issued = try decodeFixture(IssueAccessTokenResponse.self, name: "issue-access-token-response")
        XCTAssertFalse(issued.token.isEmpty)
    }

    private func encodedObject<T: Encodable>(_ value: T) throws -> [String: Any] {
        let data = try JSONEncoder().encode(value)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("{\"known\":"))
        XCTAssertFalse(text.contains("{\"unknown\":"))
        let object = try JSONSerialization.jsonObject(with: data)
        XCTAssertFalse(containsEnumWrapper(object))
        return object as? [String: Any] ?? [:]
    }

    private func assertNoEnumWrapper<T: Encodable>(_ value: T) throws {
        _ = try encodedObject(value)
    }

    private func containsEnumWrapper(_ value: Any) -> Bool {
        if let object = value as? [String: Any] {
            let keys = Set(object.keys)
            if keys == ["known"] || keys == ["unknown"] { return true }
            return object.values.contains { containsEnumWrapper($0) }
        }
        if let items = value as? [Any] {
            return items.contains { containsEnumWrapper($0) }
        }
        return false
    }

    private func decodeFixture<T: Decodable>(_ type: T.Type, name: String) throws -> T {
        let root = try repositoryRoot()
        let directory = root.appendingPathComponent("tests/fixtures/contract")
        let files = try fixtureFiles(in: directory)
        let match = try files.first { file in
            let data = try Data(contentsOf: file)
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            return object?["name"] as? String == name
        }
        guard let match else { throw ContractDecodingError.invalid("missing fixture \(name)") }
        let data = try Data(contentsOf: match)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let wrapped = try JSONSerialization.data(withJSONObject: ["value": object?["value"] as Any])
        return try JSONDecoder().decode(ValueBox<T>.self, from: wrapped).value
    }

    private func repositoryRoot() throws -> URL {
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while true {
            let marker = url.appendingPathComponent("pnpm-workspace.yaml")
            if FileManager.default.fileExists(atPath: marker.path) { return url }
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { throw ContractDecodingError.invalid("pnpm-workspace.yaml not found") }
            url = parent
        }
    }

    private func fixtureFiles(in directory: URL) throws -> [URL] {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else {
            return []
        }
        var files: [URL] = []
        for case let file as URL in enumerator where file.pathExtension == "json" {
            files.append(file)
        }
        return files.sorted { $0.path < $1.path }
    }
}

private struct ValueBox<T: Decodable>: Decodable {
    let value: T
}
