import AppKit
import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// The status bar follows its settings, gives way in the agreed order, and what only it shows reaches the user in a toast while it is off.
@MainActor
final class StatusBarTests: XCTestCase {
    private var fixture: RepositoryFixture!
    private var tab: TabFixture!
    private var window: NSWindow!

    override func tearDown() async throws {
        window?.close()
        tab?.context.lifecycle.close()
        fixture?.remove()
    }

    private func open(configure: (AppSettings) -> Void = { _ in }) async throws {
        fixture = try RepositoryFixture()
        tab = TabFixture(fixture.repo)
        configure(tab.context.settings)
        window = Snapshot.window(for: tab.controller.view, size: CGSize(width: 1200, height: 600), appearance: .aqua)
        try await tab.load()
    }

    private func sizeReads() async -> Int {
        await tab.model.state.repository.commandLog.filter { $0.result.arguments.contains("count-objects") }.count
    }

    private func toggle(_ title: String) throws {
        try XCTUnwrap(tab.controller.statusBarMenu().entry(title)).run()
    }

    private func resetOneBack() async throws {
        let worktree = tab.model.state.worktree
        try await tab.context.repositoryContext.write(undo: .reset(.keep), operation: "git reset --keep") { try await worktree.reset(to: "HEAD~1", mode: .keep) }
        await tab.model.loader.refresh()
    }

    private var toastUndo: LinkButton? {
        SheetUI.descendants(of: tab.controller.view).lazy.compactMap { $0 as? LinkButton }.first { $0.attributedTitle.string == "Undo" && !$0.isHiddenOrHasHiddenAncestor }
    }

    func testMenuTurnsSectionsOnAndOff() async throws {
        try await open()
        try await waitUntil { self.tab.model.state.size.bytes != nil }
        window.layoutIfNeeded()
        XCTAssertTrue(tab.statusBarText("commitsAndSize").contains(" · "), tab.statusBarText("commitsAndSize"))
        XCTAssertEqual(tab.statusBarText("loadTimes"), "")
        XCTAssertEqual(tab.controller.statusBarMenu().joined().filter(\.isChecked).map(\.plainTitle), ["Git command", "Commits and size"])

        try toggle("Load times")
        try toggle("Commits and size")
        window.layoutIfNeeded()
        XCTAssertTrue(tab.statusBarText("loadTimes").contains("loaded in"))
        XCTAssertEqual(tab.statusBarText("commitsAndSize"), "")
        XCTAssertEqual(tab.controller.statusBarMenu().joined().filter(\.isChecked).map(\.plainTitle), ["Git command", "Load times"])
    }

    func testTheViewMenuBringsTheHiddenBarBack() async throws {
        try await open()
        try toggle("Hide status bar")
        XCTAssertTrue(tab.controller.statusBar.isHidden)
        XCTAssertFalse(tab.controller.checkedCommands.contains(CommandSpec.toggleStatusBar.id))
        guard case .run(let show)? = tab.controller.allCommands().first(where: { $0.id == CommandSpec.toggleStatusBar.id })?.action else { return XCTFail("no command") }
        show()
        XCTAssertFalse(tab.controller.statusBar.isHidden)
        XCTAssertTrue(tab.controller.checkedCommands.contains(CommandSpec.toggleStatusBar.id))
    }

    func testNoSizeIsReadWhileItIsHidden() async throws {
        try await open { $0.statusBarSections = [.gitCommand] }
        await tab.model.loader.refresh()
        var reads = await sizeReads()
        XCTAssertEqual(reads, 0, "the section is off")

        tab.context.settings.showsStatusBar = false
        try toggle("Commits and size")
        await tab.model.loader.refresh()
        reads = await sizeReads()
        XCTAssertEqual(reads, 0, "the bar is off")

        tab.context.settings.showsStatusBar = true
        try await waitUntil { self.tab.model.state.size.bytes != nil }
        reads = await sizeReads()
        XCTAssertEqual(reads, 1)
    }

    /// The rows run on underneath the bar, so jumping to the oldest commit has to bring it clear of the bar and its fade.
    func testTheLastCommitComesClearOfTheBar() async throws {
        fixture = try RepositoryFixture()
        for number in 1...40 { try fixture.repo.git("commit", "--allow-empty", "-m", "Filler \(number)") }
        tab = TabFixture(fixture.repo)
        window = Snapshot.window(for: tab.controller.view, size: CGSize(width: 1200, height: 600), appearance: .aqua)
        try await tab.load()
        window.layoutIfNeeded()
        let history = tab.controller.history
        let table = history.tableView
        let clip = try XCTUnwrap(table.enclosingScrollView?.contentView)
        let last = table.numberOfRows - 1
        func roomBelowLastRow() -> CGFloat { clip.bounds.maxY - table.rect(ofRow: last).maxY }

        history.select(row: last, scroll: true)
        XCTAssertEqual(roomBelowLastRow(), Theme.Window.statusBar + Theme.Window.statusBarFade, accuracy: 1)

        tab.context.settings.showsStatusBar = false
        window.layoutIfNeeded()
        history.select(row: last, scroll: true)
        XCTAssertEqual(roomBelowLastRow(), 0, accuracy: 1)
    }

    func testNarrowBarDropsLoadTimesThenCommitsAndKeepsUndo() async throws {
        let undo = NSButton(title: "Undo", target: nil, action: nil)
        let bar = StatusBarView(undoButton: undo)
        bar.sections = Set(StatusBarSection.allCases)
        bar.size = 2_300_000_000
        var line = StatusLine()
        line.summary = .loaded(commits: 454, lanes: 3, elapsed: .milliseconds(55), refresh: .milliseconds(42))
        line.notes = [.command("git rebase --onto main feature/base feature/topic")]
        bar.line = line
        func shown(width: CGFloat) -> [String] {
            bar.frame = NSRect(x: 0, y: 0, width: width, height: Theme.Window.statusBar)
            bar.needsLayout = true
            bar.layoutSubtreeIfNeeded()
            let visible = bar.subviews.filter { !$0.isHidden }.sorted { $0.frame.minX < $1.frame.minX }
            for (left, right) in zip(visible, visible.dropFirst()) { XCTAssertLessThanOrEqual(left.frame.maxX, right.frame.minX, "overlap at \(width)") }
            XCTAssertLessThanOrEqual(visible.last?.frame.maxX ?? 0, width, "beyond the edge at \(width)")
            return visible.map { $0 === undo ? "undo" : $0.accessibilityIdentifier() }
        }
        XCTAssertEqual(shown(width: 1200), ["statusBar.command", "undo", "statusBar.loadTimes", "statusBar.commitsAndSize"])
        let widths = Array(stride(from: CGFloat(1200), through: 150, by: -10))
        let counts = widths.map { shown(width: $0) }
        XCTAssertTrue(counts.contains(["statusBar.command", "undo", "statusBar.commitsAndSize"]))
        XCTAssertEqual(counts.last, ["statusBar.command", "undo"])
        XCTAssertFalse(counts.contains(["statusBar.command", "undo", "statusBar.loadTimes"]))
        XCTAssertGreaterThan(undo.frame.width, 0)
    }

    func testWithoutTheBarAToastOffersUndo() async throws {
        try await open { $0.showsStatusBar = false }
        XCTAssertTrue(tab.controller.statusBar.isHidden)
        let before = try fixture.repo.objectName("HEAD")
        try await resetOneBack()
        try await waitUntil { self.toastUndo != nil }
        toastUndo?.performClick(nil)
        try? await waitUntil(timeout: .seconds(5)) { (try? self.fixture.repo.objectName("HEAD")) == before }
        XCTAssertEqual(try fixture.repo.objectName("HEAD"), before)
    }

    func testWithTheBarNoToastOffersUndo() async throws {
        try await open()
        try await resetOneBack()
        try await waitUntil { !self.tab.controller.undo.button.isHidden }
        XCTAssertNil(toastUndo)
    }

    /// A fast-forward tells how far it went at the same moment; its toast must not swallow Undo.
    func testUndoReturnsAfterAnotherToast() async throws {
        try await open { $0.showsStatusBar = false }
        try await resetOneBack()
        try await waitUntil { self.toastUndo != nil }
        tab.context.toast.show(RefString(.verbatim("Fast-forwarded")))
        XCTAssertNil(toastUndo)
        try await waitUntil(timeout: .seconds(8)) { self.toastUndo != nil }
    }

    func testWithoutTheBarAFailedReadIsToldOnce() async throws {
        try await open { $0.showsStatusBar = false }
        let failed = GitError(arguments: ["for-each-ref"], exitCode: 128, stderr: "fatal: read failed")
        for _ in 0..<2 { tab.model.loader.onActivity?(.refsFailed(failed)) }
        XCTAssertEqual(tab.prompter.toasts.count, 1, "\(tab.prompter.toasts)")
        tab.model.loader.onActivity?(.historyLoaded(refresh: nil))
        tab.model.loader.onActivity?(.refsFailed(failed))
        XCTAssertEqual(tab.prompter.toasts.count, 2)
    }

    func testAFailedReadShowsWhateverSectionsAreOn() async throws {
        try await open { $0.statusBarSections = [] }
        tab.model.loader.onActivity?(.refsFailed(GitError(arguments: ["for-each-ref"], exitCode: 128, stderr: "fatal: read failed")))
        XCTAssertTrue(tab.statusBarText().hasPrefix("Reading refs failed"), tab.statusBarText())
    }

    func testARunningCommandCountsItsSeconds() async throws {
        let bar = StatusBarView(undoButton: NSButton())
        bar.sections = [.gitCommand]
        let label = try SheetUI.first(NSTextField.self, in: bar)
        bar.showRunning(RunningCommand(line: "git fetch origin", start: .now))
        XCTAssertEqual(label.stringValue, "", "too short to show yet")
        try await waitUntil { label.stringValue == "git fetch origin …" }
        try await waitUntil { label.stringValue.hasPrefix("git fetch origin … 1") }
        bar.showRunning(nil)
        XCTAssertEqual(label.stringValue, "")
    }
}
