import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// Fast-forwarding with local changes: carried along without a question, and when they conflict on the way back, through the autostash or a stash after git's refusal, a toast with the count and the conflicted working directory.
@MainActor
final class CarryFeedbackTests: XCTestCase {
    private var repo: FixtureRepo!
    private var tab: TabFixture!
    private var dev: ObjectName = ""

    /// main at base; `dev` one commit ahead, changing shared.txt.
    override func setUp() async throws {
        repo = try FixtureRepo(name: "carry-feedback")
        try repo.commit("base", file: "shared.txt", contents: "base\n")
        try repo.git("switch", "-q", "-c", "dev")
        dev = try repo.commit("dev", file: "shared.txt", contents: "dev\n")
        try repo.git("switch", "-q", "main")
        tab = TabFixture(repo)
        try await tab.load()
    }

    override func tearDown() async throws {
        tab.context.lifecycle.close()
        try? FileManager.default.removeItem(at: repo.url)
    }

    private func fastForwardChoices() throws -> [Command] {
        let command = try XCTUnwrap(tab.controller.allCommands().first { $0.id == CommandSpec.fastForward.id })
        guard case .choose(_, let choices) = command.action else {
            XCTFail("Expected a fast-forward target picker")
            return []
        }
        return choices()
    }

    func testStashedFastForwardChecksTargetAgainAndReportsDivergence() async throws {
        try repo.git("switch", "dev")
        try repo.commit("add incoming", file: "incoming.txt", contents: "remote")
        try repo.git("switch", "main")
        try repo.write("incoming.txt", "local")
        let target = try repo.objectName("dev")
        await tab.model.loader.refresh()
        tab.controller.fastForward.fastForward(to: .ref(.localBranch("dev"), at: target))
        try? await waitUntil { !self.tab.prompter.failureActions.isEmpty }
        let retry = try XCTUnwrap(tab.prompter.failureActions.first?.choice)
        try repo.git("commit", "--allow-empty", "-qm", "local commit")
        let head = try repo.objectName("HEAD")
        retry()
        try? await waitUntil { self.tab.prompter.reports.count == 2 }
        XCTAssertEqual(tab.prompter.reports.last, "main not fast-forwarded")
        XCTAssertTrue(try repo.git("stash", "list").isEmpty)
        XCTAssertEqual(try repo.objectName("HEAD"), head)
        XCTAssertEqual(try String(contentsOf: repo.url.appendingPathComponent("incoming.txt"), encoding: .utf8), "local")
    }

    func testFastForwardCarriesChangesWithoutAQuestion() async throws {
        try repo.write("notes.txt", "local\n")
        try repo.git("branch", "same-tip")
        await tab.model.loader.refresh()

        let choices = try fastForwardChoices()
        XCTAssertTrue(try XCTUnwrap(choices.first { $0.title == "dev" }).isEnabled)
        let sameTip = try XCTUnwrap(choices.first { $0.title == "same-tip" })
        XCTAssertEqual(sameTip.disabledReason, CommandRules.Blocker.upToDate.reason.text)
        let sameTipMenu = tab.controller.sidebarMenu(for: .branch(.localBranch("same-tip")))
        XCTAssertNil(sameTipMenu.entry("Fast-Forward main to same-tip"))

        let historyMenu = tab.controller.pillMenu(for: dev, ref: .branch("dev"))
        XCTAssertNotNil(historyMenu.entry("Fast-Forward main to dev"))
        XCTAssertNil(historyMenu.entry("Fast-Forward main to this Commit"))

        let menu = tab.controller.sidebarMenu(for: .branch(.localBranch("dev")))
        let entry = try XCTUnwrap(menu.entry("Fast-Forward main to dev"))
        guard case .action(let run) = entry.content else { return XCTFail("Expected a fast-forward menu action") }
        run()
        try await waitUntil { tab.prompter.toasts.count == 1 }

        XCTAssertEqual(try repo.objectName("HEAD"), dev)
        XCTAssertEqual(tab.prompter.reports, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: repo.path + "/notes.txt"))
    }

    func testHistoryOffersFastForwardToCommitWithoutABranchPill() async throws {
        try repo.git("switch", "-q", "dev")
        try repo.commit("after dev", file: "next.txt", contents: "next\n")
        try repo.git("switch", "-q", "main")
        await tab.model.loader.refresh()

        let menu = tab.controller.rowMenu(for: dev)
        let entry = try XCTUnwrap(menu.entry("Fast-Forward main to this Commit"))
        guard case .action(let run) = entry.content else { return XCTFail("Expected a fast-forward menu action") }
        run()
        try await waitUntil { tab.prompter.toasts.count == 1 }

        XCTAssertEqual(try repo.objectName("HEAD"), dev)
    }

    func testCarriedChangesThatConflictToastWithCountAndShowConflicts() async throws {
        try repo.write("shared.txt", "local\n")
        await tab.model.loader.refresh()
        let head = try tab.row(of: repo.objectName("HEAD"))
        tab.controller.history.select(row: head, scroll: false)
        XCTAssertFalse(tab.isWorkingDirectorySelected)
        let choice = try XCTUnwrap(fastForwardChoices().first { $0.title == "dev" })
        XCTAssertTrue(choice.isEnabled)
        guard case .run(let run) = choice.action else { return XCTFail("Expected a fast-forward command action") }
        run()
        try? await waitUntil { tab.prompter.toasts.count == 1 }
        XCTAssertTrue(tab.isWorkingDirectorySelected)

        XCTAssertEqual(tab.prompter.toasts, ["Local changes came back with conflicts in 1 file; the stash “autostash” stays"])
        XCTAssertEqual(tab.prompter.reports, [])
        XCTAssertEqual(try repo.objectName("HEAD"), dev)
    }

    func testFastForwardConflictInLinkedWorktreeShowsItsWorkingDirectory() async throws {
        let linked = repo.url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: linked) }
        try repo.git("worktree", "add", "-q", "-b", "behind", linked.path)
        try repo.commit("ahead", file: "shared.txt", contents: "ahead\n")
        try "local\n".write(to: linked.appendingPathComponent("shared.txt"), atomically: true, encoding: .utf8)
        await tab.model.loader.refresh()
        tab.controller.onSwitchWorktree = { [weak controller = tab.controller] worktree in
            controller?.switchWorktree(to: worktree)
            return controller
        }
        let menu = tab.controller.sidebarMenu(for: .branch(.localBranch("behind")))
        try XCTUnwrap(menu.entry("Fast-Forward behind to main")).run()
        try? await waitUntil { !self.tab.prompter.toasts.isEmpty }
        XCTAssertEqual(tab.prompter.toasts.last, "Local changes came back with conflicts in 1 file; the stash “autostash” stays")
        try XCTUnwrap(tab.prompter.lastToastAction).run()
        XCTAssertEqual(tab.model.state.worktree.branch, .localBranch("behind"))
        guard tab.model.state.worktree.branch == .localBranch("behind") else { return }
        try? await waitUntil { self.tab.model.state.status?.conflicted.map(\.path) == ["shared.txt"] && self.tab.isWorkingDirectorySelected }
        XCTAssertEqual(tab.model.state.status?.conflicted.map(\.path), ["shared.txt"])
        XCTAssertTrue(tab.isWorkingDirectorySelected)
    }

    func testStashedRetryThatConflictsToastsWithCountAndShowsConflicts() async throws {
        try repo.write("shared.txt", "local\n")
        await tab.model.loader.refresh()
        let head = try tab.row(of: repo.objectName("HEAD"))
        tab.controller.history.select(row: head, scroll: false)
        XCTAssertFalse(tab.isWorkingDirectorySelected)
        let runner = tab.context.repositoryContext.runner
        let dev = dev

        runner.retryStashed(failed: tab.told("not fast-forwarded"), note: "git merge --ff-only", status: nil, undo: .head, then: nil) { _ = try await $0.integrate(dev.revision, mode: .fastForwardOnly) }({ [tab] in tab.controller.changesLeftInStash($0) })
        try? await waitUntil { tab.prompter.toasts.count == 1 }
        XCTAssertTrue(tab.isWorkingDirectorySelected)

        XCTAssertEqual(tab.prompter.toasts, ["Local changes came back with conflicts in 1 file; the stash “GitBonsai: before git merge --ff-only” stays"])
        XCTAssertEqual(tab.prompter.reports, [])
        XCTAssertEqual(try repo.objectName("HEAD"), dev)
    }
}
