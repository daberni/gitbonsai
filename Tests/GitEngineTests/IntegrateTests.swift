import XCTest
@testable import GitEngine

/// Bringing a checked-out branch up to the remote branch picked in the history: fast-forward, a join in the pull mode, or an aborted attempt that leaves everything as it was.
final class IntegrateTests: XCTestCase {
    private var fixture: FixtureRepo!
    private var worktree: String?

    /// `topic` and `origin/topic` start at `base`; `main` stays checked out in the main worktree.
    override func setUpWithError() throws {
        fixture = try FixtureRepo()
        try fixture.commit("base", file: "shared.txt", contents: "base\n")
        try fixture.git("branch", "topic")
        try fixture.git("update-ref", "refs/remotes/origin/topic", "topic")
    }

    override func tearDown() {
        if let worktree { try? FileManager.default.removeItem(atPath: worktree) }
        fixture?.remove()
    }

    /// Adds a commit only `origin/topic` has.
    @discardableResult
    private func advanceRemote(file: String, contents: String) throws -> ObjectName {
        try fixture.git("switch", "-q", "--detach", "origin/topic")
        let tip = try fixture.commit("remote work", file: file, contents: contents)
        try fixture.git("update-ref", "refs/remotes/origin/topic", tip)
        try fixture.git("switch", "-q", "main")
        return tip
    }

    /// Adds a commit only `topic` has, checking it out in a linked worktree that keeps it.
    private func topicInWorktree(file: String, contents: String) throws -> (FixtureRepo, ObjectName) {
        let path = fixture.path + "-topic"
        worktree = path
        try fixture.git("worktree", "add", "-q", path, "topic")
        let linked = FixtureRepo(existing: URL(fileURLWithPath: path))
        let tip = try linked.commit("local work", file: file, contents: contents)
        return (linked, tip)
    }

    func testBehindBranchFastForwards() async throws {
        let remoteTip = try advanceRemote(file: "remote.txt", contents: "remote\n")
        let (linked, _) = try topicInWorktree(file: "dropped.txt", contents: "dropped\n")
        try linked.git("reset", "-q", "--hard", "HEAD~1")
        try linked.write("dirty.txt", "carried\n")

        let result = try await Worktree(opening: linked.path).integrate(Ref.remoteBranch("topic", on: "origin").revision, mode: .fastForwardOnly)

        guard case .fastForwarded = result.outcome else { return XCTFail("\(result.outcome)") }
        XCTAssertEqual(try linked.objectName("HEAD"), remoteTip)
        XCTAssertEqual(try String(contentsOfFile: linked.path + "/dirty.txt", encoding: .utf8), "carried\n")
    }

    func testDivergedBranchIsRebasedInRebaseMode() async throws {
        let remoteTip = try advanceRemote(file: "remote.txt", contents: "remote\n")
        let (linked, _) = try topicInWorktree(file: "local.txt", contents: "local\n")

        let result = try await Worktree(opening: linked.path).integrate(Ref.remoteBranch("topic", on: "origin").revision, mode: .rebase)

        XCTAssertEqual(result.outcome, .integrated(.rebase))
        XCTAssertEqual(try linked.objectName("HEAD~1"), remoteTip)
        XCTAssertEqual(try linked.git("rev-parse", "--abbrev-ref", "HEAD"), "topic")
    }

    func testDivergedBranchIsMergedInMergeMode() async throws {
        let remoteTip = try advanceRemote(file: "remote.txt", contents: "remote\n")
        let (linked, localTip) = try topicInWorktree(file: "local.txt", contents: "local\n")

        let result = try await Worktree(opening: linked.path).integrate(Ref.remoteBranch("topic", on: "origin").revision, mode: .merge)

        XCTAssertEqual(result.outcome, .integrated(.merge))
        XCTAssertEqual(try linked.objectName("HEAD^1"), localTip)
        XCTAssertEqual(try linked.objectName("HEAD^2"), remoteTip)
    }

    func testDivergedBranchStaysInFastForwardOnlyMode() async throws {
        try advanceRemote(file: "remote.txt", contents: "remote\n")
        let (linked, localTip) = try topicInWorktree(file: "local.txt", contents: "local\n")

        let result = try await Worktree(opening: linked.path).integrate(Ref.remoteBranch("topic", on: "origin").revision, mode: .fastForwardOnly)

        guard case .diverged = result.outcome else { return XCTFail("\(result.outcome)") }
        XCTAssertEqual(try linked.objectName("HEAD"), localTip)
    }

    /// The remote branch was rebased onto a moved base with one commit amended. As with `git pull --rebase`, only the commit made locally after the old remote tip is replayed; the old copies are dropped instead of conflicting with the rewritten ones.
    func testRewrittenRemoteBranchReplaysOnlyOwnCommits() async throws {
        let (linked, _) = try topicInWorktree(file: "one.txt", contents: "1\n")
        try linked.commit("two", file: "two.txt", contents: "2\n")
        try fixture.git("update-ref", "refs/remotes/origin/topic", "topic")
        try linked.commit("own", file: "own.txt", contents: "own\n")
        try fixture.git("switch", "-q", "--detach", "main")
        try fixture.commit("moved base", file: "base.txt", contents: "moved\n")
        try fixture.commit("one", file: "one.txt", contents: "1\n")
        let rewritten = try fixture.commit("two amended", file: "two.txt", contents: "2 amended\n")
        try fixture.git("update-ref", "refs/remotes/origin/topic", rewritten)
        try fixture.git("switch", "-q", "main")

        let result = try await Worktree(opening: linked.path).integrate(Ref.remoteBranch("topic", on: "origin").revision, mode: .rebase)

        XCTAssertEqual(result.outcome, .integrated(.rebase))
        XCTAssertEqual(try linked.objectName("HEAD~1"), rewritten)
        XCTAssertEqual(try linked.git("log", "-1", "--format=%s"), "own")
    }

    /// A join that conflicts stays stopped for the conflict view, as a pull's does, and says so.
    func testConflictingRebaseStaysForResolving() async throws {
        try advanceRemote(file: "shared.txt", contents: "remote\n")
        let (linked, _) = try topicInWorktree(file: "shared.txt", contents: "local\n")
        let worktree = Worktree(opening: linked.path)

        do {
            _ = try await worktree.integrate(Ref.remoteBranch("topic", on: "origin").revision, mode: .rebase)
            XCTFail("the rebase should stop")
        } catch let error as GitError {
            XCTAssertTrue(error.stoppedOnConflict)
        }
        let operation = await worktree.operationInProgress()
        XCTAssertEqual(operation?.kind, .rebase)
    }

    func testConflictingMergeStaysForResolving() async throws {
        try advanceRemote(file: "shared.txt", contents: "remote\n")
        let (linked, _) = try topicInWorktree(file: "shared.txt", contents: "local\n")
        let worktree = Worktree(opening: linked.path)

        do {
            _ = try await worktree.integrate(Ref.remoteBranch("topic", on: "origin").revision, mode: .merge)
            XCTFail("the merge should stop")
        } catch let error as GitError {
            XCTAssertTrue(error.stoppedOnConflict)
        }
        let operation = await worktree.operationInProgress()
        XCTAssertEqual(operation?.kind, .merge)
    }

    func testPreviewCountsOwnCommitsAndNewRemoteCommits() async throws {
        try advanceRemote(file: "remote.txt", contents: "remote\n")
        let (linked, _) = try topicInWorktree(file: "local.txt", contents: "local\n")

        let preview = try await Worktree(opening: linked.path).updatePreview(to: .remoteBranch("topic", on: "origin"))

        XCTAssertEqual(preview, .newer(ownCommits: 1))
    }

    /// An older state of the branch on the remote: nothing to join, the local commits can only be kept or dropped.
    func testPreviewOfOlderRemoteState() async throws {
        let (linked, _) = try topicInWorktree(file: "local.txt", contents: "local\n")
        try linked.commit("more", file: "more.txt", contents: "more\n")

        let preview = try await Worktree(opening: linked.path).updatePreview(to: .remoteBranch("topic", on: "origin"))

        XCTAssertEqual(preview, .older)
    }

    /// Commits that are only old copies of a rewritten remote branch are not the branch's own, so no question is needed.
    func testPreviewIgnoresCopiesOfRewrittenRemoteCommits() async throws {
        let (linked, _) = try topicInWorktree(file: "one.txt", contents: "1\n")
        try fixture.git("update-ref", "refs/remotes/origin/topic", "topic")
        try fixture.git("switch", "-q", "--detach", "main")
        try fixture.commit("moved base", file: "base.txt", contents: "moved\n")
        let rewritten = try fixture.commit("one amended", file: "one.txt", contents: "1 amended\n")
        try fixture.git("update-ref", "refs/remotes/origin/topic", rewritten)
        try fixture.git("switch", "-q", "main")

        let preview = try await Worktree(opening: linked.path).updatePreview(to: .remoteBranch("topic", on: "origin"))

        XCTAssertEqual(preview, .newer(ownCommits: 0))
    }

    /// The reset drops the own commits and keeps an uncommitted change to a file it does not touch.
    func testResetToRemoteDropsOwnCommitsAndKeepsChanges() async throws {
        let remoteTip = try advanceRemote(file: "remote.txt", contents: "remote\n")
        let (linked, _) = try topicInWorktree(file: "local.txt", contents: "local\n")
        try linked.write("shared.txt", "edited\n")

        try await Worktree(opening: linked.path).reset(to: Ref.remoteBranch("topic", on: "origin").revision, mode: .keep)

        XCTAssertEqual(try linked.objectName("HEAD"), remoteTip)
        XCTAssertEqual(try String(contentsOfFile: linked.path + "/shared.txt", encoding: .utf8), "edited\n")
    }

    /// The remote branch was force-pushed back to an older commit, and the local branch only had what the remote had: in rebase mode it follows the remote back, as `git pull --rebase` does; merge mode leaves it.
    func testRewoundRemoteBranchIsFollowedInRebaseMode() async throws {
        let (linked, _) = try topicInWorktree(file: "one.txt", contents: "1\n")
        let older = try linked.objectName("HEAD")
        try linked.commit("two", file: "two.txt", contents: "2\n")
        try fixture.git("update-ref", "refs/remotes/origin/topic", "topic")
        try fixture.git("update-ref", "refs/remotes/origin/topic", older)
        let worktree = Worktree(opening: linked.path)

        // Following it drops a commit, so the app asks first.
        let preview = try await worktree.updatePreview(to: .remoteBranch("topic", on: "origin"))
        XCTAssertEqual(preview, .older)

        let merged = try await worktree.integrate(Ref.remoteBranch("topic", on: "origin").revision, mode: .merge)
        guard case .upToDate = merged.outcome else { return XCTFail("\(merged.outcome)") }

        let rebased = try await worktree.integrate(Ref.remoteBranch("topic", on: "origin").revision, mode: .rebase)
        XCTAssertEqual(rebased.outcome, .integrated(.rebase))
        XCTAssertEqual(try linked.objectName("HEAD"), older)
    }

    /// The history row of `origin/topic` offers `topic`, which is checked out in the linked worktree, as diverged; the app goes there instead of resetting it.
    func testRowOfDivergedRemoteOffersTheLocalBranch() async throws {
        let remoteTip = try advanceRemote(file: "remote.txt", contents: "remote\n")
        _ = try topicInWorktree(file: "local.txt", contents: "local\n")
        try fixture.git("remote", "add", "origin", fixture.path)
        try fixture.git("config", "branch.topic.remote", "origin")
        try fixture.git("config", "branch.topic.merge", "refs/heads/topic")

        let opened = Worktree(opening: fixture.path)

        let choices = BranchCheckout.choices(at: remoteTip, refs: try await opened.repository.refListing(), checkedOut: try await opened.status().branch.branch)

        XCTAssertEqual(choices, [BranchCheckout(branch: .localBranch("topic"), kind: .diverged(from: .remoteBranch("topic", on: "origin"), localCommits: 1))])
    }
}
