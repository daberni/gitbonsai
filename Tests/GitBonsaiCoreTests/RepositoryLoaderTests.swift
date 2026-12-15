import Foundation
import GitBonsaiTestSupport
import GitEngine
import System
import XCTest
@testable import GitBonsaiCore

/// Loading and refreshing repository state against real repositories.
@MainActor
final class RepositoryLoaderTests: XCTestCase {
    private var fixture: RepositoryFixture!
    private var loader: RepositoryLoader!

    override func setUp() async throws {
        fixture = try RepositoryFixture()
        let worktree = try await Worktree.open(containing: FilePath(fixture.repo.path))
        loader = RepositoryLoader(worktree: worktree, historyOrder: .date)
    }

    override func tearDown() async throws {
        loader?.close()
        fixture?.remove()
    }

    private func load() async throws {
        loader.load()
        try await waitUntil { !self.loader.isLoading }
    }

    /// The first load reads commits of every branch, the stash as a row of its own, refs and worktrees.
    func testLoadReadsHistoryRefsStashAndWorktrees() async throws {
        try await load()
        XCTAssertEqual(loader.state.currentBranch, .localBranch("main"))
        XCTAssertEqual(loader.headSHA, fixture.head)
        for sha in [fixture.root, fixture.tagged, fixture.head, fixture.feature] {
            XCTAssertNotNil(loader.history.rowIndex(of: sha), "commit \(sha) not loaded")
        }
        XCTAssertEqual(loader.history.kinds.filter { $0 == .stash }.count, 1)
        XCTAssertTrue(Set(loader.snapshot.refs.refs.map(\.shortName)).isSuperset(of: ["main", "feature", "other", "origin/main", "origin/feature", "v1"]))
        XCTAssertEqual(loader.snapshot.worktrees.count, 2)
    }

    func testHistoryLoadFinishesWhenAnotherWorktreeStatusIsStillRunning() async throws {
        let files = FileManager.default
        let git = fixture.repo.url.deletingLastPathComponent().appendingPathComponent("git")
        let held = git.appendingPathExtension("hold")
        let started = git.appendingPathExtension("started")
        let script = """
        #!/bin/sh
        case "${PWD##*/} $*" in
            wt\\ *" status "*)
                if [ -e "$0.hold" ]; then
                    touch "$0.started"
                    while [ -e "$0.hold" ]; do sleep 0.02; done
                fi ;;
        esac
        exec /usr/bin/git "$@"
        """
        try script.write(to: git, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: git.path)
        try Data().write(to: held)
        let worktree = try await Worktree.open(containing: FilePath(fixture.repo.path), gitPath: FilePath(git.path))
        let loader = RepositoryLoader(worktree: worktree, historyOrder: .date)
        defer { loader.close() }
        defer { try? files.removeItem(at: held) }

        loader.load()
        try await waitUntil { files.fileExists(atPath: started.path) && !loader.isLoading }
        XCTAssertNotNil(loader.history.rowIndex(of: fixture.head))
        XCTAssertNil(loader.snapshot.worktrees.first { !$0.worktree.isMain }?.status)

        try files.removeItem(at: held)
        await loader.worktreeStatusTask?.value
        XCTAssertNotNil(loader.snapshot.worktrees.first { !$0.worktree.isMain }?.status)
    }

    func testLoadingAgainClearsTheOnlyWorkingDirectoryRow() async throws {
        let repo = try FixtureRepo()
        defer { repo.remove() }
        let worktree = try await Worktree.open(containing: FilePath(repo.path))
        let loader = RepositoryLoader(worktree: worktree, historyOrder: .date)
        defer { loader.close() }

        var resets: [HistoryFocusBehavior] = []
        loader.onChange = { if case .reset(let focus) = $0 { resets.append(focus) } }

        try repo.write("draft.txt", "draft")
        loader.load()
        await loader.loadTask?.value
        XCTAssertEqual(loader.history.kinds, [.wip])
        XCTAssertTrue(resets.isEmpty)

        try FileManager.default.removeItem(at: repo.url.appendingPathComponent("draft.txt"))
        loader.load()
        await loader.loadTask?.value
        XCTAssertTrue(loader.history.rows.isEmpty)
        XCTAssertEqual(resets, [.keepSelection])
    }

    func testLoadThroughSymlinkFinishesAfterTheWorktreePathIsRebound() async throws {
        let path = fixture.repo.url.deletingLastPathComponent().appendingPathComponent("repo-link")
        try FileManager.default.createSymbolicLink(at: path, withDestinationURL: fixture.repo.url)
        let worktree = Worktree(path: FilePath(path.path), head: nil, isMain: true, repository: self.loader.repository)
        let loader = RepositoryLoader(worktree: worktree, historyOrder: .date)
        defer { loader.close() }

        loader.load()
        await loader.loadTask?.value
        XCTAssertFalse(loader.isLoading)
        XCTAssertEqual(loader.headSHA, fixture.head)
        XCTAssertNotEqual(loader.worktree.path, worktree.path)
    }

    func testSwitchDuringFirstLoadPublishesOnlyTheNewWorktree() async throws {
        let loader = try XCTUnwrap(self.loader)
        let worktrees = try await loader.repository.worktrees()
        let linked = try XCTUnwrap(worktrees.first { !$0.isMain })
        var loadedBranches: [Ref?] = []
        loader.onChange = { [weak loader] change in
            if case .repositoryRead = change {
                XCTAssertNil(loader?.loadTask)
                loadedBranches.append(loader?.state.currentBranch)
            }
        }

        loader.load()
        let first = try XCTUnwrap(loader.loadTask)
        loader.switchWorktree(to: linked)
        XCTAssertTrue(first.isCancelled)
        await first.value
        try await waitUntil { !loader.isLoading }
        XCTAssertEqual(loader.worktree.path, linked.path)
        XCTAssertEqual(loadedBranches, [linked.branch])
    }

    func testFirstLoadFallsBackToMainWhenTheLinkedWorktreeWasRemoved() async throws {
        let repository = Repository(commonDirectory: self.loader.repository.commonDirectory)
        let worktrees = try await repository.worktrees()
        let linked = try XCTUnwrap(worktrees.first { !$0.isMain })
        let loader = RepositoryLoader(worktree: linked, historyOrder: .date)
        defer { loader.close() }
        try fixture.repo.git("worktree", "remove", linked.path.string)

        loader.load()
        await loader.loadTask?.value
        XCTAssertFalse(loader.isLoading)
        XCTAssertTrue(loader.worktree.isMain)
        XCTAssertEqual(loader.state.currentBranch, .localBranch("main"))
        XCTAssertNotNil(loader.history.rowIndex(of: fixture.head))
        let commands = await repository.commandLog
        let stashReads = commands.filter { $0.result.arguments.contains("-g") && $0.result.arguments.contains("refs/stash") }
        XCTAssertEqual(stashReads.count, 1, "Only the replacement worktree needs an initial read")
    }

    func testRefreshStartsInMainWhenTheLinkedWorktreeWasAlreadyRemoved() async throws {
        let repository = Repository(commonDirectory: self.loader.repository.commonDirectory)
        let worktrees = try await repository.worktrees()
        let linked = try XCTUnwrap(worktrees.first { !$0.isMain })
        let loader = RepositoryLoader(worktree: linked, historyOrder: .date)
        defer { loader.close() }
        loader.load()
        await loader.loadTask?.value
        XCTAssertEqual(loader.state.currentBranch, linked.branch)
        try fixture.repo.git("worktree", "remove", linked.path.string)

        let before = await repository.commandLog.count
        await loader.refresh()
        XCTAssertTrue(loader.worktree.isMain)
        XCTAssertEqual(loader.state.currentBranch, .localBranch("main"))
        let commands = await repository.commandLog.dropFirst(before)
        let stashReads = commands.filter { $0.result.arguments.contains("-g") && $0.result.arguments.contains("refs/stash") }
        XCTAssertEqual(stashReads.count, 1, "Refresh should read the snapshot only in the replacement worktree")
    }

    func testLoadRestartsWhenWorktreeDisappearsAfterStreamingRows() async throws {
        let worktrees = try await self.loader.repository.worktrees()
        let linked = try XCTUnwrap(worktrees.first { !$0.isMain })
        let loader = RepositoryLoader(worktree: linked, historyOrder: .date)
        defer { loader.close() }
        var removed = false
        var loadedBranches: [Ref?] = []
        var resets: [HistoryFocusBehavior] = []
        loader.onChange = { [weak loader] change in
            switch change {
            case .rowsAppended where !removed:
                removed = true
                do { try self.fixture.repo.git("worktree", "remove", linked.path.string) }
                catch { XCTFail("Could not remove the fixture worktree: \(error)") }
            case .repositoryRead:
                loadedBranches.append(loader?.state.currentBranch)
            case .reset(let focus):
                resets.append(focus)
            default: break
            }
        }

        loader.load()
        await loader.loadTask?.value
        XCTAssertTrue(removed)
        XCTAssertEqual(loadedBranches, [.localBranch("main")])
        XCTAssertEqual(resets, [.current])
        let commits = loader.history.commits.map(\.id)
        XCTAssertEqual(commits.count, Set(commits).count)
        XCTAssertTrue(commits.contains(fixture.head))
        XCTAssertFalse(loader.isLoading)
    }

    func testRefreshRestartsWhenWorktreeDisappearsDuringStatusRead() async throws {
        let files = FileManager.default
        let git = fixture.repo.url.deletingLastPathComponent().appendingPathComponent("git")
        let held = git.appendingPathExtension("hold")
        let started = git.appendingPathExtension("started")
        let script = """
        #!/bin/sh
        case " $* " in
            *" status "*)
                if [ -e "$0.hold" ]; then
                    touch "$0.started"
                    while [ -e "$0.hold" ]; do sleep 0.02; done
                fi ;;
        esac
        exec /usr/bin/git "$@"
        """
        try script.write(to: git, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: git.path)
        let repository = Repository(commonDirectory: self.loader.repository.commonDirectory, gitPath: FilePath(git.path))
        let worktrees = try await repository.worktrees()
        let linked = try XCTUnwrap(worktrees.first { !$0.isMain })
        let loader = RepositoryLoader(worktree: linked, historyOrder: .date)
        defer { loader.close() }
        loader.load()
        await loader.loadTask?.value
        XCTAssertEqual(loader.state.currentBranch, linked.branch)

        var loadedBranches: [Ref?] = []
        loader.onChange = { [weak loader] change in
            if case .repositoryRead = change { loadedBranches.append(loader?.state.currentBranch) }
        }
        try Data().write(to: held)
        defer { try? files.removeItem(at: held) }
        let refresh = Task { await loader.refresh() }
        defer { refresh.cancel() }
        try await waitUntil { files.fileExists(atPath: started.path) }
        try fixture.repo.git("worktree", "remove", linked.path.string)
        try files.removeItem(at: held)
        await refresh.value

        XCTAssertEqual(loadedBranches, [.localBranch("main")])
        XCTAssertTrue(loader.worktree.isMain)
        XCTAssertEqual(loader.headSHA, fixture.head)
    }

    /// A reconcile while the first load runs leaves the work to the load, which reads everything anyway.
    func testReconcileDuringTheFirstLoadDefersToIt() async throws {
        loader.load()
        let result = await loader.reconcile()
        XCTAssertEqual(result, .loading)
        try await waitUntil { !self.loader.isLoading }
    }

    /// A commit made outside the app shows after a refresh, as the new HEAD at the top of its branch.
    func testRefreshShowsACommitMadeOutside() async throws {
        try await load()
        let outside = try fixture.repo.commit("outside", file: "outside.txt")
        await loader.refresh(focus: .followHead)
        XCTAssertEqual(loader.headSHA, outside)
        let row = try XCTUnwrap(loader.history.rowIndex(of: outside))
        XCTAssertLessThan(row, try XCTUnwrap(loader.history.rowIndex(of: fixture.head)))
        XCTAssertEqual(loader.history.commits[row].parents, [fixture.head])
    }

    /// Commits that no ref reaches any more leave the history on a refresh, without a reload from scratch.
    func testRefreshDropsCommitsOfABranchDeletedOutside() async throws {
        try await load()
        try fixture.repo.git("branch", "-D", "feature")
        try fixture.repo.git("update-ref", "-d", "refs/remotes/origin/feature")
        await loader.refresh()
        XCTAssertFalse(loader.snapshot.refs.refs.contains { $0.shortName == "feature" })
        XCTAssertNil(loader.history.rowIndex(of: fixture.feature))
        XCTAssertNotNil(loader.history.rowIndex(of: fixture.root))
    }

    /// A refresh after a commit outside keeps the stash row; the stash still holds its changes.
    func testRefreshKeepsTheStashRow() async throws {
        try await load()
        try fixture.repo.commit("outside", file: "outside.txt")
        await loader.refresh()
        XCTAssertEqual(loader.history.kinds.filter { $0 == .stash }.count, 1)
        XCTAssertEqual(loader.snapshot.stashes.count, 1)
    }

    /// A refresh that finds nothing new redraws no row: the working directory row and the stash rows redraw only when their status or stash position changed, since every redrawn row costs main-actor time when the table is scrolled far from it.
    func testARefreshWithoutChangesRedrawsNoRow() async throws {
        try fixture.repo.write("uncommitted.txt", "local\n")
        try await load()
        await loader.refresh()
        var redrawn: IndexSet?
        loader.onChange = { change in
            if case .rowsRebuilt(let diff, _) = change { redrawn = diff?.changed }
        }
        await loader.refresh()
        XCTAssertEqual(redrawn, IndexSet())
        try fixture.repo.write("another.txt", "more\n")
        await loader.refresh()
        XCTAssertEqual(redrawn, IndexSet(integer: 0), "a new status redraws the working directory row")
    }

    /// Resolving a conflict in an editor leaves git's status output as it was; only the resolved marking changes, and it still redraws the working directory row.
    func testAConflictResolvedInAnEditorRedrawsTheWorkingDirectoryRow() async throws {
        let repo = fixture.repo
        try repo.commit("base", file: "a.txt", contents: "top\nbase\nbottom\n")
        try repo.git("switch", "-q", "-c", "theirs")
        try repo.commit("theirs", file: "a.txt", contents: "top\ntheirs\nbottom\n")
        try repo.git("switch", "-q", "-")
        try repo.commit("ours", file: "a.txt", contents: "top\nours\nbottom\n")
        _ = try? repo.git("merge", "theirs")
        try await load()
        var redrawn: IndexSet?
        loader.onChange = { change in
            if case .rowsRebuilt(let diff, _) = change { redrawn = diff?.changed }
        }
        try repo.write("a.txt", "top\nours and theirs\nbottom\n")
        await loader.refresh()
        XCTAssertEqual(redrawn, IndexSet(integer: 0), "only the working directory row; the stash row kept its selector")
    }

    /// A reload that starts while a refresh reads leaves the history to the reload: the refresh's rows never land on top of the streamed ones.
    func testReloadDuringARefreshDropsTheRefreshsRows() async throws {
        let files = FileManager.default
        let git = fixture.repo.url.deletingLastPathComponent().appendingPathComponent("git")
        let held = git.appendingPathExtension("hold")
        let started = git.appendingPathExtension("started")
        let folder = fixture.repo.url.lastPathComponent
        let script = """
        #!/bin/sh
        case "${PWD##*/} $*" in
            "\(folder)"\\ *" status "*)
                if [ -e "$0.hold" ] && mkdir "$0.started" 2>/dev/null; then
                    while [ -e "$0.hold" ]; do sleep 0.02; done
                fi ;;
        esac
        exec /usr/bin/git "$@"
        """
        try script.write(to: git, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: git.path)
        let worktree = try await Worktree.open(containing: FilePath(fixture.repo.path), gitPath: FilePath(git.path))
        let loader = RepositoryLoader(worktree: worktree, historyOrder: .date)
        defer { loader.close() }
        loader.load()
        await loader.loadTask?.value

        var rebuilt = false
        loader.onChange = { if case .rowsRebuilt = $0 { rebuilt = true } }
        try Data().write(to: held)
        defer { try? files.removeItem(at: held) }
        let refresh = Task { await loader.refresh() }
        defer { refresh.cancel() }
        try await waitUntil { files.fileExists(atPath: started.path) }
        let reading = try XCTUnwrap(loader.runningRefresh?.task)

        let outside = try fixture.repo.commit("outside", file: "outside.txt")
        loader.load(focus: .keepSelection)
        XCTAssertTrue(reading.isCancelled)
        try files.removeItem(at: held)
        await refresh.value
        await loader.loadTask?.value

        XCTAssertFalse(rebuilt, "The refresh must not publish after the reload starts")
        XCTAssertEqual(loader.headSHA, outside)
        let ids = loader.history.commits.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count, "a commit is listed twice")
        XCTAssertNotNil(loader.history.rowIndex(of: outside))
    }

    /// A refresh that starts while another reads supersedes it: only the newer read applies, once, and it carries the older action's focus; both callers return after it is shown.
    func testANewerRefreshSupersedesTheRunningOne() async throws {
        try await load()
        var focuses: [HistoryFocusBehavior] = []
        loader.onChange = { if case .rowsRebuilt(_, let focus) = $0 { focuses.append(focus) } }
        let checkout = Task { await loader.refresh(focus: .current) }
        let outside = try fixture.repo.commit("outside", file: "outside.txt")
        let watcher = Task { await loader.refresh() }
        await checkout.value
        XCTAssertEqual(loader.headSHA, outside, "the superseded caller returned before the newer read was shown")
        await watcher.value
        XCTAssertEqual(focuses, [.current])
        XCTAssertNotNil(loader.history.rowIndex(of: outside))
        XCTAssertNil(loader.runningRefresh)
    }

    func testRefreshBeforeTheFirstRowsRestartsTheLoadWithRequestedFocus() async throws {
        let loader = try XCTUnwrap(self.loader)
        var resets: [HistoryFocusBehavior] = []
        loader.onChange = { if case .reset(let focus) = $0 { resets.append(focus) } }

        loader.load()
        let first = try XCTUnwrap(loader.loadTask)
        XCTAssertTrue(loader.history.rows.isEmpty)
        await loader.refresh(focus: .followHead)
        XCTAssertTrue(first.isCancelled)
        await loader.loadTask?.value
        XCTAssertEqual(resets, [.current])

        let ids = loader.history.commits.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count, "a commit is listed twice")
        for sha in [fixture.root, fixture.tagged, fixture.head, fixture.feature] {
            XCTAssertNotNil(loader.history.rowIndex(of: sha), "commit \(sha) not loaded")
        }
    }

    /// The tab's worktree is the entry the last read listed: a commit made outside moves its HEAD there too, so it compares equal to the branch's worktree.
    func testWorktreeFollowsTheListedEntry() async throws {
        try await load()
        let outside = try fixture.repo.commit("outside", file: "outside.txt")
        await loader.refresh()
        XCTAssertEqual(loader.worktree.head?.commit, outside)
        XCTAssertEqual(loader.snapshot.worktreesByBranch[.localBranch("main")], loader.worktree)
    }

    /// Each branch maps to the worktree it is checked out in, and the tab's own worktree is the listed one.
    func testWorktreeOfABranchCheckedOutElsewhere() async throws {
        try await load()
        let other = try XCTUnwrap(loader.snapshot.worktrees.first { $0.worktree != loader.worktree }?.worktree)
        let branch = try XCTUnwrap(other.branch)
        XCTAssertEqual(loader.snapshot.worktreesByBranch[branch]?.path, other.path)
        XCTAssertEqual(loader.snapshot.worktreesByBranch[.localBranch("main")], loader.worktree)
        XCTAssertEqual(loader.worktree.branch, .localBranch("main"))
    }
}
