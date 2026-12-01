import AgentHubContract
import CryptoKit
import Darwin
import XCTest
@testable import AgentHubCore

final class ProjectBindingInventoryRulesTests: XCTestCase {
    private let device = "22222222-2222-4222-8222-222222222222"
    private let project = "33333333-3333-4333-8333-333333333333"
    private let asset = "44444444-4444-4444-8444-444444444444"
    private let binding = "55555555-5555-4555-8555-555555555555"
    private let revision = "66666666-6666-4666-8666-666666666666"
    private let otherRevision = "77777777-7777-4777-8777-777777777777"
    private let deviceProject = "88888888-8888-4888-8888-888888888888"
    private let instance = "99999999-9999-4999-8999-999999999999"
    private let stamp = "2026-11-22T12:00:00.000Z"

    func testProjectRequestCarriesGenerationAndNoPath() throws {
        let first = ProjectMapping.identity(existing: nil, serverGeneration: nil, newID: { deviceProject })
        XCTAssertEqual(first.baseGeneration, "0")
        XCTAssertEqual(first.deviceProjectID, deviceProject)
        let encoded = try JSONEncoder().encode(ProjectMapping.request(deviceID: device, projectID: project, identity: first))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(body["deviceId"] as? String, device)
        XCTAssertEqual(body["projectId"] as? String, project)
        XCTAssertEqual(body["localInstanceId"] as? String, first.localInstanceID)
        XCTAssertEqual(body["baseGeneration"] as? String, "0")
        XCTAssertNil(body["directoryPath"])
        XCTAssertNil(body["path"])
        XCTAssertNil(body["directory"])
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("/tmp"))

        let existing = LocalCheckout(deviceProjectID: deviceProject, projectID: project, localInstanceID: instance, directoryPath: "/tmp/kept")
        let again = ProjectMapping.identity(existing: existing, serverGeneration: " 4 ", newID: { fatalError("must reuse ids") })
        XCTAssertEqual(again.deviceProjectID, deviceProject)
        XCTAssertEqual(again.localInstanceID, instance)
        XCTAssertEqual(again.baseGeneration, "4")
        XCTAssertNil(ProjectMapping.generation(forDeviceProject: "missing", in: []))
        let returned = try decode(DeviceProject.self, deviceProjectJSON(generation: "9"))
        XCTAssertEqual(ProjectMapping.generation(forDeviceProject: deviceProject, in: [returned]), "9")
        XCTAssertEqual(AgentProfileWrite.baseGeneration(existing: nil), "0")
        XCTAssertEqual(AgentProfileWrite.baseGeneration(existing: "  "), "0")
        XCTAssertEqual(AgentProfileWrite.baseGeneration(existing: "3"), "3")
        let profile = AgentProfileWrite.request(
            baseGeneration: "0", product: "claude", surface: "user", version: "1", adapterVersion: "0",
            support: "native", evidence: [], runtimeVerified: false, capabilitiesDigest: nil
        )
        let profileBody = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(profile)) as? [String: Any])
        XCTAssertEqual(profileBody["runtimeVerified"] as? Bool, false)
        XCTAssertNil(profileBody["directoryPath"])
    }

    func testBindingRulesKeepUnknownEditsClosedAndOrderTargets() throws {
        let known = try decode(Binding.self, bindingJSON(targets: [target("claude", "user", "skill"), target("codex", "project", "native-slot")]))
        XCTAssertTrue(BindingRules.canEditTargets(known))
        XCTAssertEqual(BindingRules.targetRemoval(binding: known, index: 0, tombstoned: false), .patch([
            BindingTargetBody(product: "codex", surface: "project", nativeEntry: "native-slot"),
        ]))
        let only = try decode(Binding.self, bindingJSON(targets: [target("claude", "user", "skill")]))
        XCTAssertEqual(BindingRules.targetRemoval(binding: only, index: 0, tombstoned: false), .deleteBinding)
        XCTAssertEqual(BindingRules.targetRemoval(binding: only, index: 0, tombstoned: true), .refused)
        XCTAssertFalse(BindingRules.allowsEnabledChange(only, enabled: true, tombstoned: true))

        let unknown = try decode(Binding.self, bindingJSON(targets: [target("future-agent", "user", "preserve-me")]))
        XCTAssertFalse(BindingRules.canEditTargets(unknown))
        XCTAssertFalse(BindingRules.allowsEnabledChange(unknown, enabled: true, tombstoned: false))
        XCTAssertTrue(BindingRules.allowsEnabledChange(unknown, enabled: false, tombstoned: false))
        XCTAssertEqual(BindingRules.targetRemoval(binding: unknown, index: 0, tombstoned: false), .refused)
        XCTAssertTrue(BindingRules.pinnedBelongsToAsset(revisionAssetID: asset, bindingAssetID: asset))
        XCTAssertFalse(BindingRules.pinnedBelongsToAsset(revisionAssetID: otherRevision, bindingAssetID: asset))

        let user = try decode(Binding.self, bindingJSON(scope: "user", project: nil, targets: [target("claude", "user", "skill")]))
        XCTAssertEqual(try BindingRules.subscriptionInstances(binding: user, deviceID: device, checkout: nil, existingInstanceIDs: ["kept"]), ["kept"])
        XCTAssertEqual(try BindingRules.subscriptionInstances(binding: user, deviceID: device, checkout: nil, existingInstanceIDs: []), [device])
        let projectBinding = try decode(Binding.self, bindingJSON(scope: "project", project: project, targets: [target("claude", "project", "skill")]))
        XCTAssertThrowsError(try BindingRules.subscriptionInstances(binding: projectBinding, deviceID: device, checkout: nil, existingInstanceIDs: nil)) { error in
            XCTAssertEqual(error as? BindingRuleFailure, .missingCheckout)
        }
        let checkout = LocalCheckout(deviceProjectID: deviceProject, projectID: project, localInstanceID: instance, directoryPath: "/tmp/project")
        XCTAssertEqual(try BindingRules.subscriptionInstances(binding: projectBinding, deviceID: device, checkout: checkout, existingInstanceIDs: nil), [instance])

        let stale = HubClientError.conflict(HubServerError(status: 409, code: "CONFLICT", message: "changed", details: .object(["reason": .string("BINDING_LIST_STALE")])))
        XCTAssertTrue(BindingListFailure.isStale(stale))
        let other = HubClientError.conflict(HubServerError(status: 409, code: "CONFLICT", message: "changed", details: .object(["reason": .string("OTHER")])))
        XCTAssertFalse(BindingListFailure.isStale(other))
    }

    func testInventoryDoesNotAutoAuthorizeAndScanDoesNotWrite() async throws {
        let root = try temporary()
        let config = root.appendingPathComponent("claude-config", isDirectory: true)
        let package = config.appendingPathComponent("skills/review", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        let skill = package.appendingPathComponent("SKILL.md")
        try skillText(name: "review").write(to: skill)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let secret = outside.appendingPathComponent("SKILL.md")
        try skillText(name: "secret").write(to: secret)
        try FileManager.default.createSymbolicLink(at: config.appendingPathComponent("skills/linked"), withDestinationURL: outside)

        var state = InventoryEditableState()
        InventoryConfigurationEditor.addProfile(&state, product: .claude, directory: config, home: root, authorizeNewRoots: false)
        XCTAssertTrue(state.authorizedRootIDs.isEmpty)
        XCTAssertNil(LocalAgentProduct(rawValue: "widget"))
        let before = try treeBytes(config)
        let secretBefore = try Data(contentsOf: secret)
        let idle = await InventoryScanService.scan(home: root, state: state)
        XCTAssertFalse(idle.scanned)
        XCTAssertEqual(try treeBytes(config), before)

        state.additionalReadRoots = [URL(fileURLWithPath: "/")]
        let stillIdle = await InventoryScanService.scan(home: root, state: state)
        XCTAssertFalse(stillIdle.scanned)
        XCTAssertEqual(try treeBytes(config), before)

        state.additionalReadRoots = []
        let skills = try XCTUnwrap(state.roots.first { $0.format == .skills })
        InventoryConfigurationEditor.authorize(&state, rootIDs: [skills.id, "not-a-root"])
        XCTAssertEqual(state.authorizedRootIDs, [skills.id])
        let scanned = await InventoryScanService.scan(home: root, state: state)
        XCTAssertTrue(scanned.scanned)
        XCTAssertFalse(scanned.snapshot.assets.contains { $0.name == "secret" })
        XCTAssertEqual(try treeBytes(config), before)
        XCTAssertEqual(try Data(contentsOf: secret), secretBefore)
        XCTAssertEqual(SHA256.hash(data: try Data(contentsOf: skill)), SHA256.hash(data: skillText(name: "review")))

        state.additionalReadRoots = [URL(fileURLWithPath: "/")]
        let blocked = await InventoryScanService.scan(home: root, state: state)
        XCTAssertFalse(blocked.scanned)
        XCTAssertEqual(blocked.authorizedRootCount, 1)
        XCTAssertEqual(try treeBytes(config), before)

        let file = root.appendingPathComponent("inventory.json")
        try writePrivate(file, Data("{".utf8))
        XCTAssertThrowsError(try InventoryConfigurationStore(file: file).load(home: root)) { error in
            XCTAssertEqual(error as? InventoryConfigurationError, .corrupt)
        }
        let link = root.appendingPathComponent("linked-inventory.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertThrowsError(try InventoryConfigurationStore(file: link).load(home: root)) { error in
            XCTAssertEqual(error as? InventoryConfigurationError, .unsafe)
        }
        XCTAssertEqual(try Data(contentsOf: file), Data("{".utf8))
    }

    private func temporary() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hub-t3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func skillText(name: String) -> Data {
        Data("---\nname: \(name)\ndescription: Review the change.\n---\nInstructions\n".utf8)
    }

    private func treeBytes(_ root: URL) throws -> [String: Data] {
        var result: [String: Data] = [:]
        try walk(root, into: &result)
        return result
    }

    private func walk(_ url: URL, into result: inout [String: Data]) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return }
        let kind = mode_t(info.st_mode) & S_IFMT
        if kind == S_IFLNK {
            result[url.path] = Data(try FileManager.default.destinationOfSymbolicLink(atPath: url.path).utf8)
            return
        }
        if kind == S_IFREG {
            result[url.path] = try Data(contentsOf: url)
            return
        }
        if kind == S_IFDIR {
            for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                try walk(child, into: &result)
            }
        }
    }

    private func writePrivate(_ url: URL, _ data: Data) throws {
        let fd = url.path.withCString { Darwin.open($0, O_CREAT | O_WRONLY | O_TRUNC | O_CLOEXEC, mode_t(0o600)) }
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { _ = Darwin.close(fd) }
        data.withUnsafeBytes { raw in
            _ = Darwin.write(fd, raw.baseAddress, raw.count)
        }
        XCTAssertEqual(Darwin.fchmod(fd, mode_t(0o600)), 0)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    private func deviceProjectJSON(generation: String) -> String {
        """
        {"id":"\(deviceProject)","deviceId":"\(device)","projectId":"\(project)","localInstanceId":"\(instance)","generation":"\(generation)","createdAt":"\(stamp)","updatedAt":"\(stamp)"}
        """
    }

    private func target(_ product: String, _ surface: String, _ entry: String) -> String {
        #"{"product":"\#(product)","surface":"\#(surface)","nativeEntry":"\#(entry)"}"#
    }

    private func bindingJSON(scope: String = "user", project: String? = nil, targets: [String]) -> String {
        let projectJSON = project.map { "\"\($0)\"" } ?? "null"
        return """
        {"id":"\(binding)","assetId":"\(asset)","scope":"\(scope)","projectId":\(projectJSON),"targets":[\(targets.joined(separator: ","))],"revisionSelector":{"kind":"followLatest","revisionId":null},"enabled":true,"generation":"1","requiredSemantics":null,"createdAt":"\(stamp)","updatedAt":"\(stamp)"}
        """
    }
}
