import Foundation

/// A signed-in account on a hosting service. The token belongs to it but lives only in the Keychain (`TokenStore`).
public struct HostingAccount: Hashable, Sendable, Codable, Identifiable, CustomStringConvertible {
    public let service: HostingService
    public let login: String

    public init(service: HostingService, login: String) {
        self.service = service
        self.login = login
    }

    public var id: String { "\(service.host)/\(login)" }
    public var description: String { id }

    /// The account a repository's requests use among the signed-in ones, kept in sign-in order: the one named like the repository's owner, otherwise the first signed in on that host.
    /// An organisation's repository has no account of its name, so it goes to the first; signing in with the right account first is how a user chooses.
    public static func account(for repository: HostedRepository, among accounts: [HostingAccount]) -> HostingAccount? {
        let onHost = accounts.filter { $0.service == repository.host }
        return onHost.first { $0.login.caseInsensitiveCompare(repository.owner) == .orderedSame } ?? onHost.first
    }
}
