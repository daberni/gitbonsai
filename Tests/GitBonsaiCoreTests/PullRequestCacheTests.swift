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
    private final class Source: PullRequestSource, @unchecked Sendable {
        let answers: [String: [PullRequest]]
        var asked: [(repository: String, branches: [String])] = []
        init(_ answers: [String: [PullRequest]]) { self.answers = answers }
        func pullRequests(in repository: HostedRepository, branches: [String]) async throws -> [PullRequest]? {
            asked.append((repository.description, branches))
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
        XCTAssertEqual(source.asked.map(\.repository), ["me/app", "acme/app"])
    }

    func testOpenPullRequestBeforeNewerClosedOne() {
        let head = PullRequest.Head(owner: "acme", branch: "wip")
        let picked = PullRequestCache.pick([pullRequest(3, .closed, head: "acme", "wip", updated: 200), pullRequest(17, .checksPending, head: "acme", "wip", updated: 100), pullRequest(9, .open, head: "other", "wip", updated: 300)], for: [head])
        XCTAssertEqual(picked.mapValues(\.number), [head: 17])
    }
}
