import Foundation

/// The signed-in accounts and their tokens, and the requests made with them through the provider of each account's service:
/// sign-in, sign-out, and the pull requests of a repository with the account that fits it.
/// An account whose token its service refused is marked as needing a new sign-in; its requests stop until then, so an expired token never fails every fetch again.
public actor HostingAccounts: PullRequestSource, HostingAuthorization {
    private let tokens: any TokenStore
    private let providers: [HostingService: any HostingProvider]
    private var expired: Set<HostingAccount> = []
    /// One element per change of the accounts or their sign-in state.
    public nonisolated let changes: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation

    public init(tokens: any TokenStore, providers: [any HostingProvider]) {
        self.tokens = tokens
        self.providers = Dictionary(providers.map { ($0.service, $0) }) { first, _ in first }
        (changes, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    /// The services this build has a provider for, in `HostingService` order.
    public nonisolated var services: [HostingService] {
        HostingService.allCases.filter { providers[$0] != nil }
    }

    /// Whether this build can sign in to `service`.
    public nonisolated func canSignIn(to service: HostingService) -> Bool {
        providers[service]?.canSignIn == true
    }

    /// The signed-in accounts in sign-in order, each with whether it needs to sign in again.
    public func accounts() -> [(account: HostingAccount, needsSignIn: Bool)] {
        ((try? tokens.accounts()) ?? []).map { ($0, expired.contains($0)) }
    }

    /// The code the user enters on the service's page.
    public nonisolated func startSignIn(to service: HostingService) async throws -> DeviceAuthorization {
        guard let provider = providers[service], provider.canSignIn else { throw SignInError.notConfigured }
        return try await provider.startSignIn()
    }

    /// Waits for the user to authorize the code, asks who the token belongs to and stores it; signing in again with an account replaces its token.
    @discardableResult
    public func completeSignIn(_ authorization: DeviceAuthorization, to service: HostingService) async throws -> HostingAccount {
        guard let provider = providers[service] else { throw SignInError.notConfigured }
        let token = try await provider.token(for: authorization)
        let account = HostingAccount(service: service, login: try await provider.login(token: token))
        try tokens.save(token, for: account)
        expired.remove(account)
        continuation.yield()
        return account
    }

    public func signOut(_ account: HostingAccount) throws {
        try tokens.remove(account)
        expired.remove(account)
        continuation.yield()
    }

    public func authorized(_ request: URLRequest, for repository: HostedRepository) -> URLRequest? {
        guard let usable = try? usableAccount(for: repository) else { return nil }
        var signed = request
        usable.provider.authorize(&signed, token: usable.token)
        return signed
    }

    public func pullRequests(in repository: HostedRepository, branches: [String]) async throws -> [PullRequest]? {
        guard let usable = try usableAccount(for: repository) else { return nil }
        do {
            return try await usable.provider.pullRequests(in: repository, branches: branches, token: usable.token)
        } catch HostingError.unauthorized {
            expired.insert(usable.account)
            continuation.yield()
            throw HostingError.unauthorized
        }
    }

    /// The account that fits `repository` with its provider and token; nil without one, or while it needs a new sign-in.
    private func usableAccount(for repository: HostedRepository) throws -> (provider: any HostingProvider, account: HostingAccount, token: String)? {
        guard let provider = providers[repository.host], let account = HostingAccount.account(for: repository, among: (try? tokens.accounts()) ?? []), !expired.contains(account), let token = try tokens.token(for: account) else { return nil }
        return (provider, account, token)
    }
}
