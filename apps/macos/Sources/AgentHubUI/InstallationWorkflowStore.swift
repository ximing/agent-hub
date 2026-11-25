import AgentHubCore
import Foundation

struct InstallationIntent: Codable, Sendable, Equatable {
    var id: String
    var service: String
    var accountID: String
    var deviceID: String
    var assetID: String
    var assetName: String
    var slug: String
    var product: LocalAgentProduct
    var projectPath: String?
    var automaticUpdates: Bool
    var pinnedRevisionID: String
    var projectID: String?
    var localInstanceID: String
    var deviceProjectID: String?
    var mappingGeneration: String
    var profileID: String
    var bindingID: String?
    var createKey: String
    var installationID: String?
    var subscriptionUncertain: Bool
    var pendingReceipt: InstallationPendingReceipt?
    var homePath: String? = nil
    var configurationPath: String? = nil

    var scope: String { projectPath == nil ? "user" : "project" }
}

struct InstallationPendingReceipt: Codable, Sendable, Equatable {
    var id: String
    var planID: String
    var operationID: String
    var attemptID: String
    var groupID: String
    var ownerSetDigest: String
    var outputDigest: String
    var appliedAt: String
    var fileHashes: [String: String]
    var logicalRoot: String
    var slug: String
}

/// Non-secret local workflow metadata. Asset bytes, credentials and scan results are never cached here.
actor InstallationWorkflowStore {
    // Account switches replace the model/actor. Serialize their brief disk transactions
    // across instances too, so an old account save cannot drop a newer account intent.
    private static let diskLock = NSLock()
    let directory: URL
    init(directory: URL) { self.directory = directory }
    private var file: URL { directory.appendingPathComponent("installation-workflows.json") }
    func intents(service: String, accountID: String, deviceID: String) throws -> [InstallationIntent] {
        try Self.diskLock.withLock {
            try load().filter { $0.service == service && $0.accountID == accountID && $0.deviceID == deviceID }
        }
    }
    func save(_ intent: InstallationIntent) throws {
        try Self.diskLock.withLock {
            var values = try load()
            values.removeAll { $0.id == intent.id }
            values.append(intent)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(values).write(to: file, options: .atomic)
        }
    }
    private func load() throws -> [InstallationIntent] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try JSONDecoder().decode([InstallationIntent].self, from: Data(contentsOf: file))
    }
}
