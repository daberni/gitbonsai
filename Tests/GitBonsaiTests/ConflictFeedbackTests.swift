import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// An action that stops on conflicts says so with their number and shows the working directory; the banner counts the open conflicts of every operation kind.
@MainActor
final class ConflictFeedbackTests: XCTestCase {
    private var repo: FixtureRepo!
    private var tab: TabFixture!
    private var base: ObjectName = ""

    /// `main` and `side` both change a.txt and b.txt from a common base; HEAD is on `main`.
    override func setUp() async throws {
        repo = try FixtureRepo(name: "conflict-feedback")
        try repo.write("a.txt", "base\n")
        base = try repo.commit("base", file: "b.txt", contents: "base\n")
        try repo.git("switch", "-q", "-c", "side")
        try repo.write("a.txt", "side\n")
        try repo.commit("side", file: "b.txt", contents: "side\n")
        try repo.git("switch", "-q", "main")
        try repo.write("a.txt", "main\n")
        try repo.commit("main", file: "b.txt", contents: "main\n")
        tab = TabFixture(repo)
        try await tab.load()
    }

    override func tearDown() async throws {
        tab.context.lifecycle.close()
        try? FileManager.default.removeItem(at: repo.url)
    }

    private var runner: ActionRunner { tab.context.repositoryContext.runner }

    private func commit(_ ref: String) async throws -> Commit {
        let sha = try repo.objectName(ref)
        return try XCTUnwrap(tab.model.state.history.commits.first { $0.id == sha })
    }

    private func assertStopped(_ toast: String, kind: OperationProgress.Kind) {
        XCTAssertEqual(tab.prompter.toasts, [toast])
        XCTAssertEqual(tab.prompter.reports, [])
        XCTAssertTrue(tab.isWorkingDirectorySelected)
        XCTAssertEqual(tab.model.state.operationProgress?.kind, kind)
    }

    func testMergeStopToastsWithCountAndShowsConflicts() async throws {
        await runner.perform(failed: tab.told("Merge failed"), note: "git merge") { try await $0.merge("side") }
        assertStopped("Merge stopped on conflicts in 2 files", kind: .merge)
        let action = try XCTUnwrap(tab.prompter.lastToastAction)
        XCTAssertEqual(action.title, "Show conflicts")
        let head = try tab.row(of: repo.objectName("HEAD"))
        tab.controller.history.select(row: head, scroll: false)
        XCTAssertFalse(tab.isWorkingDirectorySelected)
        action.run()
        XCTAssertTrue(tab.isWorkingDirectorySelected)
    }

    func testMergeToolCommandStagesTheResolutionAndReportsItsCommand() async throws {
        try repo.git("config", "merge.guitool", "scripted")
        try repo.git("config", "mergetool.scripted.cmd", #"printf 'resolved\n' > "$MERGED""#)
        try repo.git("config", "mergetool.scripted.trustExitCode", "true")
        XCTAssertThrowsError(try repo.git("merge", "side"))
        await tab.model.loader.refresh()
        tab.controller.showConflict("a.txt")
        try await waitUntil { self.tab.controller.conflicts.path == "a.txt" }

        let command = try XCTUnwrap(tab.controller.allCommands().first { $0.id == "conflict.mergeTool" })
        guard case .run(let open) = command.action else { return XCTFail("Expected a merge tool action") }
        open()
        try await waitUntil { self.tab.model.state.status?.conflicted.map(\.path) == ["b.txt"] }
        XCTAssertEqual(try repo.git("show", ":a.txt"), "resolved")
        XCTAssertTrue(tab.controller.statusLabel.stringValue.contains("git mergetool --gui"), tab.controller.statusLabel.stringValue)
    }

    /// The toast names each kind of operation; which kind stopped, and on which files, is tested in GitBonsaiCoreTests.
    func testStopToastNamesEachOperation() async throws {
        let side = try await commit("side")
        let first = try await commit(base.rawValue)
        let runs: [(String, @Sendable (Worktree) async throws -> Void)] = [
            ("Rebase stopped on conflicts in 2 files", { [base] in _ = try await $0.rebase(onto: "side", upstream: base, branch: .localBranch("main")) }),
            ("Cherry-pick stopped on conflicts in 2 files", { try await $0.cherryPick(side) }),
            ("Revert stopped on conflicts in 2 files", { try await $0.revert(first) }),
        ]
        for (toast, run) in runs {
            await runner.perform(failed: tab.told("failed"), note: "git") { try await run($0) }
            XCTAssertEqual(tab.prompter.toasts.last, toast)
            try await tab.model.state.worktree.abortOperation(XCTUnwrap(tab.model.state.operationProgress?.kind))
            await tab.model.loader.refresh()
        }
        XCTAssertEqual(tab.prompter.reports, [])
    }

    /// A merge has no Skip, yet the banner's menu still offers to mark every conflict resolved, which stages the files as they are, markers included.
    func testBannerMarksAllResolvedDuringAMerge() async throws {
        await runner.perform(failed: tab.told("Merge failed"), note: "git merge") { try await $0.merge("side") }
        let banner = tab.controller.operationBanner.view
        let menu = banner.resolveButton.menu
        XCTAssertEqual(menu.items.filter { !$0.isHidden }, [banner.markAllResolvedItem])
        XCTAssertTrue(banner.markAllResolvedItem.isEnabled)
        let item = banner.markAllResolvedItem
        _ = (item.target as AnyObject).perform(item.action, with: item)
        try await waitUntil { self.tab.model.state.status?.conflicted.isEmpty == true }
        XCTAssertTrue(try repo.git("show", ":a.txt").contains("<<<<<<<"))
        XCTAssertTrue(banner.text.hasSuffix("no open conflicts"), banner.text)
    }

    /// The banner counts the open conflicts and follows staging and unstaging without a new read of the operation.
    func testBannerCountFollowsStaging() async throws {
        let banner = tab.controller.operationBanner
        await runner.perform(failed: tab.told("Merge failed"), note: "git merge") { try await $0.merge("side") }
        XCTAssertTrue(banner.view.text.hasSuffix("2 conflicts"), banner.view.text)
        XCTAssertFalse(banner.view.isHidden)

        try repo.write("a.txt", "resolved\n")
        try repo.git("add", "a.txt")
        await tab.model.loader.refresh()
        XCTAssertTrue(banner.view.text.hasSuffix("1 conflict"), banner.view.text)

        try repo.write("b.txt", "resolved\n")
        try repo.git("add", "b.txt")
        await tab.model.loader.refresh()
        XCTAssertTrue(banner.view.text.hasSuffix("no open conflicts"), banner.view.text)
        XCTAssertEqual(tab.model.state.operationProgress?.kind, .merge)
        XCTAssertEqual(tab.controller.commandState.operation, .merge)
        try repo.git("merge", "--abort")
        await tab.model.loader.refresh()
        XCTAssertNil(tab.model.state.operationProgress)
        XCTAssertNil(tab.controller.commandState.operation)
        XCTAssertTrue(banner.view.isHidden)
    }

    func testOpeningWithAnOperationAndSwitchingWorktreeSharesTheCurrentState() async throws {
        let path = repo.url.deletingLastPathComponent().appendingPathComponent("gitbonsai-operation-side-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: path) }
        try repo.git("worktree", "add", path.path, "side")
        XCTAssertThrowsError(try repo.git("merge", "side"))

        let reopened = TabFixture(repo)
        defer { reopened.context.lifecycle.close() }
        try await reopened.load()
        XCTAssertEqual(reopened.model.state.operationProgress?.kind, .merge)
        XCTAssertEqual(reopened.controller.commandState.operation, .merge)
        XCTAssertFalse(reopened.controller.operationBanner.view.isHidden)
        guard case .ref(let incoming) = reopened.model.state.conflictSides.theirSource else {
            return XCTFail("Expected the incoming side to name the branch being merged")
        }
        XCTAssertEqual(incoming, .localBranch("side"))

        let other = try XCTUnwrap(reopened.model.state.snapshot.worktrees.first { $0.worktree.branch == .localBranch("side") })
        reopened.controller.switchWorktree(to: other.worktree)
        XCTAssertNil(reopened.model.state.operationProgress)
        XCTAssertNil(reopened.controller.commandState.operation)
        XCTAssertTrue(reopened.controller.operationBanner.view.isHidden)
        await reopened.model.loader.refresh()
        XCTAssertNil(reopened.model.state.operationProgress)
    }

    /// Each kind shows its count in the banner, a rebase also its step.
    func testBannerCountsEveryKind() async throws {
        let side = try await commit("side")
        let first = try await commit(base.rawValue)
        let runs: [(String, @Sendable (Worktree) async throws -> Void)] = [
            ("Merge of", { try await $0.merge("side") }),
            ("Rebase of main onto", { [base] in _ = try await $0.rebase(onto: "side", upstream: base, branch: .localBranch("main")) }),
            ("Cherry-pick of", { try await $0.cherryPick(side) }),
            ("Revert of", { try await $0.revert(first) }),
        ]
        for (head, run) in runs {
            let banner = tab.controller.operationBanner
            await runner.perform(failed: tab.told("failed"), note: "git") { try await run($0) }
            XCTAssertTrue(banner.view.text.hasPrefix(head), banner.view.text)
            XCTAssertTrue(banner.view.text.hasSuffix("2 conflicts"), banner.view.text)
            try await tab.model.state.worktree.abortOperation(XCTUnwrap(tab.model.state.operationProgress?.kind))
            await tab.model.loader.refresh()
        }
    }
}
