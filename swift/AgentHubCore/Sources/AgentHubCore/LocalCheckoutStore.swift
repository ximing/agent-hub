import Foundation

/// A checkout of a server project on this Mac. The directory stays local and is never uploaded.
public struct LocalCheckout: Codable, Equatable, Sendable {
    public var deviceProjectID: String
    public var projectID: String
    public var localInstanceID: String
    public var directoryPath: String

    public init(deviceProjectID: String, projectID: String, localInstanceID: String, directoryPath: String) {
        self.deviceProjectID = deviceProjectID
        self.projectID = projectID
        self.localInstanceID = localInstanceID
        self.directoryPath = directoryPath
    }
}

/// Remembers which folder on this Mac belongs to a server project. Paths are not sent to the server.
public struct LocalCheckoutStore: Sendable {
    public enum StoreError: Error, Equatable {
        case corrupt
    }

    private struct FileBody: Codable {
        var checkouts: [LocalCheckout]
    }

    private let fileURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(directory: URL) {
        fileURL = directory.appendingPathComponent("checkouts.json", isDirectory: false)
    }

    public static func applicationSupport() -> LocalCheckoutStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return LocalCheckoutStore(directory: base.appendingPathComponent("AgentHub", isDirectory: true))
    }

    public func checkouts() throws -> [LocalCheckout] {
        try load().checkouts
    }

    /// The latest remembered folder for this project, if this Mac has one.
    public func checkout(projectID: String) throws -> LocalCheckout? {
        try load().checkouts.last { $0.projectID == projectID }
    }

    /// Replaces any record with the same deviceProjectID.
    public func remember(_ checkout: LocalCheckout) throws {
        guard !checkout.deviceProjectID.isEmpty, !checkout.projectID.isEmpty,
              !checkout.localInstanceID.isEmpty, !checkout.directoryPath.isEmpty
        else { throw StoreError.corrupt }
        var body = try load()
        body.checkouts.removeAll { $0.deviceProjectID == checkout.deviceProjectID }
        body.checkouts.append(checkout)
        try save(body)
    }

    private func load() throws -> FileBody {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return FileBody(checkouts: [])
        }
        let data = try Data(contentsOf: fileURL)
        do {
            let body = try decoder.decode(FileBody.self, from: data)
            if body.checkouts.contains(where: {
                $0.deviceProjectID.isEmpty || $0.projectID.isEmpty || $0.localInstanceID.isEmpty || $0.directoryPath.isEmpty
            }) {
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
