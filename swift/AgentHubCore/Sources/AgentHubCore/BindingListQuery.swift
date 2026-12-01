import Foundation

/// Cloud distribution intentions. This query never includes a local path or inventory payload.
public struct BindingListQuery: Equatable, Sendable {
    public var scope: String?
    public var assetId: String?
    public var projectId: String?
    public var product: String?
    public var assetKind: String?
    public var q: String?
    public var enabled: Bool?
    public var includeDeleted: Bool
    public var deviceId: String?
    public var cursor: String?
    public var limit: Int?
    public var snapshotCursor: String?

    public init(scope: String? = nil, assetId: String? = nil, projectId: String? = nil,
                product: String? = nil, assetKind: String? = nil, q: String? = nil, enabled: Bool? = nil,
                includeDeleted: Bool = false, deviceId: String? = nil, cursor: String? = nil,
                limit: Int? = nil, snapshotCursor: String? = nil) {
        self.scope = scope; self.assetId = assetId; self.projectId = projectId; self.product = product
        self.assetKind = assetKind; self.q = q; self.enabled = enabled; self.includeDeleted = includeDeleted
        self.deviceId = deviceId; self.cursor = cursor; self.limit = limit; self.snapshotCursor = snapshotCursor
    }

    var queryItems: [URLQueryItem] {
        var pairs: [(String, String?)] = [
            ("scope", scope), ("assetId", assetId), ("projectId", projectId), ("product", product),
            ("assetKind", assetKind), ("q", q), ("enabled", enabled.map { $0 ? "true" : "false" }),
            ("deviceId", deviceId), ("cursor", cursor), ("limit", limit.map(String.init)),
            ("snapshotCursor", snapshotCursor),
        ]
        if includeDeleted { pairs.append(("includeDeleted", "true")) }
        return pairs.compactMap { key, value in value.map { URLQueryItem(name: key, value: $0) } }
    }

    /// A later page must send both cursors. The first page sends neither.
    public func page(cursor: String?, snapshotCursor: String?) -> BindingListQuery {
        var copy = self
        copy.cursor = cursor
        copy.snapshotCursor = snapshotCursor
        return copy
    }
}
