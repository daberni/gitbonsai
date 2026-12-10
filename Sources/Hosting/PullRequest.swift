import Foundation

/// A pull request as the history and the detail panel show it.
public struct PullRequest: Hashable, Sendable {
    public let number: Int
    public let title: String
    public let url: URL
    public let state: State
    /// The branch it merges from and the account that owns the repository the branch lives in.
    public let head: Head
    public let updatedAt: Date?

    public init(number: Int, title: String, url: URL, state: State, head: Head, updatedAt: Date? = nil) {
        self.number = number
        self.title = title
        self.url = url
        self.state = state
        self.head = head
        self.updatedAt = updatedAt
    }

    /// What one look at the pull request tells: whether it is still open, and if so what holds it up first.
    public enum State: Hashable, Sendable, CaseIterable {
        case draft
        case conflicts
        case checksFailed
        case checksPending
        case open
        case merged
        case closed

        public var isOpen: Bool { self != .merged && self != .closed }
    }

    /// A branch on a repository owner's side of a hosting service: `owner:branch` in GitHub's words.
    public struct Head: Hashable, Sendable, CustomStringConvertible {
        public let owner: String
        public let branch: String

        public init(owner: String, branch: String) {
            self.owner = owner.lowercased()
            self.branch = branch
        }

        public var description: String { "\(owner):\(branch)" }
    }
}

/// Loads the pull requests of a repository. The app's implementation is `HostingAccounts`; tests answer from fixtures.
public protocol PullRequestSource: Sendable {
    /// The pull requests whose head branch is named one of `branches`, from any owner; nil when no account can ask the repository's host.
    func pullRequests(in repository: HostedRepository, branches: [String]) async throws -> [PullRequest]?
}
