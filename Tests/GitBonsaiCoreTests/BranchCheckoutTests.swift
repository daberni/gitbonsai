import GitBonsaiTestSupport
import GitEngine
import System
import XCTest
@testable import GitBonsaiCore

/// What a history row offers to check out when remote branches have local counterparts elsewhere in the history.
final class BranchCheckoutTests: XCTestCase {
    private var tracking: TrackingFixture!
    private var fixture: FixtureRepo { tracking.repo }
    private var base: ObjectName { tracking.base }

    override func setUpWithError() throws {
        tracking = try TrackingFixture()
    }

    override func tearDown() {
        tracking?.remove()
    }

    @discardableResult
    private func advanceRemote(_ branch: String) throws -> ObjectName { try tracking.advanceRemote(branch) }

    private func choices(at commit: ObjectName) async throws -> [BranchCheckout] {
        let worktree = try await Worktree.open(containing: FilePath(fixture.path))
        return BranchCheckout.choices(at: commit, refs: try await worktree.repository.refListing(), checkedOut: try await worktree.status().head?.branch)
    }

    func testLocalBranchEqualToItsRemoteIsOfferedOnce() async throws {
        try fixture.git("remote", "add", "fork", tracking.remote.path)
        try fixture.git("fetch", "-q", "fork")
        try fixture.git("switch", "-q", "main")
        try fixture.git("branch", "-D", "work")
        try fixture.git("switch", "-q", "--no-track", "-c", "work", "origin/feature")
        try fixture.commit("own", file: "own.txt")
        // The row of `base` carries main, origin/main, fork/main, origin/feature and fork/feature.
        let atBase = try await choices(at: base)
        XCTAssertEqual(atBase, [
            BranchCheckout(branch: .localBranch("main"), kind: .local),
            BranchCheckout(branch: .localBranch("feature"), kind: .createTracking(remote: "origin")),
        ])
    }

    func testLocalBranchBehindItsRemoteIsFastForwarded() async throws {
        let tip = try advanceRemote("main")
        let atTip = try await choices(at: tip)
        XCTAssertEqual(atTip, [BranchCheckout(branch: .localBranch("main"), kind: .fastForward(from: .remoteBranch("main", on: "origin")))])
    }

    func testDivergedLocalBranchIsCheckedOutAsItIs() async throws {
        try fixture.git("switch", "-q", "main")
        try fixture.commit("local work", file: "local.txt")
        try fixture.git("switch", "-q", "work")
        let tip = try advanceRemote("main")
        let atTip = try await choices(at: tip)
        XCTAssertEqual(atTip, [BranchCheckout(branch: .localBranch("main"), kind: .diverged(from: .remoteBranch("main", on: "origin"), localCommits: 1))])
    }

    func testTrackingBranchWithAnotherNameIsTheCounterpart() async throws {
        try fixture.git("branch", "--track", "login", "origin/feature")
        let tip = try advanceRemote("feature")
        let atTip = try await choices(at: tip)
        XCTAssertEqual(atTip, [BranchCheckout(branch: .localBranch("login"), kind: .fastForward(from: .remoteBranch("feature", on: "origin")))])
    }

    func testRemoteBranchWithoutLocalCounterpartCreatesTrackingBranch() async throws {
        let tip = try advanceRemote("feature")
        let atTip = try await choices(at: tip)
        XCTAssertEqual(atTip, [BranchCheckout(branch: .localBranch("feature"), kind: .createTracking(remote: "origin"))])
    }

    func testCurrentBranchBehindItsRemoteOffersOnlyTheFastForward() async throws {
        try fixture.git("switch", "-q", "main")
        try fixture.git("branch", "-D", "work")
        let atBase = try await choices(at: base)
        XCTAssertEqual(atBase, [BranchCheckout(branch: .localBranch("feature"), kind: .createTracking(remote: "origin"))], "the current branch at its remote has nothing to check out")
        let tip = try advanceRemote("main")
        let atTip = try await choices(at: tip)
        XCTAssertEqual(atTip, [BranchCheckout(branch: .localBranch("main"), kind: .fastForward(from: .remoteBranch("main", on: "origin")))])
    }

    /// The remote branch is an older state of the local one: its row offers the local branch with its own commits, to keep or drop them.
    func testLocalBranchAheadOfItsRemoteIsOfferedFromTheRemoteRow() async throws {
        try fixture.git("switch", "-q", "main")
        try fixture.commit("own", file: "own.txt")
        let atBase = try await choices(at: base)
        XCTAssertEqual(atBase, [BranchCheckout(branch: .localBranch("work"), kind: .local), BranchCheckout(branch: .localBranch("feature"), kind: .createTracking(remote: "origin")), BranchCheckout(branch: .localBranch("main"), kind: .ahead(from: .remoteBranch("main", on: "origin"), localCommits: 1))])
    }

    func testFastForwardSwitchesAndMovesTheBranch() async throws {
        let tip = try advanceRemote("main")
        let worktree = try await Worktree.open(containing: FilePath(fixture.path))
        _ = try await worktree.repository.fastForward(.localBranch("main"), to: Ref.remoteBranch("main", on: "origin").revision)
        try await worktree.switchTo(.localBranch(.localBranch("main")))
        XCTAssertEqual(try fixture.git("rev-parse", "--abbrev-ref", "HEAD"), "main")
        XCTAssertEqual(try fixture.objectName("HEAD"), tip)
    }
}
