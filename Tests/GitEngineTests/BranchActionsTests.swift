import GitBonsaiTestSupport
import Foundation
import XCTest
@testable import GitEngine

final class BranchActionsTests: XCTestCase {
    private var fixture: FixtureRepo!

    override func setUpWithError() throws {
        fixture = try FixtureRepo()
        try fixture.commit("one")
    }

    override func tearDown() {
        fixture.remove()
    }

    private func branchExists(_ name: String) -> Bool {
        (try? fixture.git("rev-parse", "--verify", "-q", "refs/heads/\(name)")) != nil
    }

    /// A bare repository as `origin`, with main pushed and tracked.
    private func addOrigin() throws -> FixtureRepo {
        let remote = try FixtureRepo(name: "remote")
        try remote.git("init", "-q", "--bare", "origin.git")
        try fixture.git("remote", "add", "origin", remote.url.appendingPathComponent("origin.git").path)
        try fixture.git("push", "-q", "-u", "origin", "main")
        return remote
    }

    func testDeleteMergedBranch() async throws {
        try fixture.git("branch", "done")

        try await fixture.worktree.repository.deleteBranch(.localBranch("done"), force: false)

        XCTAssertFalse(branchExists("done"))
    }

    func testDeleteUnmergedBranchNeedsForce() async throws {
        try fixture.git("switch", "-q", "-c", "work")
        try fixture.commit("unmerged")
        try fixture.git("switch", "-q", "main")

        do {
            try await fixture.worktree.repository.deleteBranch(.localBranch("work"), force: false)
            XCTFail("an unmerged branch was deleted without force")
        } catch let error as GitError {
            XCTAssertEqual(error.kind, .unmergedBranch, error.stderr)
        }
        XCTAssertTrue(branchExists("work"))

        try await fixture.worktree.repository.deleteBranch(.localBranch("work"), force: true)
        XCTAssertFalse(branchExists("work"))
    }

    /// Merged means another head holds the commits, wherever the worktree git runs in stands; a tag alone does not count.
    func testABranchOtherHeadsReachIsMergedAndOneOnlyATagReachesIsNot() async throws {
        try fixture.git("switch", "-q", "-c", "topic")
        try fixture.commit("on topic")
        try fixture.git("branch", "keeper")
        try fixture.git("tag", "marker")
        try fixture.git("switch", "-q", "main")
        let repository = fixture.worktree.repository

        try await repository.deleteBranch(.localBranch("topic"), force: false)
        XCTAssertFalse(branchExists("topic"), "keeper holds its commit")

        try fixture.git("branch", "-q", "-D", "keeper")
        try fixture.git("branch", "tagged", "marker")
        do {
            try await repository.deleteBranch(.localBranch("tagged"), force: false)
            XCTFail("a branch only a tag reaches was deleted without force")
        } catch let error as GitError {
            XCTAssertEqual(error.kind, .unmergedBranch, error.stderr)
        }
    }

    /// Commits a remote branch holds are not lost, whichever branch it is; what was added since the push is.
    func testABranchARemoteBranchReachesIsMergedUntilItHasCommitsOfItsOwn() async throws {
        let remote = try addOrigin()
        defer { remote.remove() }
        try fixture.git("switch", "-q", "-c", "pushed")
        try fixture.commit("on the remote")
        try fixture.git("push", "-q", "origin", "pushed:review")
        try fixture.git("branch", "ahead")
        try fixture.git("switch", "-q", "ahead")
        try fixture.commit("only here")
        try fixture.git("switch", "-q", "main")
        let repository = fixture.worktree.repository

        let lost = try await repository.commitsOnlyIn(.localBranch("ahead"))
        XCTAssertEqual(lost, 1, "the pushed commit does not count")
        try await repository.deleteBranch(.localBranch("ahead"), force: true)

        try await repository.deleteBranch(.localBranch("pushed"), force: false)
        XCTAssertFalse(branchExists("pushed"), "origin/review holds its commit")
    }

    func testBranchCheckedOutInWorktreeIsNotDeletedEvenWithForce() async throws {
        try fixture.git("worktree", "add", "-q", "-b", "elsewhere", fixture.url.appendingPathComponent("wt").path)

        do {
            try await fixture.worktree.repository.deleteBranch(.localBranch("elsewhere"), force: true)
            XCTFail("a branch checked out in a worktree was deleted")
        } catch let error as GitError {
            XCTAssertNotEqual(error.kind, .unmergedBranch)
        }
        XCTAssertTrue(branchExists("elsewhere"))
    }

    func testRenameBranchKeepsUpstreamAndWorktree() async throws {
        let remote = try addOrigin()
        defer { remote.remove() }
        let worktree = fixture.url.appendingPathComponent("wt").path
        try fixture.git("worktree", "add", "-q", "-b", "old", worktree)
        try fixture.git("branch", "--set-upstream-to=origin/main", "old")

        try await fixture.worktree.repository.renameBranch(.localBranch("old"), to: .localBranch("new"))

        XCTAssertFalse(branchExists("old"))
        XCTAssertEqual(try fixture.git("rev-parse", "--abbrev-ref", "new@{upstream}"), "origin/main")
        let worktrees = try await fixture.worktree.repository.worktrees()
        XCTAssertTrue(worktrees.contains { $0.branchName == "new" })
    }

    func testRenameOntoExistingBranchFails() async throws {
        try fixture.git("branch", "a")
        try fixture.git("branch", "b")

        do {
            try await fixture.worktree.repository.renameBranch(.localBranch("a"), to: .localBranch("b"))
            XCTFail("renamed onto an existing branch")
        } catch let error as GitError {
            XCTAssertTrue(error.stderr.contains("already exists"), error.stderr)
        }
        XCTAssertTrue(branchExists("a"))
    }

    func testSetAndRemoveUpstream() async throws {
        let remote = try addOrigin()
        defer { remote.remove() }
        try fixture.git("branch", "topic")

        try await fixture.worktree.repository.setUpstream(of: .localBranch("topic"), to: .remoteBranch("main", on: "origin"))
        XCTAssertEqual(try fixture.git("rev-parse", "--abbrev-ref", "topic@{upstream}"), "origin/main")

        try await fixture.worktree.repository.setUpstream(of: .localBranch("topic"), to: nil)
        XCTAssertThrowsError(try fixture.git("rev-parse", "--abbrev-ref", "topic@{upstream}"))
    }

    func testSetUpstreamToMissingRemoteBranchFails() async throws {
        let remote = try addOrigin()
        defer { remote.remove() }

        do {
            try await fixture.worktree.repository.setUpstream(of: .localBranch("main"), to: .remoteBranch("missing", on: "origin"))
            XCTFail("set a missing upstream")
        } catch is GitError {}
        XCTAssertEqual(try fixture.git("rev-parse", "--abbrev-ref", "main@{upstream}"), "origin/main")
    }

    func testMergeFastForwards() async throws {
        try fixture.git("switch", "-q", "-c", "feature")
        let tip = try fixture.commit("feature work", file: "feature.txt")
        try fixture.git("switch", "-q", "main")

        try await fixture.worktree.merge("feature")

        XCTAssertEqual(try fixture.objectName("HEAD"), tip)
    }

    func testMergeConflictStopsAndIsReported() async throws {
        try fixture.git("switch", "-q", "-c", "feature")
        try fixture.commit("theirs", contents: "theirs\n")
        try fixture.git("switch", "-q", "main")
        try fixture.commit("ours", contents: "ours\n")

        do {
            try await fixture.worktree.merge("feature")
            XCTFail("a conflicting merge succeeded")
        } catch let error as GitError {
            XCTAssertTrue(error.stoppedOnConflict, error.stderr)
            XCTAssertTrue(error.stderr.contains("file.txt"), error.stderr)
        }
        XCTAssertNoThrow(try fixture.git("rev-parse", "--verify", "MERGE_HEAD"))
    }

    func testMergeOfUnknownRefIsNoConflict() async throws {
        do {
            try await fixture.worktree.merge("nothing")
            XCTFail("merged an unknown ref")
        } catch let error as GitError {
            XCTAssertFalse(error.stoppedOnConflict, error.stderr)
        }
    }

    func testDeleteRemoteBranch() async throws {
        let remote = try addOrigin()
        defer { remote.remove() }
        try fixture.git("push", "-q", "origin", "main:refs/heads/gone")

        try await fixture.worktree.repository.push(.delete(.localBranch("gone"), remote: "origin"))

        XCTAssertThrowsError(try remote.git("-C", "origin.git", "rev-parse", "--verify", "-q", "refs/heads/gone"))
        XCTAssertThrowsError(try fixture.git("rev-parse", "--verify", "-q", "refs/remotes/origin/gone"))
    }

    func testDeleteRemoteBranchLeavesATagOfTheSameNameAlone() async throws {
        let remote = try addOrigin()
        defer { remote.remove() }
        try fixture.git("push", "-q", "origin", "main:refs/heads/release", "main:refs/tags/release")

        try await fixture.worktree.repository.push(.delete(.localBranch("release"), remote: "origin"))

        XCTAssertThrowsError(try remote.git("-C", "origin.git", "rev-parse", "--verify", "-q", "refs/heads/release"))
        XCTAssertNoThrow(try remote.git("-C", "origin.git", "rev-parse", "--verify", "-q", "refs/tags/release"))
    }

    /// A remote branch someone else deleted still shows from its stale remote-tracking ref; deleting it succeeds (the remote only warns) and the stale ref goes.
    func testDeletingABranchAlreadyGoneOnTheRemoteRemovesTheStaleRef() async throws {
        let remote = try addOrigin()
        defer { remote.remove() }
        try fixture.git("update-ref", "refs/remotes/origin/missing", "HEAD")

        try await fixture.worktree.repository.push(.delete(.localBranch("missing"), remote: "origin"))

        XCTAssertThrowsError(try fixture.git("rev-parse", "--verify", "-q", "refs/remotes/origin/missing"))
    }

    /// The branch rule applies to a tag: its commits count once no local branch reaches them.
    func testCommitsOnlyInATagCountsWhatNoBranchReaches() async throws {
        let base = try fixture.commit("base")
        try fixture.git("tag", "merged", base)
        try fixture.git("switch", "-q", "--detach")
        let lost = try fixture.commit("lost")
        try fixture.git("tag", "lost", lost)
        try fixture.git("switch", "-q", "-")
        let repository = fixture.worktree.repository
        let merged = try await repository.commitsOnlyIn(.tag("merged"))
        let unmerged = try await repository.commitsOnlyIn(.tag("lost"))
        XCTAssertEqual(merged, 0)
        XCTAssertEqual(unmerged, 1)
    }
}
