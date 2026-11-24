import Foundation

public struct LocalInstallationRecord: Codable, Equatable, Sendable {
    public var serviceURL: String
    public var accountID: String
    public var deviceID: String

    public init(serviceURL: String, accountID: String, deviceID: String) {
        self.serviceURL = serviceURL
        self.accountID = accountID
        self.deviceID = deviceID
    }
}

/// Remembers which server device belongs to this Mac. Tokens are not stored here.
public struct LocalInstallationStore: Sendable {
    public enum StoreError: Error, Equatable {
        case corrupt
    }

    private struct FileBody: Codable {
        var records: [LocalInstallationRecord]
        var cursors: [String: String]
    }

    private let fileURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(directory: URL) {
        fileURL = directory.appendingPathComponent("installations.json", isDirectory: false)
    }

    public static func applicationSupport() -> LocalInstallationStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return LocalInstallationStore(directory: base.appendingPathComponent("AgentHub", isDirectory: true))
    }

    public static func normalizeServiceURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed), let scheme = components.scheme, let host = components.host else {
            return trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        }
        components.scheme = scheme.lowercased()
        components.host = host.lowercased()
        if components.path.count > 1, components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        var text = components.string ?? trimmed
        if text.hasSuffix("/") { text.removeLast() }
        return text
    }

    public func deviceID(serviceURL: String, accountID: String) throws -> String? {
        try load().records.first {
            $0.serviceURL == Self.normalizeServiceURL(serviceURL) && $0.accountID == accountID
        }?.deviceID
    }

    public func record(serviceURL: String, accountID: String, deviceID: String) throws {
        var body = try load()
        let key = Self.normalizeServiceURL(serviceURL)
        body.records.removeAll { $0.serviceURL == key && $0.accountID == accountID }
        body.records.append(LocalInstallationRecord(serviceURL: key, accountID: accountID, deviceID: deviceID))
        try save(body)
    }

    public func forget(serviceURL: String, accountID: String) throws {
        var body = try load()
        let key = Self.normalizeServiceURL(serviceURL)
        body.records.removeAll { $0.serviceURL == key && $0.accountID == accountID }
        try save(body)
    }

    public func syncCursor(serviceURL: String, accountID: String) throws -> String {
        let key = cursorKey(serviceURL: serviceURL, accountID: accountID)
        return try load().cursors[key] ?? "0"
    }

    public func setSyncCursor(_ cursor: String, serviceURL: String, accountID: String) throws {
        var body = try load()
        body.cursors[cursorKey(serviceURL: serviceURL, accountID: accountID)] = cursor
        try save(body)
    }

    private func cursorKey(serviceURL: String, accountID: String) -> String {
        "\(Self.normalizeServiceURL(serviceURL))\n\(accountID)"
    }

    private func load() throws -> FileBody {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return FileBody(records: [], cursors: [:])
        }
        let data = try Data(contentsOf: fileURL)
        do {
            let body = try decoder.decode(FileBody.self, from: data)
            if body.records.contains(where: { $0.serviceURL.isEmpty || $0.accountID.isEmpty || $0.deviceID.isEmpty }) {
                throw StoreError.corrupt
            }
            return body
        } catch is StoreError {
            throw StoreError.corrupt
        } catch {
            throw StoreError.corrupt
        }
    }

    private func save(_ body: FileBody) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(body)
        try data.write(to: fileURL, options: .atomic)
    }
}
