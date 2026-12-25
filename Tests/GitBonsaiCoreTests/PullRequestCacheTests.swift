import Foundation
import GitBonsaiTestSupport
import GitEngine
import Hosting
import System
import XCTest
@testable import GitBonsaiCore

/// Which branch gets which pull request: by the branch on its remote's owner, across forks, an open one before older closed ones.
@MainActor
final class PullRequestCacheTests: XCTestCase {
    /// Answers per repository and records what was asked.
    @MainActor
    private final class Source: PullRequestSource {
        var answers: [String: [PullRequest]]
        var unreachable: Set<String> = []
        var asked: [(repository: String, branches: [String])] = []
        init(_ answers: [String: [PullRequest]]) { self.answers = answers }
        func pullRequests(in repository: HostedRepository, branches: [String]) async throws -> [PullRequest]? {
            asked.append((repository.description, branches))
            if unreachable.contains(repository.description) { throw URLError(.cannotConnectToHost) }
            return answers[repository.description] ?? []
        }
    }

    private func pullRequest(_ number: Int, _ state: PullRequest.State, head owner: String, _ branch: String, updated: TimeInterval = 0) -> PullRequest {
        PullRequest(number: number, title: "PR \(number)", url: URL(string: "https://github.com/acme/app/pull/\(number)")!, state: state, head: PullRequest.Head(owner: owner, branch: branch), updatedAt: Date(timeIntervalSince1970: updated))
    }

    /// A fork as `origin`, the project as `upstream`: the local branch tracks the fork, its pull request lives in the project.
    func testPullRequestFromForkFoundThroughUpstream() async throws {
        let repo = try FixtureRepo()
        _ = try repo.commit("Plant the seed")
        _ = try repo.git(["checkout", "-q", "-b", "feature"])
        _ = try repo.commit("Grow")
        _ = try repo.git(["remote", "add", "origin", "git@github.com:me/app.git"])
        _ = try repo.git(["remote", "add", "upstream", "https://github.com/acme/app.git"])
        _ = try repo.git(["update-ref", "refs/remotes/origin/feature", "feature"])
        _ = try repo.git(["update-ref", "refs/remotes/upstream/feature", "main"])
        _ = try repo.git(["branch", "-q", "--set-upstream-to=origin/feature", "feature"])
        let source = Source(["acme/app": [pullRequest(7, .open, head: "me", "feature"), pullRequest(3, .merged, head: "acme", "feature")]])
        let loader = RepositoryLoader(worktree: try await Worktree.open(containing: FilePath(repo.path)), historyOrder: .date, pullRequests: source)
        loader.load()
        try await waitUntil { !loader.isLoading }
        loader.refreshPullRequests(force: false)
        try await waitUntil { loader.state.pullRequest(for: .localBranch("feature")) != nil }
        XCTAssertEqual(loader.state.pullRequest(for: .localBranch("feature"))?.number, 7)
        XCTAssertEqual(loader.state.pullRequest(for: .remoteBranch("feature", on: Remote("origin")))?.number, 7)
        // `acme:feature` is a different head than `me:feature`.
        XCTAssertEqual(loader.state.pullRequest(for: .remoteBranch("feature", on: Remote("upstream")))?.number, 3)
        XCTAssertNil(loader.state.pullRequest(for: .localBranch("main")))
        XCTAssertEqual(source.asked.map(\.repository).sorted(), ["acme/app", "me/app"])
    }

    /// `origin` and `upstream` with a remote branch `feature` each; the cache is asked with what the loader read.
    private func forkAndProject() async throws -> (repo: FixtureRepo, loader: RepositoryLoader) {
        let repo = try FixtureRepo()
        _ = try repo.commit("Plant the seed")
        _ = try repo.git(["remote", "add", "origin", "git@github.com:me/app.git"])
        _ = try repo.git(["remote", "add", "upstream", "https://github.com/acme/app.git"])
        _ = try repo.git(["update-ref", "refs/remotes/origin/feature", "main"])
        _ = try repo.git(["update-ref", "refs/remotes/upstream/feature", "main"])
        let loader = RepositoryLoader(worktree: try await Worktree.open(containing: FilePath(repo.path)), historyOrder: .date)
        loader.load()
        try await waitUntil { !loader.isLoading }
        return (repo, loader)
    }

    func testUnreachableRepositoryKeepsItsMarksAndLeavesTheOthersAlone() async throws {
        let (repo, loader) = try await forkAndProject()
        defer { loader.close(); repo.remove() }
        let mine = Ref.remoteBranch("feature", on: "origin"), theirs = Ref.remoteBranch("feature", on: "upstream")
        let source = Source(["me/app": [pullRequest(1, .open, head: "me", "feature")], "acme/app": [pullRequest(2, .open, head: "acme", "feature")]])
        let cache = PullRequestCache(source: source)
        cache.refresh(loader.state.snapshot, force: false)
        try await waitUntil { cache.pullRequest(for: mine, in: loader.state.snapshot) != nil && cache.pullRequest(for: theirs, in: loader.state.snapshot) != nil }

        source.answers = ["me/app": [pullRequest(1, .merged, head: "me", "feature")]]
        source.unreachable = ["acme/app"]
        // A new branch is asked for at once.
        _ = try repo.git(["update-ref", "refs/remotes/origin/new", "main"])
        await loader.refresh()
        cache.refresh(loader.state.snapshot, force: false)
        try await waitUntil { cache.pullRequest(for: mine, in: loader.state.snapshot)?.state == .merged }
        XCTAssertEqual(cache.pullRequest(for: theirs, in: loader.state.snapshot)?.number, 2)
    }

    func testFailureKeepsTheMinimumIntervalBetweenRequests() async throws {
        let (repo, loader) = try await forkAndProject()
        defer { loader.close(); repo.remove() }
        let source = Source([:])
        source.unreachable = ["me/app", "acme/app"]
        let cache = PullRequestCache(source: source)
        cache.refresh(loader.state.snapshot, force: true)
        await cache.running?.value
        XCTAssertEqual(source.asked.count, 2)
        cache.refresh(loader.state.snapshot, force: true)
        await cache.running?.value
        XCTAssertEqual(source.asked.count, 2)
    }

    func testOpenPullRequestBeforeNewerClosedOne() {
        let head = PullRequest.Head(owner: "acme", branch: "wip")
        let picked = PullRequestCache.pick([pullRequest(3, .closed, head: "acme", "wip", updated: 200), pullRequest(17, .checksPending, head: "acme", "wip", updated: 100), pullRequest(9, .open, head: "other", "wip", updated: 300)], for: [head])
        XCTAssertEqual(picked.mapValues(\.number), [head: 17])
    }
}
