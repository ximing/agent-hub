import Foundation

public struct BindingManagementItem: Equatable, Sendable, Decodable {
    public let binding: Binding
    public let tombstonedAt: IsoDateTime?
    public let resolvedRevisionId: Id?
    public let asset: Asset?
    public let subscription: DeviceSubscription?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        binding = try c.decodeRequired(Binding.self, forKey: .binding)
        tombstonedAt = try c.decodeRequiredNullable(IsoDateTime.self, forKey: .tombstonedAt)
        resolvedRevisionId = try c.decodeRequiredNullable(Id.self, forKey: .resolvedRevisionId)
        asset = try c.decodeRequiredNullable(Asset.self, forKey: .asset)
        subscription = try c.decodeRequiredNullable(DeviceSubscription.self, forKey: .subscription)
    }
    enum CodingKeys: String, CodingKey { case binding, tombstonedAt, resolvedRevisionId, asset, subscription }
}

public struct BindingManagementPage: Equatable, Sendable, Decodable {
    public let items: [BindingManagementItem]
    public let nextCursor: Cursor?
    public let total: Int
    public let deviceId: Id?
    public let snapshotCursor: Cursor

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeRequired([BindingManagementItem].self, forKey: .items)
        nextCursor = try c.decodeRequiredNullable(Cursor.self, forKey: .nextCursor)
        total = try c.decodeRequired(Int.self, forKey: .total)
        guard total >= 0, total <= 9_007_199_254_740_991 else { throw corrupt("invalid binding count") }
        deviceId = try c.decodeRequiredNullable(Id.self, forKey: .deviceId)
        snapshotCursor = try c.decodeRequired(Cursor.self, forKey: .snapshotCursor)
    }
    enum CodingKeys: String, CodingKey { case items, nextCursor, total, deviceId, snapshotCursor }
}
