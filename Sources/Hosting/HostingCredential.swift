import Foundation

/// What a sign-in or a refresh hands out: the access token for API requests and, where the service expires tokens, the refresh token that renews it.
/// GitHub expires an access token after eight hours and its refresh token after six months; using a refresh token invalidates it and the old access token, so the new pair replaces the stored one.
public struct HostingCredential: Codable, Equatable, Sendable {
    public let accessToken: String
    public let refreshToken: String?
    /// When the access token stops working; nil when it does not expire.
    public let expiresAt: Date?

    public init(accessToken: String, refreshToken: String? = nil, expiresAt: Date? = nil) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
    }

    /// Whether to renew the access token before using it: it expires within a minute and a refresh token can renew it.
    public func needsRefresh(at now: Date = Date()) -> Bool {
        guard refreshToken != nil, let expiresAt else { return false }
        return expiresAt.timeIntervalSince(now) < 60
    }
}
