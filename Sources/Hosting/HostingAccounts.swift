import Foundation
import os

/// The signed-in accounts and their tokens, and the requests made with them through the provider of each account's service:
/// sign-in, sign-out, the repositories the accounts see, and the pull requests of a repository with the account that fits it.
/// An account whose token its service refused is marked as needing a new sign-in; its requests stop until then, so an expired token never fails every fetch again.
public actor HostingAccounts: PullRequestSource, HostingAuthorization {
    /// How a signed-in account stands.
    public enum State: Equatable, Sendable {
        case signedIn
        /// The service refused the token.
        case expired
        /// The Keychain refused this build the token, typically because a differently signed build stored it; a new sign-in stores it for this build.
        case keychainRefused
    }

    private static let logger = Logger(subsystem: "app.gitbonsai", category: "hosting")
    private let tokens: any TokenStore
    private let providers: [HostingService: any HostingProvider]
    private var expired: Set<HostingAccount> = []
    private var refused: Set<HostingAccount> = []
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

    /// The signed-in accounts in sign-in order, each with how it stands; none when the Keychain refuses the list, which the store logs.
    public func accounts() -> [(account: HostingAccount, state: State)] {
        storedAccounts().map { account in
            if refused.contains(account) { return (account, .keychainRefused) }
            return (account, expired.contains(account) ? .expired : .signedIn)
        }
    }

    private func storedAccounts() -> [HostingAccount] {
        do {
            return try tokens.accounts()
        } catch {
            Self.logger.error("Accounts unavailable: \(String(describing: type(of: error)), privacy: .public)")
            return []
        }
    }

    /// The code the user enters on the service's page.
    public nonisolated func startSignIn(to service: HostingService) async throws -> DeviceAuthorization {
        guard let provider = providers[service], provider.canSignIn else { throw SignInError.notConfigured }
        do {
            return try await provider.startSignIn()
        } catch {
            Self.logger.error("Sign-in to \(service.host, privacy: .public) could not start: \(String(describing: error), privacy: .private)")
            throw error
        }
    }

    /// Waits for the user to authorize the code, asks who the token belongs to and stores it; signing in again with an account replaces its token.
    @discardableResult
    public func completeSignIn(_ authorization: DeviceAuthorization, to service: HostingService) async throws -> HostingAccount {
        guard let provider = providers[service] else { throw SignInError.notConfigured }
        let account: HostingAccount
        let token: String
        do {
            token = try await provider.token(for: authorization)
            account = HostingAccount(service: service, login: try await provider.login(token: token))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            Self.logger.error("Sign-in to \(service.host, privacy: .public) failed: \(String(describing: error), privacy: .private)")
            throw error
        }
        try tokens.save(token, for: account)
        Self.logger.info("Signed in \(account.id, privacy: .private) on \(service.host, privacy: .public)")
        expired.remove(account)
        refused.remove(account)
        continuation.yield()
        return account
    }

    public func signOut(_ account: HostingAccount) throws {
        try tokens.remove(account)
        expired.remove(account)
        refused.remove(account)
        continuation.yield()
    }

    public func authorized(_ request: URLRequest, for repository: HostedRepository) -> URLRequest? {
        guard let usable = try? usableAccount(for: repository) else { return nil }
        // A Keychain error is already logged and recorded by `usableAccount`; the request then goes out unsigned.
        var signed = request
        usable.provider.authorize(&signed, token: usable.token)
        return signed
    }

    public func pullRequests(in repository: HostedRepository, branches: [String]) async throws -> [PullRequest]? {
        guard let usable = try usableAccount(for: repository) else { return nil }
        do {
            return try await usable.provider.pullRequests(in: repository, branches: branches, token: usable.token)
        } catch HostingError.unauthorized {
            Self.logger.error("\(repository.host.host, privacy: .public) refused the token of \(usable.account.id, privacy: .private): marked as needing a new sign-in")
            expired.insert(usable.account)
            continuation.yield()
            throw HostingError.unauthorized
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            Self.logger.error("Pull requests from \(repository.host.host, privacy: .public) failed: \(String(describing: error), privacy: .private)")
            throw error
        }
    }

    /// The repositories every usable account on `service` sees, each once, in the order the accounts were signed in; empty without an account.
    public func repositories(on service: HostingService) async throws -> [RemoteRepository] {
        guard let provider = providers[service] else { return [] }
        var found: [RemoteRepository] = []
        var seen: Set<String> = []
        for account in storedAccounts() where account.service == service && !expired.contains(account) {
            guard let token = try tokens.token(for: account) else { continue }
            do {
                for repository in try await provider.repositories(token: token) where seen.insert(repository.fullName.lowercased()).inserted { found.append(repository) }
            } catch HostingError.unauthorized {
                Self.logger.error("\(service.host, privacy: .public) refused the token of \(account.id, privacy: .private): marked as needing a new sign-in")
                expired.insert(account)
                continuation.yield()
            }
        }
        return found
    }

    /// The account that fits `repository` with its provider and token; nil without one, or while it needs a new sign-in.
    /// Throws the Keychain's error when it refuses the token, after marking the account so the settings say why.
    private func usableAccount(for repository: HostedRepository) throws -> (provider: any HostingProvider, account: HostingAccount, token: String)? {
        guard let provider = providers[repository.host], let account = HostingAccount.account(for: repository, among: storedAccounts()), !expired.contains(account) else { return nil }
        let token: String?
        do {
            token = try tokens.token(for: account)
        } catch {
            if refused.insert(account).inserted { continuation.yield() }
            throw error
        }
        if refused.remove(account) != nil { continuation.yield() }
        guard let token else { return nil }
        return (provider, account, token)
    }
}
