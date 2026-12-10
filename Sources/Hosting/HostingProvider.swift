import Foundation

/// One hosting service's API: how to sign in, who a token belongs to, and the pull requests of a repository.
/// `HostingAccounts` keeps the tokens and picks the account; a provider only talks to its service. GitHub is the first (`GitHubProvider`); GitLab and Bitbucket join as further conformers.
public protocol HostingProvider: Sendable {
    var service: HostingService { get }
    /// Whether this build can sign in at all, such as with an OAuth App registered for it.
    var canSignIn: Bool { get }
    /// Starts a sign-in in which the user enters a code on the service's web page.
    func startSignIn() async throws -> DeviceAuthorization
    /// Waits until the user authorized the code and returns the token. Cancelling the task stops waiting.
    func token(for authorization: DeviceAuthorization) async throws -> String
    /// The login of the account a token belongs to.
    func login(token: String) async throws -> String
    /// The pull requests whose head branch is named one of `branches`, from any owner.
    func pullRequests(in repository: HostedRepository, branches: [String], token: String) async throws -> [PullRequest]
}

/// A code the user enters at `verificationURL`, and what the provider waits with (RFC 8628).
public struct DeviceAuthorization: Sendable, Equatable {
    public let userCode: String
    public let verificationURL: URL
    let deviceCode: String
    let interval: Duration
    public let expiresAt: Date
}

/// Why a sign-in ended without a token.
public enum SignInError: Error, Equatable {
    /// The build has no OAuth App for the service, the service does not know it, or its device flow is off.
    case notConfigured
    /// The user declined in the browser.
    case denied
    /// The code ran out before the user entered it.
    case expired
    case unexpected(String)
}

/// Why a request with a token failed.
public enum HostingError: Error, Equatable {
    /// The token was revoked or expired.
    case unauthorized
    /// The service does not show the repository to this account.
    case notFound
    case rateLimited
    case unexpected(String)
}
