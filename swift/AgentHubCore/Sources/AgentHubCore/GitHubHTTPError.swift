import Foundation

/// Only selected status/rate-limit fields survive; no response URLs, tokens or headers are retained.
public struct GitHubHTTPError: Error, Equatable, Sendable, LocalizedError {
    public let status: Int
    public let message: String
    public let retryAfter: String?
    public let rateLimitRemaining: String?
    public let rateLimitReset: String?

    public var errorDescription: String? { message }
}
