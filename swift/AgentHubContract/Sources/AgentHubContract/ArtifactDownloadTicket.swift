import Foundation

/// Exact artifact ticket. All five fields are required and non-null; digest identifies content.
public struct ArtifactDownloadTicket: Codable, Equatable, Sendable {
    public let artifactId: Id
    public let revisionId: Id
    public let url: String
    public let digest: Sha256Hex
    public let expiresAt: IsoDateTime

    public init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(Set(CodingKeys.allCases.map(\.rawValue)))
        let container = try decoder.container(keyedBy: CodingKeys.self)
        artifactId = try container.decodeRequired(Id.self, forKey: .artifactId)
        revisionId = try container.decodeRequired(Id.self, forKey: .revisionId)
        url = try container.decodeRequired(String.self, forKey: .url)
        digest = try container.decodeRequired(Sha256Hex.self, forKey: .digest)
        expiresAt = try container.decodeRequired(IsoDateTime.self, forKey: .expiresAt)
        guard let parsed = URL(string: url), ["http", "https"].contains(parsed.scheme?.lowercased() ?? ""),
              let host = parsed.host, !host.isEmpty, parsed.user == nil, parsed.password == nil,
              parsed.fragment == nil else { throw corrupt("invalid artifact ticket URL") }
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case artifactId, revisionId, url, digest, expiresAt }
}
