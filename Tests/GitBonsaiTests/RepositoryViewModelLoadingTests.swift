import GitEngine
import XCTest
@testable import GitBonsai

/// Loading and refreshing a tab's view model against real repositories, without a window.
@MainActor
final class RepositoryViewModelLoadingTests: XCTestCase {
    private var fixture: MenuFixtureRepo!
    private var tab: TabFixture!

    override func setUp() async throws {
        fixture = try MenuFixtureRepo()
        tab = TabFixture(fixture.repo)
    }

    override func tearDown() async throws {
        tab.context.lifecycle.close()
        fixture.remove()
    }

    /// The first load reads commits of every branch, the stash as a row of its own, refs and worktrees.
    func testLoadReadsHistoryRefsStashAndWorktrees() async throws {
        try await tab.load()
        let model = tab.model
        XCTAssertEqual(model.currentBranch, .localBranch("main"))
        XCTAssertEqual(model.headSHA, fixture.head)
        for sha in [fixture.root, fixture.tagged, fixture.head, fixture.feature] {
            XCTAssertNotNil(model.history.rowIndex(of: sha), "commit \(sha) not loaded")
        }
        XCTAssertEqual(model.history.kinds.filter { $0 == .stash }.count, 1)
        XCTAssertTrue(Set(model.snapshot.refs.refs.map(\.shortName)).isSuperset(of: ["main", "feature", "other", "origin/main", "origin/feature", "v1"]))
        XCTAssertEqual(model.snapshot.worktrees.count, 2)
    }

    /// A reconcile while the first load runs leaves the work to the load, which reads everything anyway.
    func testReconcileDuringTheFirstLoadDefersToIt() async throws {
        tab.model.load()
        let result = await tab.model.reconcile()
        XCTAssertEqual(result, .loading)
        try await waitUntil { !self.tab.model.isLoading }
    }

    /// A commit made outside the app shows after a refresh, as the new HEAD at the top of its branch.
    func testRefreshShowsACommitMadeOutside() async throws {
        try await tab.load()
        let outside = try fixture.repo.commit("outside", file: "outside.txt")
        await tab.model.refresh(note: nil, focus: .followHead)
        XCTAssertEqual(tab.model.headSHA, outside)
        let row = try XCTUnwrap(tab.model.history.rowIndex(of: outside))
        XCTAssertLessThan(row, try XCTUnwrap(tab.model.history.rowIndex(of: fixture.head)))
        XCTAssertEqual(tab.model.history.commits[row].parents, [fixture.head])
    }

    /// Commits that no ref reaches any more leave the history on a refresh, without a reload from scratch.
    func testRefreshDropsCommitsOfABranchDeletedOutside() async throws {
        try await tab.load()
        try fixture.repo.git("branch", "-D", "feature")
        try fixture.repo.git("update-ref", "-d", "refs/remotes/origin/feature")
        await tab.model.refresh(note: nil)
        XCTAssertFalse(tab.model.snapshot.refs.refs.contains { $0.shortName == "feature" })
        XCTAssertNil(tab.model.history.rowIndex(of: fixture.feature))
        XCTAssertNotNil(tab.model.history.rowIndex(of: fixture.root))
    }

    /// A refresh after a commit outside keeps the stash row; the stash still holds its changes.
    func testRefreshKeepsTheStashRow() async throws {
        try await tab.load()
        try fixture.repo.commit("outside", file: "outside.txt")
        await tab.model.refresh(note: nil)
        XCTAssertEqual(tab.model.history.kinds.filter { $0 == .stash }.count, 1)
        XCTAssertEqual(tab.model.snapshot.stashes.count, 1)
    }

    /// A reload that starts while a refresh reads leaves the history to the reload: the refresh's rows never land on top of the streamed ones.
    func testReloadDuringARefreshDropsTheRefreshsRows() async throws {
        try await tab.load()
        try fixture.repo.commit("outside", file: "outside.txt")
        let refresh = Task { await tab.model.refresh(note: nil) }
        tab.model.reload()
        await refresh.value
        try await waitUntil { !self.tab.model.isLoading }
        let ids = tab.model.history.commits.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count, "a commit is listed twice")
        XCTAssertNotNil(tab.model.history.rowIndex(of: try XCTUnwrap(tab.model.headSHA)))
    }

    /// A refresh that starts while another reads supersedes it: only the newer read applies, once, and it carries the older action's focus; both callers return after it is shown.
    func testANewerRefreshSupersedesTheRunningOne() async throws {
        try await tab.load()
        var focuses: [HistoryFocusBehavior] = []
        tab.model.onChange = { if case .rowsRebuilt(_, let focus) = $0 { focuses.append(focus) } }
        let checkout = Task { await tab.model.refresh(note: nil, focus: .current) }
        let outside = try fixture.repo.commit("outside", file: "outside.txt")
        let watcher = Task { await tab.model.update() }
        await checkout.value
        XCTAssertEqual(tab.model.headSHA, outside, "the superseded caller returned before the newer read was shown")
        await watcher.value
        XCTAssertEqual(focuses, [.current])
        XCTAssertNotNil(tab.model.history.rowIndex(of: outside))
        XCTAssertNil(tab.model.runningRefresh)
    }

    /// A reload while the first load's log streams cancels that load: its batches never append to the emptied history.
    func testReloadWhileTheLogStreamsListsEveryCommitOnce() async throws {
        tab.model.load()
        try await waitUntil { self.tab.model.loadTask != nil }
        tab.model.reload()
        try await waitUntil { !self.tab.model.isLoading }
        let ids = tab.model.history.commits.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count, "a commit is listed twice")
        for sha in [fixture.root, fixture.tagged, fixture.head, fixture.feature] {
            XCTAssertNotNil(tab.model.history.rowIndex(of: sha), "commit \(sha) not loaded")
        }
    }

    /// The tab's worktree is the entry the last read listed: a commit made outside moves its HEAD there too, so it compares equal to the branch's worktree.
    func testWorktreeFollowsTheListedEntry() async throws {
        try await tab.load()
        let outside = try fixture.repo.commit("outside", file: "outside.txt")
        await tab.model.refresh(note: nil)
        XCTAssertEqual(tab.model.worktree.head?.commit, outside)
        XCTAssertEqual(tab.model.snapshot.worktreesByBranch[.localBranch("main")], tab.model.worktree)
    }

    /// Each branch maps to the worktree it is checked out in, and the tab's own worktree is the listed one.
    func testWorktreeOfABranchCheckedOutElsewhere() async throws {
        try await tab.load()
        let other = try XCTUnwrap(tab.model.snapshot.worktrees.first { $0.worktree != tab.model.worktree }?.worktree)
        let branch = try XCTUnwrap(other.branch)
        XCTAssertEqual(tab.model.snapshot.worktreesByBranch[branch]?.path, other.path)
        XCTAssertEqual(tab.model.snapshot.worktreesByBranch[.localBranch("main")], tab.model.worktree)
        XCTAssertEqual(tab.model.worktree.branch, .localBranch("main"))
    }
}
