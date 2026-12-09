import Foundation

public struct ExternalSkillSummary: Codable, Equatable, Sendable, Identifiable {
    public var id: String { externalId }
    public let externalId: String
    public let slug: String
    public let name: String
    public let title: String
    public let description: String?
    public let author: String?
    public let visibility: String?
    public let verified: Bool?
    public let tags: [String]?
    public let updatedAt: String?
    public let version: String?
    public let locatorHints: [String: String]?
    public init(externalId: String, slug: String, name: String, title: String, description: String? = nil,
                author: String? = nil, visibility: String? = nil, verified: Bool? = nil, tags: [String]? = nil,
                updatedAt: String? = nil, version: String? = nil, locatorHints: [String: String]? = nil) {
        self.externalId = externalId; self.slug = slug; self.name = name; self.title = title; self.description = description
        self.author = author; self.visibility = visibility; self.verified = verified; self.tags = tags
        self.updatedAt = updatedAt; self.version = version; self.locatorHints = locatorHints
    }
}
public struct PluginHealthcheckResult: Codable, Equatable, Sendable {
    public let status: String
    public let message: String
    public let cliVersion: String?
    public init(status: String, message: String, cliVersion: String? = nil) { self.status = status; self.message = message; self.cliVersion = cliVersion }
}
public struct ExternalSkillSearchRequest: Codable, Equatable, Sendable {
    public let query: String
    public let filters: [String: PluginValue]
    public let page: Int
    public let pageSize: Int
    public init(query: String = "", filters: [String: PluginValue] = [:], page: Int = 1, pageSize: Int = 20) {
        self.query = query; self.filters = filters; self.page = page; self.pageSize = pageSize
    }
}
public struct ExternalSkillSearchResult: Codable, Equatable, Sendable {
    public let page: Int
    public let pageSize: Int
    public let total: Int
    public let hasMore: Bool
    public let items: [ExternalSkillSummary]
    public init(page: Int, pageSize: Int, total: Int, hasMore: Bool, items: [ExternalSkillSummary]) {
        self.page = page; self.pageSize = pageSize; self.total = total; self.hasMore = hasMore; self.items = items
    }
}
public struct ExternalSkillFetchRequest: Codable, Equatable, Sendable {
    public let externalId: String
    public let name: String
    public let version: String?
    public let locatorHints: [String: String]
    public init(externalId: String, name: String, version: String? = nil, locatorHints: [String: String] = [:]) {
        self.externalId = externalId; self.name = name; self.version = version; self.locatorHints = locatorHints
    }
}
public struct ExternalSkillFetchResult: Equatable, Sendable {
    public let skillDirectory: URL
    public let stagingDirectory: URL
    public let externalId: String
    public let externalName: String
    public let slug: String
    public let title: String
    public let upstreamVersion: String?
    public let locatorHints: [String: String]
    public func readPackage() throws -> SkillPackageDraft { try LiveSkillPackageImporter().readLocalDirectory(url: skillDirectory) }
    public func readExternalPackage() throws -> ExternalSkillPackage { try ExternalSkillPackageReader.read(url: skillDirectory) }
    public func cleanup() throws { try FileManager.default.removeItem(at: stagingDirectory) }
}
public struct ExternalSkillUpdateItem: Codable, Equatable, Sendable {
    public let externalId: String
    public let externalName: String
    public let upstreamVersion: String?
    public let locatorHints: [String: String]
    public init(externalId: String, externalName: String, upstreamVersion: String? = nil, locatorHints: [String: String] = [:]) {
        self.externalId = externalId; self.externalName = externalName; self.upstreamVersion = upstreamVersion; self.locatorHints = locatorHints
    }
}
public struct ExternalSkillUpdate: Codable, Equatable, Sendable {
    public let externalId: String
    public let latestVersion: String?
    public let hasUpdate: Bool
    /// A negative version probe needs a baseline on both sides.
    func confirmsCurrentVersion(installedVersion: String?) -> Bool {
        !hasUpdate && installedVersion?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            && latestVersion?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }
    public init(externalId: String, latestVersion: String?, hasUpdate: Bool) { self.externalId = externalId; self.latestVersion = latestVersion; self.hasUpdate = hasUpdate }
}
public protocol SkillSourceProvider: Sendable {
    func healthcheck() async throws -> PluginHealthcheckResult
    func search(_ request: ExternalSkillSearchRequest) async throws -> ExternalSkillSearchResult
    func fetch(_ request: ExternalSkillFetchRequest) async throws -> ExternalSkillFetchResult
    func checkUpdates(_ items: [ExternalSkillUpdateItem]) async throws -> [ExternalSkillUpdate]
}
public struct ExecSkillSourceProvider: SkillSourceProvider {
    public let runner: ExecPluginRunner
    public let config: [String: PluginValue]
    private let secrets: [String: String]
    public init(runner: ExecPluginRunner, config: [String: PluginValue] = [:], secrets: [String: String] = [:]) {
        self.runner = runner; self.config = config; self.secrets = secrets
    }
    public func healthcheck() async throws -> PluginHealthcheckResult {
        let result: PluginHealthcheckResult = try await call("healthcheck", [:])
        guard ["ok", "auth_required", "missing_binary", "error"].contains(result.status) else { throw pluginFailure("INVALID_RESPONSE", "Plugin returned an invalid health status.") }
        return result
    }
    public func search(_ request: ExternalSkillSearchRequest) async throws -> ExternalSkillSearchResult {
        guard request.page > 0, (1...100).contains(request.pageSize), request.filters.values.allSatisfy({ if case .string = $0 { true } else if case .bool = $0 { true } else { false } }) else { throw pluginFailure("INVALID_REQUEST", "Invalid search pagination or filters.") }
        let result: ExternalSkillSearchResult = try await call("search", object(request))
        guard result.page > 0, result.pageSize > 0, result.total >= 0, result.items.count <= 100,
              result.items.allSatisfy({ !$0.externalId.isEmpty && !$0.name.isEmpty }) else { throw pluginFailure("INVALID_RESPONSE", "Plugin returned invalid search results.") }
        return result
    }
    public func fetch(_ request: ExternalSkillFetchRequest) async throws -> ExternalSkillFetchResult {
        guard !request.externalId.isEmpty, !request.name.isEmpty else { throw pluginFailure("INVALID_REQUEST", "External skill identity is required.") }
        let values = try await runner.run(action: "fetch", payload: object(request), config: config, secrets: secrets)
        guard let stage = values["_stagingDir"]?.stringValue else { throw pluginFailure("INVALID_RESPONSE", "Missing staging directory.") }
        do {
            struct Body: Decodable {
                let skillDir: String; let externalId: String; let externalName: String; let slug: String; let title: String
                let upstreamVersion: String?; let locatorHints: [String: String]?
            }
            let data: Body = try decode(values)
            guard data.externalId == request.externalId, !data.externalName.isEmpty else { throw pluginFailure("INVALID_RESPONSE", "Fetched skill identity differs from the request.") }
            return ExternalSkillFetchResult(skillDirectory: URL(fileURLWithPath: data.skillDir), stagingDirectory: URL(fileURLWithPath: stage),
                externalId: data.externalId, externalName: data.externalName, slug: data.slug, title: data.title,
                upstreamVersion: data.upstreamVersion, locatorHints: data.locatorHints ?? [:])
        } catch { try? FileManager.default.removeItem(atPath: stage); throw error }
    }
    public func checkUpdates(_ items: [ExternalSkillUpdateItem]) async throws -> [ExternalSkillUpdate] {
        struct Request: Encodable { let items: [ExternalSkillUpdateItem] }
        struct Response: Decodable { let updates: [ExternalSkillUpdate] }
        let result: Response = try await call("checkUpdates", object(Request(items: items)))
        let ids = Set(items.map(\.externalId))
        guard result.updates.allSatisfy({ ids.contains($0.externalId) }), Set(result.updates.map(\.externalId)).count == result.updates.count else { throw pluginFailure("INVALID_RESPONSE", "Plugin returned updates for unknown skills.") }
        return result.updates
    }
    private func object<T: Encodable>(_ value: T) throws -> [String: PluginValue] { try JSONDecoder().decode([String: PluginValue].self, from: JSONEncoder().encode(value)) }
    private func decode<T: Decodable>(_ values: [String: PluginValue]) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: JSONEncoder().encode(values)) }
        catch { throw pluginFailure("INVALID_RESPONSE", "Plugin response does not match the action schema.") }
    }
    private func call<T: Decodable>(_ action: String, _ payload: [String: PluginValue]) async throws -> T {
        try decode(await runner.run(action: action, payload: payload, config: config, secrets: secrets))
    }
}
