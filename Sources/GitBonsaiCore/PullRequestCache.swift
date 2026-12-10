import Foundation
import GitEngine
import Hosting

/// The pull requests of the branches a tab shows, loaded with one request per hosted repository among the remotes and kept until the next load.
/// A branch's pull request is the one whose head is that branch on its remote's owner: a remote branch `origin/x` on a fork owned by `me` matches `me:x`, wherever the pull request lives, so pull requests from a fork into its upstream are found through the upstream remote.
/// Failures keep the last answer and stay quiet; the accounts' sign-in state tells the settings what went wrong.
@MainActor
package final class PullRequestCache {
    /// Called when a load changed what the branches show.
    var onChange: (() -> Void)?
    private let source: (any PullRequestSource)?
    private var found: [PullRequest.Head: PullRequest] = [:]
    private var loaded: (heads: Set<PullRequest.Head>, at: ContinuousClock.Instant)?
    private var running: Task<Void, Never>?

    /// A load without a reason to expect news is skipped this long after the last one.
    static let freshness: Duration = .seconds(300)
    /// Even a forced load waits this long after the last, so switching apps back and forth asks once.
    static let minimumInterval: Duration = .seconds(20)

    init(source: (any PullRequestSource)?) {
        self.source = source
    }

    /// Loads again when the branches changed, the last answer is older than `freshness`, or `force` asks for news after a fetch, an app activation or a sign-in.
    func refresh(_ snapshot: RepositorySnapshot, force: Bool) {
        guard let source else { return }
        let heads = Self.heads(in: snapshot)
        if let loaded {
            let age = loaded.at.duration(to: .now)
            let due = age >= Self.freshness || (force && age >= Self.minimumInterval) || !heads.isSubset(of: loaded.heads)
            guard due else { return }
        }
        let repositories = Self.repositories(in: snapshot.remotes)
        guard !heads.isEmpty, !repositories.isEmpty else {
            loaded = (heads, .now)
            replace(with: [:])
            return
        }
        running?.cancel()
        loaded = (heads, .now)
        let branches = Array(Set(heads.map(\.branch))).sorted()
        running = Task {
            let interval = Signposts.begin("pullRequests.load", repositories.map(\.description).joined(separator: " "))
            var pullRequests: [PullRequest] = []
            var outcome = Outcome.noAccount
            for repository in repositories {
                do {
                    guard let listed = try await source.pullRequests(in: repository, branches: branches) else { continue }
                    pullRequests += listed
                    if outcome != .failed { outcome = .answered }
                } catch {
                    outcome = .failed
                }
            }
            guard !Task.isCancelled else {
                interval.end("cancelled")
                return
            }
            interval.end(outcome.rawValue)
            switch outcome {
            case .answered: replace(with: Self.pick(pullRequests, for: heads))
            // Without an account nothing shows; after a failure the last answer stays.
            case .noAccount: replace(with: [:])
            case .failed: loaded = nil
            }
        }
    }

    private enum Outcome: String {
        case answered, noAccount, failed
    }

    /// Forgets every answer, such as after a sign-out, and loads at the next refresh.
    func discard() {
        running?.cancel()
        loaded = nil
        replace(with: [:])
    }

    private func replace(with pullRequests: [PullRequest.Head: PullRequest]) {
        guard pullRequests != found else { return }
        found = pullRequests
        onChange?()
    }

    /// The pull request whose head is `ref`: a remote-tracking branch itself, or the upstream of a local branch.
    package func pullRequest(for ref: Ref, in snapshot: RepositorySnapshot) -> PullRequest? {
        Self.head(of: ref, in: snapshot).flatMap { found[$0] }
    }

    // MARK: Matching

    /// The GitHub repositories among the remotes, each once, in the remotes' order.
    nonisolated static func repositories(in remotes: [Remote]) -> [HostedRepository] {
        var seen: Set<HostedRepository> = []
        return remotes.compactMap { $0.url.flatMap(HostedRepository.init(remoteURL:)) }.filter { seen.insert($0).inserted }
    }

    nonisolated static func heads(in snapshot: RepositorySnapshot) -> Set<PullRequest.Head> {
        Set(snapshot.refs.branches.map(\.ref).compactMap { head(of: $0, in: snapshot) } + snapshot.refs.remoteTrackingBranches.map(\.ref).compactMap { head(of: $0, in: snapshot) })
    }

    nonisolated static func head(of ref: Ref, in snapshot: RepositorySnapshot) -> PullRequest.Head? {
        let remote: Remote
        let branch: String
        if let tracking = snapshot.refs.remoteTrackingBranch(ref) {
            guard tracking.symref == nil else { return nil }
            remote = tracking.remote
            branch = tracking.branchOnRemote.shortName
        } else if let upstream = snapshot.refs.branch(ref)?.upstream {
            remote = upstream.remote
            branch = upstream.branch.shortName
        } else {
            return nil
        }
        guard let url = snapshot.remotes.first(where: { $0 == remote })?.url ?? remote.url, let repository = HostedRepository(remoteURL: url) else { return nil }
        return PullRequest.Head(owner: repository.owner, branch: branch)
    }

    /// One pull request per head: an open one before merged and closed ones, the latest updated among equals.
    nonisolated static func pick(_ pullRequests: [PullRequest], for heads: Set<PullRequest.Head>) -> [PullRequest.Head: PullRequest] {
        var picked: [PullRequest.Head: PullRequest] = [:]
        for pullRequest in pullRequests where heads.contains(pullRequest.head) {
            guard let current = picked[pullRequest.head] else {
                picked[pullRequest.head] = pullRequest
                continue
            }
            if (pullRequest.state.isOpen ? 1 : 0, pullRequest.updatedAt ?? .distantPast) > (current.state.isOpen ? 1 : 0, current.updatedAt ?? .distantPast) {
                picked[pullRequest.head] = pullRequest
            }
        }
        return picked
    }
}
