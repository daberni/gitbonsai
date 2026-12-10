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
}

@MainActor
private final class CheckoutSpy: CheckoutDelegate {
    private(set) var outcomes: [UseCaseOutcome] = []
    func changesLeftInStash(_ left: ChangesLeftInStash) {}
    func checkoutDidFail(_ error: Error, fastForwarding branch: Ref, to upstream: Ref) {}
    func checkoutDidFail(_ error: Error) {}
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}
