import Foundation
import os

/// The signed-in accounts and their tokens, and the requests made with them through the provider of each account's service:
/// sign-in, sign-out, the repositories the accounts see, and the pull requests of a repository with the account that fits it.
/// An access token that expires is renewed with its refresh token shortly before it does, and once more when the service refuses it anyway; one refresh at a time per account, because a refresh token works only once.
/// An account whose token its service refused and could not be renewed is marked as needing a new sign-in; its requests stop until then, so an expired token never fails every fetch again.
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
    private var refreshes: [HostingAccount: Task<HostingCredential, Error>] = [:]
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
        let credential: HostingCredential
        do {
            credential = try await provider.credential(for: authorization)
            account = HostingAccount(service: service, login: try await provider.login(token: credential.accessToken))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            Self.logger.error("Sign-in to \(service.host, privacy: .public) failed: \(String(describing: error), privacy: .private)")
            throw error
        }
        try tokens.save(credential, for: account)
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

    public func authorized(_ request: URLRequest, for repository: HostedRepository) async -> URLRequest? {
        // A Keychain or refresh error is already logged by `usableAccount`; the request then goes out unsigned.
        guard let usable = try? await usableAccount(for: repository) else { return nil }
        var signed = request
        usable.provider.authorize(&signed, token: usable.credential.accessToken)
        return signed
    }

    public func pullRequests(in repository: HostedRepository, branches: [String]) async throws -> [PullRequest]? {
        guard let usable = try await usableAccount(for: repository) else { return nil }
        do {
            do {
                return try await usable.provider.pullRequests(in: repository, branches: branches, token: usable.credential.accessToken)
            } catch HostingError.unauthorized where usable.credential.refreshToken != nil {
                // The service refused a token it should still accept, such as after a clock change: renew it once and retry.
                Self.logger.info("\(repository.host.host, privacy: .public) refused the token of \(usable.account.id, privacy: .private): refreshing")
                let renewed = try await refreshed(usable.credential, of: usable.account, with: usable.provider)
                return try await usable.provider.pullRequests(in: repository, branches: branches, token: renewed.accessToken)
            }
        } catch HostingError.unauthorized {
            markExpired(usable.account, on: repository.host)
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
        for account in storedAccounts() where account.service == service {
            guard let credential = try await usableCredential(of: account, with: provider) else { continue }
            do {
                for repository in try await provider.repositories(token: credential.accessToken) where seen.insert(repository.fullName.lowercased()).inserted { found.append(repository) }
            } catch HostingError.unauthorized {
                markExpired(account, on: service)
            }
        }
        return found
    }

    private func markExpired(_ account: HostingAccount, on service: HostingService) {
        Self.logger.error("\(service.host, privacy: .public) refused the token of \(account.id, privacy: .private): marked as needing a new sign-in")
        expired.insert(account)
        continuation.yield()
    }

    /// The account that fits `repository` with its provider and a current credential; nil without one, or while it needs a new sign-in.
    private func usableAccount(for repository: HostedRepository) async throws -> (provider: any HostingProvider, account: HostingAccount, credential: HostingCredential)? {
        guard let provider = providers[repository.host], let account = HostingAccount.account(for: repository, among: storedAccounts()) else { return nil }
        guard let credential = try await usableCredential(of: account, with: provider) else { return nil }
        return (provider, account, credential)
    }

    /// `account`'s credential, renewed first when it is about to expire; nil without one, or while it needs a new sign-in.
    /// Throws the Keychain's error when it refuses the credential, after marking the account so the settings say why.
    private func usableCredential(of account: HostingAccount, with provider: any HostingProvider) async throws -> HostingCredential? {
        guard !expired.contains(account) else { return nil }
        let stored: HostingCredential?
        do {
            stored = try tokens.credential(for: account)
        } catch {
            if refused.insert(account).inserted { continuation.yield() }
            throw error
        }
        if refused.remove(account) != nil { continuation.yield() }
        guard let stored else { return nil }
        guard stored.needsRefresh() else { return stored }
        do {
            return try await refreshed(stored, of: account, with: provider)
        } catch HostingError.unauthorized {
            markExpired(account, on: account.service)
            return nil
        }
    }

    /// Renews `credential` and stores the new one. Callers that ask while a refresh of the account runs wait for it, since the refresh token works only once.
    private func refreshed(_ credential: HostingCredential, of account: HostingAccount, with provider: any HostingProvider) async throws -> HostingCredential {
        if let running = refreshes[account] { return try await running.value }
        // Another request may have renewed it since `credential` was read; its refresh token is then spent.
        if let current = try tokens.credential(for: account), current != credential { return current }
        let tokens = tokens
        let task = Task<HostingCredential, Error> {
            let renewed = try await provider.refresh(credential)
            try tokens.save(renewed, for: account)
            return renewed
        }
        refreshes[account] = task
        defer { refreshes[account] = nil }
        do {
            let renewed = try await task.value
            Self.logger.info("Refreshed the token of \(account.id, privacy: .private) on \(account.service.host, privacy: .public)")
            return renewed
        } catch {
            Self.logger.error("Refreshing the token of \(account.id, privacy: .private) on \(account.service.host, privacy: .public) failed: \(String(describing: error), privacy: .private)")
            throw error
        }
    }
}
