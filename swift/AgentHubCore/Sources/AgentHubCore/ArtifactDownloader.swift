import AgentHubContract
import CryptoKit
import Foundation

/// Initial client subset, deliberately smaller than server 16 MiB/file and 64 MiB unpacked limits.
public struct ArtifactLimits: Equatable, Sendable {
    public let envelopeBytes: Int
    public let fileBytes: Int
    public let totalBytes: Int
    public let fileCount: Int
    public let deadline: Duration

    public init(envelopeBytes: Int = 67_108_864, fileBytes: Int = 1_048_576,
                totalBytes: Int = 8_388_608, fileCount: Int = 200, deadline: Duration = .seconds(120)) {
        self.envelopeBytes = envelopeBytes
        self.fileBytes = fileBytes
        self.totalBytes = totalBytes
        self.fileCount = fileCount
        self.deadline = deadline
    }

    public static let initial = ArtifactLimits()

    func validate() throws {
        guard (1...67_108_864).contains(envelopeBytes), (1...1_048_576).contains(fileBytes),
              (1...8_388_608).contains(totalBytes), (1...200).contains(fileCount), deadline > .zero else {
            throw ArtifactValidationError.unsupported(.invalidLimits)
        }
    }
}

public struct ValidatedArtifactFile: Equatable, Sendable {
    public let relativePath: String
    public let bytes: Data
    fileprivate init(relativePath: String, bytes: Data) { self.relativePath = relativePath; self.bytes = bytes }
}

/// The same typed content is hashed and returned for consumption. Raw envelope bytes are never exposed.
public struct ValidatedArtifactPayload: Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        case file(Data)
        case tree([ValidatedArtifactFile])
    }
    public let expectation: FrozenArtifactExpectation
    public let ticket: ArtifactDownloadTicket
    public let content: Content
    fileprivate init(expectation: FrozenArtifactExpectation, ticket: ArtifactDownloadTicket, content: Content) {
        self.expectation = expectation; self.ticket = ticket; self.content = content
    }
}

public struct ArtifactDownloader: Sendable {
    private let transport: any BoundedHTTPTransport
    private let now: @Sendable () -> Date
    private let policy: NetworkSessionPolicy

    public init(transport: any BoundedHTTPTransport, now: @escaping @Sendable () -> Date = { Date() },
                allowsInsecureHTTPForTesting: Bool = false) {
        self.transport = transport
        self.now = now
        self.policy = .init(purpose: .artifact, allowsInsecureHTTPForTesting: allowsInsecureHTTPForTesting)
    }

    public func download(expectation: FrozenArtifactExpectation, ticket: ArtifactDownloadTicket,
                         limits: ArtifactLimits = .initial) async throws -> ValidatedArtifactPayload {
        try Task.checkCancellation()
        try limits.validate()
        try check(expectation, ticket)
        guard let url = URL(string: ticket.url) else { throw HTTPTransportError.disallowedURL }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request = try policy.prepare(request)
        let response: BoundedHTTPResponse
        do {
            response = try await transport.read(request, budget: .init(maxBytes: limits.envelopeBytes, deadline: limits.deadline))
        } catch HTTPTransportError.declaredBodyTooLarge, HTTPTransportError.bodyTooLarge {
            throw ArtifactValidationError.unsupported(.envelopeBytes(limit: limits.envelopeBytes))
        }
        try Task.checkCancellation()
        try check(expectation, ticket)
        guard response.data.count <= limits.envelopeBytes, response.receivedBytes <= limits.envelopeBytes else {
            throw ArtifactValidationError.unsupported(.envelopeBytes(limit: limits.envelopeBytes))
        }
        guard (200..<300).contains(response.response.statusCode) else {
            throw ArtifactValidationError.httpStatus(response.response.statusCode)
        }
        let content = try ArtifactEnvelopeDecoder.decode(response.data, expectation: expectation, limits: limits)
        try Task.checkCancellation()
        try check(expectation, ticket)
        return ValidatedArtifactPayload(expectation: expectation, ticket: ticket, content: content)
    }

    private func check(_ expectation: FrozenArtifactExpectation, _ ticket: ArtifactDownloadTicket) throws {
        let instant = now()
        guard instant < expectation.planExpiry else { throw ArtifactValidationError.expiredPlan }
        guard let expiry = artifactDate(ticket.expiresAt.raw), instant < expiry else { throw ArtifactValidationError.expiredTicket }
        guard ticket.artifactId == expectation.artifactID else { throw ArtifactValidationError.ticketArtifactMismatch }
        guard expectation.resolvedRevisionIDs.contains(ticket.revisionId) else { throw ArtifactValidationError.ticketRevisionMismatch }
        guard ticket.digest == expectation.outputDigest else { throw ArtifactValidationError.digestMismatch }
    }
}

/// Foundation typed decoding intentionally does not promise raw JSON duplicate-key rejection.
enum ArtifactEnvelopeDecoder {
    private struct Envelope: Decodable {
        let layout: String
        let text: String?
        let files: [String: String]?
        struct Key: CodingKey {
            let stringValue: String
            let intValue: Int? = nil
            init?(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { return nil }
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            func key(_ raw: String) -> Key { Key(stringValue: raw)! }
            let keys = Set(c.allKeys.map(\.stringValue))
            layout = try c.decode(String.self, forKey: key("layout"))
            switch layout {
            case "file":
                guard keys == ["layout", "text"] else { throw ArtifactValidationError.invalidEnvelope }
                text = try c.decode(String.self, forKey: key("text")); files = nil
            case "tree":
                guard keys == ["layout", "files"] else { throw ArtifactValidationError.invalidEnvelope }
                files = try c.decode([String: String].self, forKey: key("files")); text = nil
            default: throw ArtifactValidationError.invalidEnvelope
            }
        }
    }

    static func decode(_ data: Data, expectation: FrozenArtifactExpectation, limits: ArtifactLimits) throws -> ValidatedArtifactPayload.Content {
        let envelope: Envelope
        do { envelope = try JSONDecoder().decode(Envelope.self, from: data) }
        catch { throw ArtifactValidationError.invalidEnvelope }
        if let text = envelope.text {
            guard expectation.expectedPayloadKind == .file else { throw ArtifactValidationError.layoutMismatch }
            let bytes = Data(text.utf8)
            try checkSizes([bytes.count], limits: limits)
            guard hash(bytes) == expectation.outputDigest.raw else { throw ArtifactValidationError.digestMismatch }
            return .file(bytes)
        }
        guard expectation.expectedPayloadKind == .tree else { throw ArtifactValidationError.layoutMismatch }
        guard let files = envelope.files else { throw ArtifactValidationError.invalidEnvelope }
        guard files.count <= limits.fileCount else { throw ArtifactValidationError.unsupported(.fileCount(limit: limits.fileCount)) }
        let entries = files.map { ArtifactTreeDigestEntry(path: $0.key, text: $0.value) }
            .sorted { $0.path.utf16.lexicographicallyPrecedes($1.path.utf16) }
        for entry in entries { try validatePath(entry.path) }
        let paths = Set(entries.map(\.path))
        for entry in entries {
            let segments = entry.path.split(separator: "/")
            for length in 1..<segments.count {
                if paths.contains(segments.prefix(length).joined(separator: "/")) { throw ArtifactValidationError.invalidPath }
            }
        }
        try checkSizes(entries.map { $0.text.utf8.count }, limits: limits)
        // Canonical-equivalent dictionary key folding loses an entry and MUST fail this content check.
        guard ContractCanonical.artifactTreeDigestV1(entries) == expectation.outputDigest.raw else {
            throw ArtifactValidationError.digestMismatch
        }
        return .tree(entries.map { ValidatedArtifactFile(relativePath: $0.path, bytes: Data($0.text.utf8)) })
    }

    private static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    private static func checkSizes(_ sizes: [Int], limits: ArtifactLimits) throws {
        guard sizes.count <= limits.fileCount else { throw ArtifactValidationError.unsupported(.fileCount(limit: limits.fileCount)) }
        var total = 0
        for size in sizes {
            guard size <= limits.fileBytes else { throw ArtifactValidationError.unsupported(.fileBytes(limit: limits.fileBytes)) }
            let (next, overflow) = total.addingReportingOverflow(size)
            guard !overflow, next <= limits.totalBytes else { throw ArtifactValidationError.unsupported(.totalBytes(limit: limits.totalBytes)) }
            total = next
        }
    }

    private static func validatePath(_ path: String) throws {
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !path.contains("\\"), !path.contains(":"),
              !path.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }),
              segments.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw ArtifactValidationError.invalidPath
        }
    }
}
