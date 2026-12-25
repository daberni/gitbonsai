import Foundation
import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsaiCore

/// Which branch a checkout from a history row or a remote branch lands on, and when it goes to another worktree instead.
@MainActor
final class CheckoutUseCaseTests: XCTestCase {
    private var tracking: TrackingFixture!
    private var fixture: FixtureRepo { tracking.repo }

    override func setUp() async throws {
        tracking = try TrackingFixture()
    }

    override func tearDown() async throws {
        tracking?.remove()
    }

    func testActivatingCheckedOutPillDoesNotSwitchToOtherBranchAtSameCommit() async throws {
        let linked = fixture.url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: linked) }
        try fixture.git("worktree", "add", "-q", linked.path, "main")
        let remoteTip = try tracking.advanceRemote("main")
        let loaded = try await LoadedRepository(fixture)
        defer { loaded.loader.close() }
        let checkout = loaded.checkout
        var switches: [Worktree] = []
        checkout.onSwitchWorktree = { worktree in switches.append(worktree); return nil }

        checkout.activate(commit: tracking.base, branch: "work")
        XCTAssertTrue(switches.isEmpty)
        checkout.activate(commit: tracking.base, branch: "main")
        XCTAssertEqual(switches.map(\.branch), [.localBranch("main")])

        let merge = OperationProgress(kind: .merge, step: nil, total: nil, branch: nil, onto: nil, commit: nil)
        loaded.loader.apply(loaded.state.snapshot, status: loaded.state.status, operationProgress: merge)
        checkout.activate(commit: remoteTip, branch: "main")
        XCTAssertEqual(switches.count, 2, "A merge here does not keep the tab from going to the worktree that has the branch.")
    }

    /// The update runs in the worktree that has the branch: an operation there holds it back, one in the worktree left behind does not.
    func testUpdatingABranchInAnotherWorktreeLooksAtThatWorktreesOperation() async throws {
        let linkedURL = fixture.url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: linkedURL) }
        try fixture.git("worktree", "add", "-q", linkedURL.path, "main")
        let linked = FixtureRepo(existing: linkedURL)
        let remoteTip = try tracking.advanceRemote("main")
        let loaded = try await LoadedRepository(fixture)
        defer { loaded.loader.close() }
        let shown = try await LoadedRepository(linked)
        defer { shown.loader.close() }
        let checkout = loaded.checkout
        let checkoutThere = shown.checkout
        var switches = 0
        checkout.onSwitchWorktree = { _ in switches += 1; return checkoutThere }
        let spy = CheckoutSpy()
        checkout.delegate = spy

        let mergeHead = URL(fileURLWithPath: try linked.git("rev-parse", "--absolute-git-dir")).appendingPathComponent("MERGE_HEAD")
        try (remoteTip.rawValue + "\n").write(to: mergeHead, atomically: true, encoding: .utf8)
        checkout.activate(commit: remoteTip, branch: "main")
        XCTAssertEqual(switches, 1)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(try linked.objectName("HEAD"), tracking.base, "The merge in that worktree holds the update back.")

        try FileManager.default.removeItem(at: mergeHead)
        let merge = OperationProgress(kind: .merge, step: nil, total: nil, branch: nil, onto: nil, commit: nil)
        loaded.loader.apply(loaded.state.snapshot, status: loaded.state.status, operationProgress: merge)
        checkout.activate(commit: remoteTip, branch: "main")
        try await waitUntil { (try? linked.objectName("HEAD")) == remoteTip }
        XCTAssertEqual(switches, 2)
    }

    func testRemotePillResolvesItsTrackingBranchWhenAnotherBranchSharesTheCommit() async throws {
        let tip = try tracking.advanceRemote("feature")
        try fixture.git("branch", "--track", "review", "origin/feature")
        try fixture.git("branch", "another", tip.rawValue)
        let loaded = try await LoadedRepository(fixture)
        defer { loaded.loader.close() }
        let checkout = loaded.checkout
        checkout.activate(commit: tip, branch: "feature")
        try await waitUntil { loaded.state.currentBranch != .localBranch("work") }
        XCTAssertEqual(loaded.state.currentBranch, .localBranch("review"))
    }

    /// A remote branch without a local counterpart creates its tracking branch; resolving the remote branch twice once recursed until the stack overflowed.
    func testCheckingOutARemoteBranchWithoutLocalBranchCreatesTheTrackingBranch() async throws {
        try fixture.git("update-ref", "refs/remotes/origin/lonely", "HEAD")
        let loaded = try await LoadedRepository(fixture)
        defer { loaded.loader.close() }
        let checkout = loaded.checkout
        checkout.perform(.remoteBranch(remote: "origin", branch: .localBranch("lonely")))
        try await waitUntil { (try? self.fixture.git("rev-parse", "--abbrev-ref", "lonely@{upstream}")) == "origin/lonely" }
    }

    // MARK: A remote branch on another remote than the local branch follows

    /// `main` follows `fork/main`; `upstream` holds the newer `main`. Returns the tip of `upstream/main`.
    private func forkAndUpstream() throws -> ObjectName {
        try fixture.git("remote", "rename", "origin", "fork")
        let upstream = fixture.url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".git")
        try fixture.git("clone", "-q", "--bare", tracking.remote.path, upstream.path)
        try fixture.git("remote", "add", "upstream", upstream.path)
        let other = try FixtureRepo(name: "upstream-work")
        defer { other.remove() }
        try other.git("remote", "add", "upstream", upstream.path)
        try other.git("fetch", "-q", "upstream")
        try other.git("switch", "-q", "-C", "main", "upstream/main")
        let tip = try other.commit("upstream work", file: "upstream.txt")
        try other.git("push", "-q", "upstream", "main")
        try fixture.git("fetch", "-q", "upstream")
        XCTAssertEqual(try fixture.git("rev-parse", "--abbrev-ref", "main@{upstream}"), "fork/main")
        return tip
    }

    func testDoubleClickOnAnotherRemotesBranchFastForwardsTheLocalBranch() async throws {
        let tip = try forkAndUpstream()
        let loaded = try await LoadedRepository(fixture)
        defer { loaded.loader.close() }
        loaded.checkout.activate(commit: tip, branch: nil)
        try await waitUntil { (try? self.fixture.objectName("main")) == tip }
        XCTAssertEqual(try fixture.git("rev-parse", "--abbrev-ref", "HEAD"), "main")
        XCTAssertEqual(try fixture.git("rev-parse", "--abbrev-ref", "main@{upstream}"), "fork/main", "The branch keeps following its own remote.")
    }

    /// Checked out already, the branch used to be offered nothing, so the double click did nothing.
    func testDoubleClickOnAnotherRemotesBranchFastForwardsTheCheckedOutBranch() async throws {
        let tip = try forkAndUpstream()
        try fixture.git("switch", "-q", "main")
        let loaded = try await LoadedRepository(fixture)
        defer { loaded.loader.close() }
        loaded.checkout.perform(.remoteBranch(remote: "upstream", branch: .localBranch("main")))
        try await waitUntil { (try? self.fixture.objectName("main")) == tip }
    }

    /// With commits of its own the branch cannot follow by a fast-forward; the user is asked, and a reset takes it there.
    func testAnotherRemotesBranchAsksBeforeDroppingOwnCommits() async throws {
        let tip = try forkAndUpstream()
        try fixture.git("switch", "-q", "main")
        try fixture.commit("own work", file: "own.txt")
        try fixture.git("switch", "-q", "work")
        let loaded = try await LoadedRepository(fixture)
        defer { loaded.loader.close() }
        let spy = UpdateSpy(choice: .reset)
        let checkout = CheckoutUseCase(context: loaded.context, upstreamUpdate: UpstreamUpdateUseCase(context: loaded.context, delegate: spy))
        checkout.activate(commit: tip, branch: nil)
        try await waitUntil { (try? self.fixture.objectName("main")) == tip }
        XCTAssertEqual(spy.asked, [1])
        XCTAssertEqual(try fixture.git("rev-parse", "--abbrev-ref", "HEAD"), "main")
    }

    /// Without knowing whether the branch has commits of its own, the update must not join them unasked.
    func testUpdateStopsWhenOwnCommitsCannotBeCounted() async throws {
        try fixture.git("switch", "-q", "main")
        try fixture.git("config", "pull.rebase", "false")
        try tracking.advanceRemote("main")
        let own = try fixture.commit("own work", file: "own.txt")
        for read in ["merge-base --is-ancestor", "merge-base --fork-point", "rev-list --count --cherry-pick"] {
            let git = try fixture.git(running: "case \" $* \" in *\" \(read) \"*) echo 'fatal: read failed' >&2; exit 128 ;; esac")
            let loaded = try await LoadedRepository(fixture, gitPath: git)
            defer { loaded.loader.close() }
            let spy = UpstreamUpdateSpy()
            await UpstreamUpdateUseCase(context: loaded.context, delegate: spy).update(.localBranch("main"), to: .remoteBranch("main", on: "origin"), worktreePath: nil)
            XCTAssertEqual(spy.asked, [], read)
            XCTAssertEqual(spy.failures.map { ($0 as? GitError)?.kind }, [.message("read failed")], read)
            XCTAssertEqual(spy.outcomes, [.failed], read)
            XCTAssertEqual(try fixture.objectName("HEAD"), own, read)
        }
    }
}

@MainActor
private final class UpdateSpy: UpstreamUpdateDelegate {
    let choice: UpstreamUpdateUseCase.OwnCommitsChoice
    private(set) var asked: [Int?] = []
    init(choice: UpstreamUpdateUseCase.OwnCommitsChoice) { self.choice = choice }
    func upstreamUpdateChoice(forOwnCommitsOf branch: Ref, upstream: Ref, ownCommits: Int?, mode: PullMode) async -> UpstreamUpdateUseCase.OwnCommitsChoice {
        asked.append(ownCommits)
        return choice
    }
    func upstreamUpdateShouldReset(_ branch: Ref, to upstream: Ref, lostCommits: Int?) async -> Bool { false }
    func upstreamUpdateDidStopOnConflicts(_ operation: OperationProgress.Kind, files: [String]) {}
    func upstreamUpdateDidFail(_ error: Error, updating branch: Ref, to upstream: Ref) {}
    func upstreamUpdateDidReset(_ branch: Ref, to upstream: Ref) {}
    func upstreamUpdateDidFail(_ error: Error, resetting branch: Ref, to upstream: Ref) {}
    func changesLeftInStash(_ left: ChangesLeftInStash) {}
}

@MainActor
private final class CheckoutSpy: CheckoutDelegate {
    private(set) var outcomes: [UseCaseOutcome] = []
    func changesLeftInStash(_ left: ChangesLeftInStash) {}
    func checkoutDidFail(_ error: Error, fastForwarding branch: Ref, to upstream: Ref) {}
    func checkoutDidFail(_ error: Error) {}
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}
