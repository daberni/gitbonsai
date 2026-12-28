import Foundation
import GitEngine
import Hosting

/// The pull requests of the branches a tab shows, loaded with one request per hosted repository among the remotes and kept until the next load.
/// A branch's pull request is the one whose head is that branch on its remote's owner: a remote branch `origin/x` on a fork owned by `me` matches `me:x`, wherever the pull request lives, so pull requests from a fork into its upstream are found through the upstream remote.
/// The repositories answer independently: one that fails keeps its last answer and stays quiet; the accounts' sign-in state tells the settings what went wrong.
@MainActor
package final class PullRequestCache {
    /// Called when a load changed what the branches show.
    var onChange: (() -> Void)?
    private let source: (any PullRequestSource)?
    /// The last answer of each repository; none without an account for its host.
    private var answers: [HostedRepository: [PullRequest]] = [:]
    private var found: [PullRequest.Head: PullRequest] = [:]
    private var loaded: (heads: Set<PullRequest.Head>, at: ContinuousClock.Instant)?
    /// The request under way or the last one; tests wait for it.
    private(set) var running: Task<Void, Never>?

    /// A load without a reason to expect news is skipped this long after the last one.
    private static let freshness: Duration = .seconds(300)
    /// Even a forced load waits this long after the last, so switching apps back and forth asks once.
    private static let minimumInterval: Duration = .seconds(20)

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
            var failed = false
            await withTaskGroup(of: (HostedRepository, Result<[PullRequest]?, any Error>).self) { group in
                for repository in repositories {
                    // `Result` instead of a `do`/`catch` that returns from both branches: Swift 6.4.4 loses the group's answers with that in optimized builds.
                    group.addTask { (repository, await Result { try await source.pullRequests(in: repository, branches: branches) }) }
                }
                for await (repository, answer) in group where !Task.isCancelled {
                    switch answer {
                    case .success(let listed):
                        answers[repository] = listed
                        replace(with: Self.pick(repositories.flatMap { answers[$0] ?? [] }, for: heads))
                    case .failure: failed = true
                    }
                }
            }
            interval.end(Task.isCancelled ? "cancelled" : failed ? "failed" : answers.isEmpty ? "noAccount" : "answered")
        }
    }

    /// Forgets every answer, such as after a sign-out, and loads at the next refresh.
    func discard() {
        running?.cancel()
        loaded = nil
        answers = [:]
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
    private nonisolated static func repositories(in remotes: [Remote]) -> [HostedRepository] {
        var seen: Set<HostedRepository> = []
        return remotes.compactMap { $0.url.flatMap(HostedRepository.init(remoteURL:)) }.filter { seen.insert($0).inserted }
    }

    private nonisolated static func heads(in snapshot: RepositorySnapshot) -> Set<PullRequest.Head> {
        Set(snapshot.refs.branches.map(\.ref).compactMap { head(of: $0, in: snapshot) } + snapshot.refs.remoteTrackingBranches.map(\.ref).compactMap { head(of: $0, in: snapshot) })
    }

    private nonisolated static func head(of ref: Ref, in snapshot: RepositorySnapshot) -> PullRequest.Head? {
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
