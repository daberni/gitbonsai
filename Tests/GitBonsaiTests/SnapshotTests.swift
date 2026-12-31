import GitBonsaiTestSupport
import System
import AppKit
import XCTest
@testable import GitEngine
import Hosting
@testable import GitBonsai
@testable import GitBonsaiCore

/// The main screens rendered off screen in light and dark, against references in `__Snapshots__` (see `Snapshot`).
@MainActor
final class SnapshotTests: XCTestCase {
    private static let size = CGSize(width: 1200, height: 720)
    private static let looks: [(String, NSAppearance.Name)] = [("light", .aqua), ("dark", .darkAqua)]

    /// main with a tag, a feature branch merged back and one ahead, with fixed dates so the SHAs stay the same; `Snapshot` blanks the relative dates.
    /// A copy of a cached build, in a folder with a fixed name: it shows in the sidebar.
    private func repository() throws -> FixtureRepo {
        let copy = try CachedFixture("snapshots", at: Self.folder("gitbonsai-snapshots")) { folder, _ in try Self.build(FixtureRepo(at: folder)) }
        return FixtureRepo(existing: copy.base)
    }

    private static func build(_ repo: FixtureRepo) throws {
        func date(hoursAgo: Int) -> String { "2024-01-01T\(String(format: "%02d", 12 - hoursAgo)):00:00+0000" }
        try repo.write("README.md", "# Bonsai\n")
        _ = try repo.git(["add", "-A"], date: date(hoursAgo: 9))
        _ = try repo.git(["commit", "-q", "-m", "Plant the seed"], date: date(hoursAgo: 9))
        _ = try repo.git(["tag", "v0.1"])
        _ = try repo.git(["checkout", "-q", "-b", "feature/leaves"])
        try repo.write("Leaves.swift", "struct Leaf {\n\tlet color: String\n}\n")
        _ = try repo.git(["add", "-A"], date: date(hoursAgo: 8))
        _ = try repo.git(["commit", "-q", "-m", "Grow the first leaves"], date: date(hoursAgo: 8))
        _ = try repo.git(["checkout", "-q", "main"])
        try repo.write("README.md", "# Bonsai\n\nA small tree.\n")
        _ = try repo.git(["commit", "-q", "-am", "Describe the tree"], date: date(hoursAgo: 7))
        _ = try repo.git(["merge", "-q", "--no-ff", "-m", "Merge feature/leaves", "feature/leaves"], date: date(hoursAgo: 6))
        _ = try repo.git(["checkout", "-q", "feature/leaves"])
        try repo.write("Leaves.swift", "struct Leaf {\n\tlet color: String  \n\tlet size: Int\n}\n")
        _ = try repo.git(["commit", "-q", "-am", "Measure the leaves"], date: date(hoursAgo: 5))
        _ = try repo.git(["checkout", "-q", "main"])
    }

    /// A loaded tab in an off-screen window, with the newest commit selected.
    private func tab(in repo: FixtureRepo, appearance: NSAppearance.Name, size: CGSize = SnapshotTests.size, pullRequests: (any PullRequestSource)? = nil, prepare: (UserDefaults) -> Void = { _ in }) async throws -> (TabFixture, RepositoryViewController, NSWindow) {
        let fixture = TabFixture(repo, pullRequests: pullRequests) { defaults in
            prepare(defaults)
            // The history draws its dates itself. Hide them so the fixed dates do not age between runs.
            defaults.set(["date"], forKey: "hiddenColumns")
        }
        let controller = fixture.controller
        shownTab = controller
        let window = Snapshot.window(for: controller.view, size: size, appearance: appearance)
        if fixture.model.state.history.commitCount == 0 { fixture.model.loader.load() }
        try await waitUntil { !fixture.model.loader.isLoading && fixture.model.state.history.commitCount > 0 }
        // The status bar shows the size as soon as git has told it.
        try await waitUntil { fixture.model.state.size.bytes != nil }
        controller.history.select(row: 0, scroll: true)
        try await settle()
        return (fixture, controller, window)
    }

    /// A fixture folder of this test process; the folder's own name shows in the app, so parallel test processes keep it and differ in the parent.
    private static func folder(_ name: String) -> URL {
        processFolder.appendingPathComponent(name, isDirectory: true)
    }

    private static let processFolder = FileManager.default.temporaryDirectory.appendingPathComponent("gitbonsai-snapshots.\(getpid())", isDirectory: true)

    override func setUp() async throws {
        // The diff overview strip's knob flashes when a file loads; at rest at once, it needs no wait for its fade.
        OverviewRuler.flashesKnob = false
    }

    override func tearDown() async throws {
        OverviewRuler.flashesKnob = true
        try? FileManager.default.removeItem(at: Self.processFolder)
    }

    /// The tab of the test, whose diffs `settle` waits for.
    private var shownTab: RepositoryViewController? {
        didSet { shownView = shownTab?.view }
    }
    /// The view of the test that `settle` watches; the test windows are not ordered in, so the app's window list does not have them.
    private var shownView: NSView?

    /// The views `settle` watches: the test's own and those of windows that are ordered in, such as sheets.
    private var watchedViews: [NSView] {
        [shownView].compactMap { $0 } + NSApp.windows.filter(\.isVisible).compactMap(\.contentView)
    }

    /// A read whose result the snapshot shows is under way: the history, the detail panel, a diff or syntax colours.
    private func isReading() -> Bool {
        if let shownTab {
            let panels = shownTab.detail.model.isBusy || shownTab.comparison?.isBusy == true
            let diffs = shownTab.diff.model.isBusy
            if shownTab.viewModel.loader.isLoading || panels || diffs { return true }
        }
        func busy(_ view: NSView) -> Bool { (view as? TextViewer)?.highlighting?.isBusy == true || view.subviews.contains(where: busy) }
        return watchedViews.contains(where: busy)
    }

    /// Lets loads started by a selection, such as the commit details, a diff and its syntax colours, show: no watched view needs layout or display in `quietTicks` checks in a row, `tick` apart, and no read the snapshot shows is under way (`isReading`).
    /// A load that has not drawn yet after that time shows as a differing snapshot, not as a passing one.
    private func settle() async throws {
        let quietTicks = 4
        let tick = Duration.milliseconds(50)
        let deadline = ContinuousClock.now + .seconds(10)
        func dirty(_ view: NSView) -> Bool { view.needsDisplay || view.needsLayout || view.subviews.contains(where: dirty) }
        var quiet = 0
        while quiet < quietTicks {
            guard ContinuousClock.now < deadline else { return XCTFail("the views kept changing for 10 s") }
            try await Task.sleep(for: tick)
            let views = watchedViews
            let changed = isReading() || views.contains(where: dirty)
            quiet = changed ? 0 : quiet + 1
            // Draw what changed, so the next check sees only what changes after it.
            for view in views {
                view.layoutSubtreeIfNeeded()
                view.displayIfNeeded()
            }
        }
    }

    func testHistoryWithCommitDetails() async throws {
        let repo = try repository()
        for (name, look) in Self.looks {
            let (_, controller, window) = try await tab(in: repo, appearance: look)
            try Snapshot.assert(controller.view, named: "history-\(name)")
            window.close()
        }
    }

    /// Eight branches side by side in a graph column that shows five lanes, scrolled right: avatars of lanes out of view stay pinned in the strip at its right end.
    func testHistoryWithPinnedAvatars() async throws {
        let folder = Self.folder("gitbonsai-snapshots-lanes")
        try? FileManager.default.removeItem(at: folder)
        let repo = try FixtureRepo(at: folder)
        _ = try repo.commit("Plant the seed", date: "2024-01-01T00:00:00+0000")
        for branch in 1...8 {
            _ = try repo.git(["checkout", "-q", "-b", "branch-\(branch)", "main"])
            try repo.write("b\(branch).txt", "\(branch)\n")
            _ = try repo.git(["add", "-A"], date: "2024-01-01T0\(branch):00:00+0000")
            _ = try repo.git(["commit", "-q", "-m", "Grow branch \(branch)"], date: "2024-01-01T0\(branch):00:00+0000")
        }
        _ = try repo.git(["checkout", "-q", "main"])
        for (name, look) in Self.looks {
            let (_, controller, window) = try await tab(in: repo, appearance: look)
            let columns = controller.history.columnsController
            let graph = try XCTUnwrap(columns.columns.layout(in: window.frame.width).graph)
            _ = controller.history.tableView.onGraphScroll?(-2 * Theme.Graph.lane, NSPoint(x: graph.lowerBound + 1, y: 0))
            try await settle()
            try Snapshot.assert(controller.view, named: "history-pinned-avatars-\(name)")
            window.close()
        }
    }

    /// Every section, Undo and a long command, wide and at the window's minimum width, where the sections give way.
    func testStatusBar() async throws {
        for (name, look) in Self.looks {
            for (size, width) in [("wide", Theme.Window.defaultSize.width), ("narrow", Theme.Window.minimumSize.width), ("tight", 420)] {
                let undo = NSButton(title: "Undo", target: nil, action: nil)
                undo.bezelStyle = .accessoryBarAction
                undo.controlSize = .small
                undo.font = Theme.caption
                let bar = StatusBarView(undoButton: undo)
                bar.sections = Set(StatusBarSection.allCases)
                bar.size = 2_300_000_000
                var line = StatusLine()
                line.summary = .loaded(commits: 454, lanes: 3, elapsed: .seconds(1), refresh: .seconds(2))
                line.notes = [.completed("git rebase --onto main feature/base feature/a-topic-with-a-long-name", elapsed: .seconds(3))]
                bar.line = line
                // The bar draws only its texts; in a tab the history or the window's ground lies behind them.
                let ground = FillView(color: Theme.surface0)
                ground.addConstrainedSubviews([bar])
                bar.pinEdges(to: ground)
                let window = Snapshot.window(for: ground, size: CGSize(width: width, height: Theme.Window.statusBar), appearance: look)
                try Snapshot.assert(ground, named: "status-bar-\(size)-\(name)")
                window.close()
            }
        }
    }

    func testHistoryRunsUnderTheStatusBar() async throws {
        let repo = try repository()
        for number in 1...30 { _ = try repo.git(["commit", "-q", "--allow-empty", "-m", "Water the tree \(number)"], date: "2024-01-02T00:00:\(String(format: "%02d", number))+0000") }
        for (name, look) in Self.looks {
            let (_, controller, window) = try await tab(in: repo, appearance: look, size: Theme.Window.minimumSize)
            try Snapshot.assert(controller.view, named: "history-under-status-bar-\(name)")
            window.close()
        }
    }

    func testDiffOfACommit() async throws {
        let repo = try repository()
        for (name, look) in Self.looks {
            let (fixture, controller, window) = try await tab(in: repo, appearance: look)
            let head = try XCTUnwrap(fixture.model.state.history.commits.first)
            controller.openFile(FileSelection(path: "Leaves.swift", originalPath: nil, source: .commit(head)))
            try await settle()
            // Syntax colours come in off the main thread; under load they can take longer than the settle.
            try await waitUntil { controller.diff.file?.style.syntax != nil }
            try Snapshot.assert(controller.view, named: "diff-\(name)")
            window.close()
        }
    }

    /// The file typed into in place of its diff: with the caret in the line the diff showed, then with an edit that is not saved, and in the narrowest window.
    func testEditingAFile() async throws {
        let repo = try repository()
        try repo.write("Leaves.swift", "struct Leaves {\n    let color = \"red\"\n    // How many there are\n    let count = 12\n}\n")
        for (name, look) in Self.looks {
            let (_, controller, window) = try await tab(in: repo, appearance: look)
            controller.openFile(FileSelection(path: "Leaves.swift", originalPath: nil, source: .unstaged))
            try await settle()
            controller.diff.edit()
            try await waitUntil { controller.diff.editor != nil }
            try await settle()
            let text = try XCTUnwrap(controller.diff.editor).viewer.textView
            // Selecting starts the blinking anew, so every picture has the caret.
            func showCaret() { text.selectionManager.setSelectedRanges(text.selectionManager.textSelections.map(\.range)) }
            showCaret()
            try Snapshot.assert(controller.view, named: "editor-\(name)")
            text.selectionManager.setSelectedRange((text.string as NSString).range(of: "12"))
            text.insertText("144")
            try await settle()
            showCaret()
            try Snapshot.assert(controller.view, named: "editor-unsaved-\(name)")
            window.setContentSize(Theme.Window.minimumSize)
            try await settle()
            showCaret()
            try Snapshot.assert(controller.view, named: "editor-narrow-\(name)")
            window.close()
        }
    }

    /// A merge stopped on conflicts in two files, with a staged and an unstaged file beside them: the banner counts the conflicts and the working directory lists them first.
    func testOperationBannerWithConflicts() async throws {
        let folder = Self.folder("gitbonsai-snapshots-banner")
        try? FileManager.default.removeItem(at: folder)
        let repo = try FixtureRepo(at: folder)
        let date = "2024-01-01T08:00:00+0000"
        try repo.write("Leaves.swift", "let color = \"green\"\n")
        try repo.write("Roots.swift", "let depth = 1\n")
        _ = try repo.git(["add", "-A"], date: date)
        _ = try repo.git(["commit", "-q", "-m", "Plant the seed"], date: date)
        _ = try repo.git(["checkout", "-q", "-b", "feature/leaves"])
        try repo.write("Leaves.swift", "let color = \"red\"\n")
        try repo.write("Roots.swift", "let depth = 2\n")
        _ = try repo.git(["commit", "-q", "-am", "Grow red and deep"], date: date)
        _ = try repo.git(["checkout", "-q", "main"])
        try repo.write("Leaves.swift", "let color = \"gold\"\n")
        try repo.write("Roots.swift", "let depth = 3\n")
        _ = try repo.git(["commit", "-q", "-am", "Grow gold and deeper"], date: date)
        _ = try? repo.git(["merge", "feature/leaves"], date: date)
        try repo.write("Bark.swift", "let rough = true\n")
        _ = try repo.git(["add", "Bark.swift"])
        try repo.write("Moss.swift", "let damp = true\n")
        for (name, look) in Self.looks {
            let (_, controller, window) = try await tab(in: repo, appearance: look)
            controller.showWorkingDirectory()
            try await settle()
            try Snapshot.assert(controller.view, named: "banner-conflicts-\(name)")
            window.close()
        }
    }

    /// A rebase of a long branch onto another long one in a narrow history column: the names give way first, then the state shortens its wording.
    func testOperationBannerWithLongNamesInANarrowColumn() async throws {
        let folder = Self.folder("gitbonsai-snapshots-banner-narrow")
        try? FileManager.default.removeItem(at: folder)
        let repo = try FixtureRepo(at: folder)
        let date = "2024-01-01T08:00:00+0000"
        let feature = "feature/grow-the-leaves-in-autumn-colours"
        let base = "release/spring-planting-season-2024"
        try repo.write("Leaves.swift", "let color = \"green\"\n")
        _ = try repo.git(["add", "-A"], date: date)
        _ = try repo.git(["commit", "-q", "-m", "Plant the seed"], date: date)
        _ = try repo.git(["checkout", "-q", "-b", base])
        try repo.write("Leaves.swift", "let color = \"gold\"\n")
        _ = try repo.git(["commit", "-q", "-am", "Colour the leaves gold"], date: date)
        _ = try repo.git(["checkout", "-q", "-b", feature, "main"])
        try repo.write("Leaves.swift", "let color = \"red\"\n")
        _ = try repo.git(["commit", "-q", "-am", "Colour the leaves red"], date: date)
        _ = try? repo.git(["rebase", base], date: date)
        for (name, look) in Self.looks {
            let (_, controller, window) = try await tab(in: repo, appearance: look, size: NSSize(width: 1200, height: 400))
            try await settle()
            try Snapshot.assert(controller.view, named: "banner-narrow-\(name)")
            window.close()
        }
    }

    /// The selected newest commit with more labels than one line holds, expanded: a card with one pill per line on the neutral ground, over the selection.
    func testExpandedRefPills() async throws {
        let repo = try repository()
        for branch in ["feature/login-redesign", "feature/payment-retry", "bugfix/crash-on-start", "release/2.4", "experiment/new-graph-layout"] {
            _ = try repo.git(["branch", branch, "feature/leaves"])
        }
        for tag in ["v2.3.0", "v2.3.1", "v2.4.0-beta"] {
            _ = try repo.git(["tag", tag, "feature/leaves"])
        }
        for (name, look) in Self.looks {
            let (_, controller, window) = try await tab(in: repo, appearance: look)
            controller.history.refOverlay.open(0)
            XCTAssertNotNil(controller.history.refOverlay.shownRow)
            try Snapshot.assert(controller.view, named: "history-expanded-pills-\(name)")
            window.close()
        }
    }

    /// The conflict view in the history pane on a file whose conflict changed different words of one line: the bar offers the wand beside "Resolve…".
    func testConflictViewBarWithSimpleConflict() async throws {
        let folder = Self.folder("gitbonsai-snapshots-conflict-simple")
        try? FileManager.default.removeItem(at: folder)
        let repo = try FixtureRepo(at: folder)
        let date = "2024-01-01T08:00:00+0000"
        try repo.write("Leaves.swift", "let leaf = Leaf(color: \"green\", size: 1)\n")
        _ = try repo.git(["add", "-A"], date: date)
        _ = try repo.git(["commit", "-q", "-m", "Plant the seed"], date: date)
        _ = try repo.git(["checkout", "-q", "-b", "feature/leaves"])
        try repo.write("Leaves.swift", "let leaf = Leaf(color: \"red\", size: 1)\n")
        _ = try repo.git(["commit", "-q", "-am", "Colour the leaves red"], date: date)
        _ = try repo.git(["checkout", "-q", "main"])
        try repo.write("Leaves.swift", "let leaf = Leaf(color: \"green\", size: 2)\n")
        _ = try repo.git(["commit", "-q", "-am", "Grow the leaves"], date: date)
        _ = try repo.git(["checkout", "-q", "feature/leaves"])
        _ = try? repo.git(["rebase", "main"], date: date)
        for (name, look) in Self.looks {
            let (_, controller, window) = try await tab(in: repo, appearance: look)
            controller.showConflict("Leaves.swift")
            let wand = controller.conflicts.header.mergeWords
            // The header answers before the conflict view replaces the history in the pane.
            try await waitUntil { wand.isEnabled && !wand.isHidden && controller.conflicts.view.window != nil }
            try await settle()
            try Snapshot.assert(controller.view, named: "conflict-simple-\(name)")
            window.close()
        }
    }

    /// The conflict bar's way forward in each state: one split button titled "Resolve…" while conflicts are open and "Mark resolved" once all are decided, only Keep File and Delete File in its menu for a file one side deleted.
    func testConflictBarStates() async throws {
        let folder = Self.folder("gitbonsai-snapshots-conflict-bar")
        try? FileManager.default.removeItem(at: folder)
        let repo = try FixtureRepo(at: folder)
        let date = "2024-01-01T08:00:00+0000"
        try repo.write("Leaves.swift", "let color = \"green\"\n")
        try repo.write("config.txt", "retries = 3\n")
        _ = try repo.git(["add", "-A"], date: date)
        _ = try repo.git(["commit", "-q", "-m", "Plant the seed"], date: date)
        _ = try repo.git(["checkout", "-q", "-b", "feature/leaves"])
        try repo.write("Leaves.swift", "let color = \"red\"\n")
        _ = try repo.git(["rm", "-q", "config.txt"])
        _ = try repo.git(["commit", "-q", "-am", "Colour the leaves red"], date: date)
        _ = try repo.git(["checkout", "-q", "main"])
        try repo.write("Leaves.swift", "let color = \"gold\"\n")
        try repo.write("config.txt", "retries = 5\n")
        _ = try repo.git(["commit", "-q", "-am", "Colour the leaves gold"], date: date)
        _ = try? repo.git(["merge", "feature/leaves"], date: date)
        for (name, look) in Self.looks {
            let (_, controller, window) = try await tab(in: repo, appearance: look)
            let header = controller.conflicts.header
            controller.showConflict("Leaves.swift")
            try await waitUntil { controller.conflicts.session != nil && controller.historyPane.current === controller.conflicts.view }
            try await settle()
            XCTAssertFalse(header.resolve.isHidden)
            XCTAssertTrue(header.markResolved.isHidden)
            try Snapshot.assert(controller.view, named: "conflictBar-open-\(name)")
            XCTAssertEqual(header.resolve.menu.items.map(\.title), ["Open in three Columns", "Mark resolved", "Mark resolved, ignoring Conflicts"])
            let size = try XCTUnwrap(window.contentView?.frame.size)
            window.setContentSize(NSSize(width: 900, height: size.height))
            try await settle()
            XCTAssertFalse(header.resolve.isHidden)
            try Snapshot.assert(controller.view, named: "conflictBar-open-narrow-\(name)")
            window.setContentSize(NSSize(width: 1600, height: size.height))
            try await settle()
            try Snapshot.assert(controller.view, named: "conflictBar-open-wide-\(name)")
            window.setContentSize(size)
            controller.conflicts.session?.take(.ours, at: 0)
            try await settle()
            XCTAssertTrue(header.markResolved.isHidden)
            XCTAssertEqual(header.resolve.title, "Mark resolved")
            try Snapshot.assert(controller.view, named: "conflictBar-decided-\(name)")
            controller.showConflict("config.txt")
            try await waitUntil { controller.conflicts.conflict?.path == "config.txt" }
            try await settle()
            XCTAssertFalse(header.resolve.isHidden)
            XCTAssertTrue(header.markResolved.isHidden)
            XCTAssertEqual(header.resolve.menu.items.map(\.title), ["Keep File", "Delete File"])
            XCTAssertEqual(controller.conflicts.header.subviews.flatMap(\.subviews).compactMap { $0 as? BadgeView }.first?.toolTip, "main changed the file, feature/leaves deleted it.")
            try Snapshot.assert(controller.view, named: "conflictBar-deleted-\(name)")
            window.close()
        }
    }

    /// A merge with one file resolved on disk and one open conflict: the list tells them apart, the conflict view shows the resolution to stage, and the banner leads on once no conflict is open.
    func testResolvedConflict() async throws {
        let folder = Self.folder("gitbonsai-snapshots-resolved")
        try? FileManager.default.removeItem(at: folder)
        let repo = try FixtureRepo(at: folder)
        try StoppedMergeFixture.make(in: repo, conflicts: ["Leaves.txt", "Roots.txt"])
        try repo.write("Leaves.txt", StoppedMergeFixture.resolution)
        for (name, look) in Self.looks {
            let (_, controller, window) = try await tab(in: repo, appearance: look)
            controller.showConflict("Leaves.txt")
            try await waitUntil { controller.historyPane.current === controller.conflicts.view }
            try await settle()
            try Snapshot.assert(controller.view, named: "resolvedConflict-\(name)")
            window.close()
        }
        try repo.git("checkout", "--ours", "Roots.txt")
        try repo.git("add", "Roots.txt")
        let (_, controller, window) = try await tab(in: repo, appearance: Self.looks[0].1)
        controller.showWorkingDirectory()
        window.setContentSize(NSSize(width: 900, height: Self.size.height))
        try await settle()
        try Snapshot.assert(controller.view, named: "resolvedConflict-allResolved")
        window.close()
    }

    /// The "Create Tag" form as the commit menu opens it, filled in.
    /// The command bar over the conflict view of a rebase that stopped: it opens below the operation banner, as it opens below the history header, never under the window's title bar.
    func testCommandBarOverConflictView() async throws {
        let folder = Self.folder("gitbonsai-snapshots-conflict")
        try? FileManager.default.removeItem(at: folder)
        let repo = try FixtureRepo(at: folder)
        let date = "2024-01-01T08:00:00+0000"
        try repo.write("Leaves.swift", "let color = \"green\"\n")
        _ = try repo.git(["add", "-A"], date: date)
        _ = try repo.git(["commit", "-q", "-m", "Plant the seed"], date: date)
        _ = try repo.git(["checkout", "-q", "-b", "feature/leaves"])
        try repo.write("Leaves.swift", "let color = \"red\"\n")
        _ = try repo.git(["commit", "-q", "-am", "Colour the leaves red"], date: date)
        _ = try repo.git(["checkout", "-q", "main"])
        try repo.write("Leaves.swift", "let color = \"gold\"\n")
        _ = try repo.git(["commit", "-q", "-am", "Colour the leaves gold"], date: date)
        _ = try repo.git(["checkout", "-q", "feature/leaves"])
        _ = try? repo.git(["rebase", "main"], date: date)
        for (name, look) in Self.looks {
            let (fixture, controller, window) = try await tab(in: repo, appearance: look)
            controller.showConflict("Leaves.swift")
            try await waitUntil { controller.historyPane.current === controller.conflicts.view }
            try await settle()
            let bar = CommandBarController(persistence: fixture.context.app.persistence)
            bar.open(in: window, commands: [Command(id: "probe", title: .verbatim("Open in Editor"), icon: .code, subtitle: "repo · Visual Studio Code", action: .run {})])
            let panel = try XCTUnwrap(window.contentView?.subviews.compactMap { ($0 as? CommandBarOverlay)?.panel }.first)
            window.contentView?.layoutSubtreeIfNeeded()
            let paneTop = controller.historyPane.convert(controller.historyPane.bounds, to: nil).maxY
            let panelTop = panel.convert(panel.bounds, to: nil).maxY
            XCTAssertLessThan(panelTop, paneTop, "The command bar must open inside the history column, below toolbar and banner")
            try Snapshot.assert(controller.view, named: "commandBar-conflict-\(name)")
            bar.close()
            window.close()
        }
    }

    /// The history window of a file renamed on the way, with uncommitted changes: the diff of the rename, and the working tree with its blame, wide and at its smallest.
    func testFileHistoryWindow() async throws {
        let folder = Self.folder("gitbonsai-snapshots-file-history")
        try? FileManager.default.removeItem(at: folder)
        let repo = try FixtureRepo(at: folder)
        let head = "struct Leaves {\n    let color = \"green\"\n"
        let tail = "    let shape = \"oval\"\n    let veins = true\n\n    func fall() {}\n}\n"
        try repo.write("Leaf.swift", head + tail)
        _ = try repo.git(["add", "-A"], date: "2024-01-01T08:00:00+0000")
        _ = try repo.git(["commit", "-q", "-m", "Plant the seed"], date: "2024-01-01T08:00:00+0000")
        _ = try repo.git(["mv", "Leaf.swift", "Leaves.swift"])
        try repo.write("Leaves.swift", head + "    let count = 3\n" + tail)
        _ = try repo.git(["commit", "-q", "-am", "Count the leaves"], date: "2024-02-01T08:00:00+0000")
        try repo.write("Leaves.swift", head + "    let count = 5\n" + tail)
        for (name, look) in Self.looks {
            let (_, controller, window) = try await tab(in: repo, appearance: look)
            let file = FileSelection(path: "Leaves.swift", originalPath: nil, source: .unstaged)
            let start = try XCTUnwrap(FileHistoryModel.Start(file, status: controller.viewModel.state.status))
            controller.fileHistory.open(start, blames: true)
            let history = try XCTUnwrap(controller.fileHistory.windows.first)
            let shown = try XCTUnwrap(history.window)
            shown.appearance = NSAppearance(named: look)
            shown.setContentSize(NSSize(width: 1200, height: 420))
            try await waitUntil { history.diff.blame.shown != nil && !history.diff.model.isBusy }
            try await settle()
            try Snapshot.assert(sheet: shown, named: "fileHistory-blame-\(name)")
            shown.setContentSize(Theme.FileHistory.windowMinimumSize)
            try await settle()
            try Snapshot.assert(sheet: shown, named: "fileHistory-blame-narrow-\(name)")
            shown.setContentSize(NSSize(width: 1200, height: 420))
            history.diff.switchMode(to: .file, of: history.diff.files[0])
            try SheetUI.first(FileHistoryListView.self, in: XCTUnwrap(shown.contentView)).moveSelection(by: 1)
            try await waitUntil { !history.diff.model.isBusy }
            try await settle()
            try Snapshot.assert(sheet: shown, named: "fileHistory-rename-\(name)")
            shown.close()
            XCTAssertTrue(controller.fileHistory.windows.isEmpty)
            window.close()
        }
    }

    /// The merge window of a file with a non-conflicting change and two conflicts: ours taken in the first and theirs added below it, the second still open; bands lead from each side to the result.
    func testMergeWindow() async throws {
        let folder = Self.folder("gitbonsai-snapshots-merge")
        try? FileManager.default.removeItem(at: folder)
        let repo = try FixtureRepo(at: folder)
        let date = "2024-01-01T08:00:00+0000"
        try repo.write("Leaves.swift", "struct Leaves {\n    let color = \"green\"\n    let count = 3\n\n    func fall() {}\n\n    let shape = \"oval\"\n}\n")
        _ = try repo.git(["add", "-A"], date: date)
        _ = try repo.git(["commit", "-q", "-m", "Plant the seed"], date: date)
        _ = try repo.git(["checkout", "-q", "-b", "feature/leaves"])
        try repo.write("Leaves.swift", "struct Leaves {\n    let color = \"red\"\n    let count = 3\n\n    func fall() { print(\"down\") }\n\n    let shape = \"round\"\n    let veins = true\n}\n")
        _ = try repo.git(["commit", "-q", "-am", "Colour the leaves red"], date: date)
        _ = try repo.git(["checkout", "-q", "main"])
        try repo.write("Leaves.swift", "struct Leaves {\n    let color = \"gold\"\n    let count = 3\n\n    func fall() {}\n\n    let shape = \"pointed\"\n}\n")
        _ = try repo.git(["commit", "-q", "-am", "Colour the leaves gold"], date: date)
        _ = try? repo.git(["merge", "feature/leaves"], date: date)
        for (name, look) in Self.looks {
            let (_, controller, window) = try await tab(in: repo, appearance: look)
            controller.showConflict("Leaves.swift")
            try await waitUntil { controller.conflicts.session != nil }
            let session = try XCTUnwrap(controller.conflicts.session)
            session.update { resolution in
                resolution.take(.ours, at: 0)
                resolution.take(.theirs, at: 0)
            }
            controller.conflicts.header.onOpenWindow?()
            let merge = try XCTUnwrap(shownMergeWindow?.window)
            merge.appearance = NSAppearance(named: look)
            merge.setContentSize(NSSize(width: 1200, height: 420))
            try await settle()
            try Snapshot.assert(sheet: merge, named: "mergeWindow-\(name)")
            // At its smallest the result keeps its own backdrop between the dimmed sides.
            merge.setContentSize(Theme.Conflict.windowMinimumSize)
            try await settle()
            try Snapshot.assert(sheet: merge, named: "mergeWindow-narrow-\(name)")
            merge.close()
            window.close()
        }
    }

    /// The merge window where ours deleted two lines and theirs two others, both taken: each side shows the removed lines as its diff against the base, the result holds none of them.
    func testMergeWindowDeletions() async throws {
        let folder = Self.folder("gitbonsai-snapshots-merge-deletions")
        try? FileManager.default.removeItem(at: folder)
        let repo = try FixtureRepo(at: folder)
        let date = "2024-01-01T08:00:00+0000"
        let lines = (1...12).map { "    let line\($0) = \($0)" }
        func file(color: String, dropping dropped: Set<Int>, sixty: Bool = false) -> String {
            let body = lines.enumerated().filter { !dropped.contains($0.offset + 1) }.map { sixty && $0.offset == 5 ? "    let line6 = 60" : $0.element }
            return (["struct Leaves {", "    let color = \"\(color)\""] + body + ["    let shape = \"oval\"", "}"]).joined(separator: "\n") + "\n"
        }
        try repo.write("Leaves.swift", file(color: "green", dropping: []))
        _ = try repo.git(["add", "-A"], date: date)
        _ = try repo.git(["commit", "-q", "-m", "Plant the seed"], date: date)
        _ = try repo.git(["checkout", "-q", "-b", "feature/leaves"])
        try repo.write("Leaves.swift", file(color: "red", dropping: [9, 10]))
        _ = try repo.git(["commit", "-q", "-am", "Drop two lines"], date: date)
        _ = try repo.git(["checkout", "-q", "main"])
        try repo.write("Leaves.swift", file(color: "gold", dropping: [2, 3], sixty: true))
        _ = try repo.git(["commit", "-q", "-am", "Drop two other lines"], date: date)
        _ = try? repo.git(["merge", "feature/leaves"], date: date)
        for (name, look) in Self.looks {
            let (_, controller, window) = try await tab(in: repo, appearance: look)
            controller.showConflict("Leaves.swift")
            try await waitUntil { controller.conflicts.session != nil }
            controller.conflicts.header.onOpenWindow?()
            let merge = try XCTUnwrap(shownMergeWindow?.window)
            merge.appearance = NSAppearance(named: look)
            merge.setContentSize(NSSize(width: 1200, height: 480))
            try await settle()
            try Snapshot.assert(sheet: merge, named: "mergeWindow-deletions-\(name)")
            merge.close()
            window.close()
        }
    }

    func testCreateTagForm() async throws {
        let repo = try repository()
        for (name, look) in Self.looks {
            let (fixture, _, window) = try await tab(in: repo, appearance: look)
            defer { SheetUI.dismiss(on: window); window.close() }
            fixture.prompter.formParent = window
            try XCTUnwrap(fixture.controller.rowMenu(for: fixture.model.state.history.commits[0].id).entry("Create Tag…")).run()
            let sheet = try await SheetUI.presented(on: window)
            sheet.appearance = NSAppearance(named: look)
            let field = try SheetUI.control(NSTextField.self, identifiedBy: "formSheet.name", in: sheet)
            SheetUI.enter("v0.2", in: field)
            try Snapshot.assert(sheet: sheet, named: "form-createTag-attached-\(name)")
            try SheetUI.control(NSButton.self, identifiedBy: "formSheet.cancel", in: sheet).performClick(nil)
            try await waitUntil { !fixture.prompter.isPresentingSnapshotForm }
        }
    }

    /// Deleting a tag that origin has offers origin, checked, and says the remote deletion has no Undo.
    func testDeleteTagForm() async throws {
        let menus = try RepositoryFixture()
        defer { menus.remove() }
        _ = try menus.repo.git("push", "-q", "origin", "v1")
        for (name, look) in Self.looks {
            let (fixture, _, window) = try await tab(in: menus.repo, appearance: look)
            await fixture.model.loader.reloadRemoteTags()
            try await waitUntil { !fixture.isAskingRemoteTags }
            defer { SheetUI.dismiss(on: window); window.close() }
            fixture.prompter.formParent = window
            let menu = fixture.controller.tagMenu(.tag("v1"))
            try XCTUnwrap(menu.entry("Delete v1…")).run()
            let sheet = try await SheetUI.presented(on: window)
            sheet.appearance = NSAppearance(named: look)
            try Snapshot.assert(sheet: sheet, named: "form-deleteTag-attached-\(name)")
            try SheetUI.control(NSButton.self, identifiedBy: "formSheet.cancel", in: sheet).performClick(nil)
            try await waitUntil { !fixture.prompter.isPresentingSnapshotForm }
        }
    }

    /// The worktree's pill in the title and the checkbox with the branch pill each keep their own line, also with long names; an unmerged branch's loss is named in the info text.
    func testRemoveWorktreeForm() async throws {
        let branch = Ref.localBranch("codex/engineering-docs-domain-with-a-much-longer-branch-name")
        for (name, look) in Self.looks {
            let info = LocalizedStringResource("worktree.remove.unmergedInfo", defaultValue: "Deleting the branch as well loses \(3) commits that are on no other branch.", bundle: .module)
            let form = FormSheet(title: LocalizedStringResource("worktree.remove.title", defaultValue: "Remove \(Pill.worktree("engineering-docs-domain-with-a-much-longer-folder-name").marked)?", bundle: .module), info: info, confirm: LocalizedStringResource("common.remove", defaultValue: "Remove", bundle: .module), isDestructive: true)
            form.addCheckbox(LocalizedStringResource("worktree.remove.deleteBranch", defaultValue: "Also delete branch \(branch.pill)", bundle: .module), checked: true)
            try await snapshot(form, appearance: look, named: "form-removeWorktree-attached-\(name)")
        }
    }

    /// A long squash message opens at its first line, inset from the border, in a box that grows to its limit and scrolls.
    func testSquashForm() async throws {
        let paragraph = "Nothing follows the parent links in the title line any more, so they sit in the same place for commits, merges, stashes and the working directory."
        let message = "Keep the parent links at the right end of the title line\n\n" + Array(repeating: paragraph, count: 4).joined(separator: "\n\n")
        for (name, look) in Self.looks {
            let form = FormSheet(title: LocalizedStringResource("rebase.squash.sheet.title", defaultValue: "Squash \(2) Commits", bundle: .module), confirm: LocalizedStringResource("rebase.squash.sheet.confirm", defaultValue: "Squash", bundle: .module))
            form.addMessage(label: LocalizedStringResource("rebase.squash.sheet.message", defaultValue: "Message", bundle: .module), value: message)
            try await snapshot(form, appearance: look, named: "form-squash-attached-\(name)")
        }
    }

    /// The interactive rebase sheet opens on git's own list: with `rebase.autoSquash` the `fixup!`, `squash!` and `amend!` commits sit under their targets.
    func testInteractiveRebaseSheetWithGitsAutosquashedList() async throws {
        let folder = Self.folder("gitbonsai-snapshots-rebase-sheet")
        try? FileManager.default.removeItem(at: folder)
        let repo = try FixtureRepo(at: folder)
        defer { repo.remove() }
        let date = "2024-01-01T08:00:00+0000"
        for (message, file) in [("Initial layout", "base"), ("Add parser", "parser"), ("Add renderer", "renderer"), ("fixup! Add parser", "parser"), ("Add exporter", "exporter"), ("squash! Add renderer\n\nCache glyphs", "renderer"), ("amend! Add exporter\n\nAdd exporter with PNG output", "exporter")] {
            try repo.write("\(file).txt", message + "\n")
            _ = try repo.git(["add", "-A"], date: date)
            _ = try repo.git(["commit", "-q", "-m", message], date: date)
            if message == "fixup! Add parser" { _ = try repo.git(["branch", "lower"]) }
        }
        _ = try repo.git(["config", "rebase.autoSquash", "true"])
        _ = try repo.git(["config", "rebase.updateRefs", "true"])
        let worktree = Worktree(path: FilePath(repo.path), head: nil, isMain: true, repository: Repository(commonDirectory: FilePath(repo.path + "/.git")))
        let base = try repo.objectName("HEAD~6")
        for (name, look) in Self.looks {
            let range = try await worktree.rebaseRange(from: base, onto: base)
            let planned = try await worktree.beginPlannedRebase(from: base, onto: base, targetRef: nil)
            let read = await worktree.repository.readCommit(base.revision)
            let target = try XCTUnwrap(read)
            let branches = await InteractiveRebaseUseCase.stackedBranches(in: range, of: planned, worktree: worktree)
            let model = InteractiveRebaseUseCase.Model(branch: .localBranch("main"), range: range, target: target, namedRef: nil, branches: branches, published: 0, upstream: nil, planned: planned, squashed: nil)
            let sheet = InteractiveRebaseSheet(model: model, columnStore: ColumnStore(persistence: Persistence(defaults: UserDefaults(suiteName: "gitbonsai-snapshots-rebase-sheet.\(getpid())")!)))
            let parent = Snapshot.window(for: NSView(), size: Theme.Window.defaultSize, appearance: look)
            let presentation = Task { await sheet.run(on: parent) }
            let window = try await SheetUI.presented(on: parent)
            window.appearance = NSAppearance(named: look)
            try await settle()
            try Snapshot.assert(sheet: window, named: "interactiveRebase-autosquash-\(name)")
            SheetUI.dismiss(on: parent)
            _ = await presentation.value
            parent.close()
            try await worktree.cancelPlannedRebase()
        }
    }

    private func snapshot(_ form: FormSheet, appearance: NSAppearance.Name, named name: String) async throws {
        let parent = Snapshot.window(for: NSView(), size: Theme.Window.defaultSize, appearance: appearance)
        defer { SheetUI.dismiss(on: parent); parent.close() }
        let presentation = Task { await form.run(on: parent) }
        let sheet = try await SheetUI.presented(on: parent)
        sheet.appearance = NSAppearance(named: appearance)
        try Snapshot.assert(sheet: sheet, named: name)
        try SheetUI.control(NSButton.self, identifiedBy: "formSheet.cancel", in: sheet).performClick(nil)
        _ = await presentation.value
    }

    /// A confirmation with long names keeps each pill on one line, cut in the middle: the remote and first folders at the start, the branch name at the end, the worktree path under `~`.
    func testLongNameConfirmation() throws {
        let worktree = NSHomeDirectory() + "/.agents/worktrees/timr-backend/bugfix/TIMR-12868-delegate-voter-security-checks"
        for (name, look) in Self.looks {
            let alert = DialogSheet(title: RefString(LocalizedStringResource("branch.deleteWithWorktree.title", defaultValue: "Delete Branch and Worktree?", bundle: .module)), names: RefString(marked: Pill(text: "origin/feature/TIMR-12584-replace-mysql-only-longtext-columndefinitions-with-portable-jdbctypecode-mapping", kind: .remoteBranch).marked + " " + Pill.worktree(worktree).marked))
            alert.addButton("Delete Worktree and Branch")
            alert.addButton("Cancel")
            alert.window.appearance = NSAppearance(named: look)
            alert.layout()
            try Snapshot.assert(sheet: alert.window, named: "confirm-longNames-\(name)")
        }
    }

    /// Discarding lines of a deeply nested file names it in one pill, cut in the middle so the file name stays whole.
    func testDiscardLinesConfirmationWithLongPath() throws {
        let path = "management/src/main/java/com/troii/timr/management/repository/FeatureModuleConfigurationFeatureModuleAssociationRepositoryCustomImpl.java"
        for (name, look) in Self.looks {
            let alert = DialogSheet(title: RefString(verbatim: "Discard selected Lines?"), names: RefString(Pill.path(path)), info: RefString(verbatim: "The selected lines return to their state in the index. This cannot be undone."))
            alert.addButton("Discard")
            alert.addButton("Cancel")
            alert.window.appearance = NSAppearance(named: look)
            alert.layout()
            try Snapshot.assert(sheet: alert.window, named: "confirm-discardLines-longPath-\(name)")
        }
    }

    /// The rejected push: three native buttons side by side, the destructive one in the middle, and git's output.
    func testFailureSheet() async throws {
        for (name, look) in Self.looks {
            let question = Confirmation<Bool>(title: RefString(verbatim: "Push rejected"), info: RefString(verbatim: "The remote has commits that main does not have."), buttons: [.init(title: "Pull & Push", choice: true), .init(title: "Force Push", choice: false, isDestructive: true), .cancel])
            let sheet = DialogSheet(question, kind: .failure)
            sheet.addDetails("! [rejected]        main -> main (fetch first)\nerror: failed to push some refs", pasteboard: Pasteboard(pasteboard: NSPasteboard(name: NSPasteboard.Name("snapshots"))))
            let parent = Snapshot.window(for: NSView(), size: Theme.Window.defaultSize, appearance: look)
            defer {
                SheetUI.dismiss(on: parent)
                parent.close()
            }
            let presentation = Task { await sheet.run(on: parent) }
            let window = try await SheetUI.presented(on: parent)
            window.appearance = NSAppearance(named: look)
            let disclosure = try SheetUI.control(NSButton.self, identifiedBy: "failure.output", in: window)
            disclosure.performClick(nil)
            XCTAssertTrue(disclosure.isAccessibilityExpanded())
            try Snapshot.assert(sheet: window, named: "failure-\(name)")
            SheetUI.dismiss(on: parent)
            _ = await presentation.value
        }
    }

    /// A saved tab whose folder is gone, and one with a broken configuration and a path longer than the text column.
    func testTabThatCouldNotBeOpened() throws {
        let long = FilePath("/Volumes/Archive/customers/a-rather-long-customer-name/projects/2026/garden-planner")
        let broken = GitError(arguments: ["rev-parse"], exitCode: 128, stderr: "fatal: bad config line 1 in file \(long)/.git/config")
        for (name, look) in Self.looks {
            for (kind, error, folder) in [("missing", MissingWorkingDirectory(path: "/Volumes/Archive/garden") as any Error, FilePath("/Volumes/Archive/garden")), ("broken", broken, long)] {
                let bar = TabBarView(frame: CGRect(x: 0, y: 500 - TabBarView.height, width: 800, height: TabBarView.height))
                bar.items = [.init(title: "bonsai", toolTip: nil), .init(title: folder.name, toolTip: nil, hasFailed: true), .init(title: "roots", toolTip: nil, hasFailed: true)]
                bar.activeIndex = 1
                let placeholder = EmptyStateView(frame: CGRect(x: 0, y: 0, width: 800, height: 500 - TabBarView.height))
                placeholder.show(RepositoryOpener.placeholder(for: error, folder: folder))
                let view = NSView(frame: CGRect(x: 0, y: 0, width: 800, height: 500))
                view.addSubview(bar)
                view.addSubview(placeholder)
                let window = Snapshot.window(for: view, size: view.frame.size, appearance: look)
                try Snapshot.assert(view, named: "tab-unopened-\(kind)-\(name)")
                window.close()
            }
        }
    }

    /// What "Export diagnostics…" asks before it writes the zip.
    func testDiagnosticsSheet() async throws {
        for (name, look) in Self.looks {
            let parent = Snapshot.window(for: NSView(), size: Theme.Window.defaultSize, appearance: look)
            defer {
                SheetUI.dismiss(on: parent)
                parent.close()
            }
            let presentation = Task { await DiagnosticsSheet().run(on: parent) }
            let window = try await SheetUI.presented(on: parent)
            window.appearance = NSAppearance(named: look)
            try await settle()
            try Snapshot.assert(sheet: window, named: "diagnostics-\(name)")
            SheetUI.dismiss(on: parent)
            _ = await presentation.value
        }
    }

    /// A changed SVG as images and as its text: the image toggle keeps its trailing edge when the text mode brings in the diff modes and options.
    func testSVGDiffInBothModes() async throws {
        let repo = try repository()
        func svg(_ fill: String) -> String { "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"64\" height=\"64\">\n  <circle cx=\"32\" cy=\"32\" r=\"24\" fill=\"\(fill)\"/>\n</svg>\n" }
        try repo.write("leaf.svg", svg("green"))
        _ = try repo.git(["add", "-A"], date: "2024-01-01T08:00:00+0000")
        _ = try repo.git(["commit", "-q", "-m", "Draw a leaf"], date: "2024-01-01T08:00:00+0000")
        try repo.write("leaf.svg", svg("olive"))
        _ = try repo.git(["commit", "-q", "-am", "Colour the leaf"], date: "2024-01-01T09:00:00+0000")
        for (name, look) in Self.looks {
            let (fixture, controller, window) = try await tab(in: repo, appearance: look)
            let head = try XCTUnwrap(fixture.model.state.history.commits.first)
            controller.openFile(FileSelection(path: "leaf.svg", originalPath: nil, source: .commit(head)))
            try await waitUntil { controller.diff.text.placeholder(ofFile: 0) is ImageDiffView }
            try await settle()
            let toggle = controller.diff.header.imageModes
            let imageFrame = toggle.convert(toggle.bounds, to: nil)
            try Snapshot.assert(controller.view, named: "diff-svg-image-\(name)")
            for overlay in [ImageDiffMode.swipe, .onionSkin] {
                controller.diff.switchImageMode(to: overlay, of: controller.diff.files[0])
                try await settle()
                try Snapshot.assert(controller.view, named: "diff-svg-\(overlay)-\(name)")
            }
            controller.diff.switchImageMode(to: .text, of: controller.diff.files[0])
            try await settle()
            controller.view.layoutSubtreeIfNeeded()
            XCTAssertFalse(controller.diff.header.modes.isHidden)
            XCTAssertEqual(toggle.convert(toggle.bounds, to: nil).maxX, imageFrame.maxX, "the image toggle moved when switching to the text")
            try Snapshot.assert(controller.view, named: "diff-svg-text-\(name)")
            controller.diff.switchImageMode(to: .sideBySide, of: controller.diff.files[0])
            window.close()
        }
    }

    /// A changed SVG in the "Whole file" mode: its image alone, and its whole text once the image mode is the text.
    func testSVGDiffInWholeFileMode() async throws {
        let repo = try repository()
        func svg(_ fill: String) -> String { "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"64\" height=\"64\">\n  <circle cx=\"32\" cy=\"32\" r=\"24\" fill=\"\(fill)\"/>\n</svg>\n" }
        try repo.write("leaf.svg", svg("green"))
        _ = try repo.git(["add", "-A"], date: "2024-01-01T08:00:00+0000")
        _ = try repo.git(["commit", "-q", "-m", "Draw a leaf"], date: "2024-01-01T08:00:00+0000")
        try repo.write("leaf.svg", svg("olive"))
        for (name, look) in Self.looks {
            let (_, controller, window) = try await tab(in: repo, appearance: look) { DiffPreferences(defaults: $0).mode = .file }
            controller.openFile(FileSelection(path: "leaf.svg", originalPath: nil, source: .unstaged))
            try await waitUntil { controller.diff.text.placeholder(ofFile: 0) is ImageDiffView }
            try await settle()
            try Snapshot.assert(controller.view, named: "whole-file-svg-image-\(name)")
            controller.diff.switchImageMode(to: .text, of: controller.diff.files[0])
            try await settle()
            try Snapshot.assert(controller.view, named: "whole-file-svg-text-\(name)")
            window.close()
        }
    }

    /// A binary file has no lines: the empty state takes their place and keeps its text and drawing between the glass panels.
    func testDiffOfABinaryFile() async throws {
        let repo = try repository()
        try repo.write("seed.bin", "seed\u{0}\u{1}\u{2}\n")
        _ = try repo.git(["add", "-A"], date: "2024-01-01T08:00:00+0000")
        _ = try repo.git(["commit", "-q", "-m", "Store a seed"], date: "2024-01-01T08:00:00+0000")
        for (name, look) in Self.looks {
            let (fixture, controller, window) = try await tab(in: repo, appearance: look)
            let head = try XCTUnwrap(fixture.model.state.history.commits.first)
            controller.openFile(FileSelection(path: "seed.bin", originalPath: nil, source: .commit(head)))
            try await waitUntil { controller.diff.text.placeholder(ofFile: 0) is EmptyStateView }
            try await settle()
            try Snapshot.assert(controller.view, named: "diff-binary-\(name)")
            window.close()
        }
    }

    /// Invisible characters in changed lines: tabs, trailing spaces.
    func testDiffWithInvisibles() async throws {
        let repo = try repository()
        for (name, look) in Self.looks {
            let (fixture, controller, window) = try await tab(in: repo, appearance: look) { DiffPreferences(defaults: $0).options = DiffOptions(showsInvisibles: true) }
            let head = try XCTUnwrap(fixture.model.state.history.commits.first)
            controller.openFile(FileSelection(path: "Leaves.swift", originalPath: nil, source: .commit(head)))
            try await settle()
            // Syntax colours come in off the main thread; under load they can take longer than the settle.
            try await waitUntil { controller.diff.file?.style.syntax != nil }
            try Snapshot.assert(controller.view, named: "diff-invisibles-\(name)")
            window.close()
        }
    }

    /// A hunk of table rows wider than the view, one of them with an emoji that lays its line out a fraction taller: every line below keeps its numbers and wash. The whole file scrolled half a line keeps the top line's wash off the header.
    func testDiffWithLongLines() async throws {
        let repo = try repository()
        let row = { (term: String, note: String) in "| \(term) | " + String(repeating: "\(note) ", count: 40) + "|" }
        let before = (1...10).map { "line \($0)" } + ["| Term | Note |", "|------|------|"] + (1...14).map { row("Old \($0)", $0 == 4 ? "⚠️ conflict — open" : "old note") } + (1...10).map { "tail \($0)" }
        let after = (1...10).map { "line \($0)" } + ["| Term | Note |", "|------|------|"] + (1...16).map { row("New \($0)", $0 == 4 ? "⚠️ conflict — open" : "new note") } + (1...10).map { "tail \($0)" }
        try repo.write("Glossary.md", before.joined(separator: "\n") + "\n")
        _ = try repo.git(["add", "Glossary.md"], date: nil)
        _ = try repo.git(["commit", "-q", "-m", "Add the glossary"], date: "2024-01-01T08:00:00+0000")
        try repo.write("Glossary.md", after.joined(separator: "\n") + "\n")
        for (name, look) in Self.looks {
            let (_, controller, window) = try await tab(in: repo, appearance: look)
            controller.openFile(FileSelection(path: "Glossary.md", originalPath: nil, source: .unstaged))
            try await settle()
            try Snapshot.assert(controller.view, named: "diff-long-lines-\(name)")
            window.close()
        }
        for (name, look) in Self.looks {
            let (_, controller, window) = try await tab(in: repo, appearance: look) { DiffPreferences(defaults: $0).mode = .file }
            controller.openFile(FileSelection(path: "Glossary.md", originalPath: nil, source: .unstaged))
            try await settle()
            let viewer = controller.diff.viewer
            viewer.scrollText(to: 12 * Theme.TextViewer.lineHeight + Theme.TextViewer.lineHeight / 2)
            try await settle()
            try Snapshot.assert(controller.view, named: "whole-file-scrolled-\(name)")
            window.close()
        }
    }

    /// Wrapped lines in the hunks of one file and in several files stacked: spaces, tabs, words longer than a row, wide characters, changed words across rows and a missing newline at the end.
    func testDiffWithWrappedLines() async throws {
        let repo = try repository()
        let words = String(repeating: "wraps at the end of a row and ", count: 9)
        let before = ["short", "\told value\t\(words)", String(repeating: "x", count: 260), "漢字🙂 " + String(repeating: "漢字🙂", count: 50), "same", "last " + words]
        let after = ["short", "\tnew value\t\(words)now", String(repeating: "y", count: 260), "漢字🙂 " + String(repeating: "漢字🙂", count: 60), "same", "last line " + words]
        let files = ["Wrapped.txt", "Wrapped too.txt"]
        for file in files { try repo.write(file, before.joined(separator: "\n") + "\n") }
        _ = try repo.git(["add", "."], date: nil)
        _ = try repo.git(["commit", "-q", "-m", "Add long lines"], date: "2024-01-01T08:00:00+0000")
        for file in files { try repo.write(file, after.joined(separator: "\n")) }
        let selections = files.map { FileSelection(path: $0, originalPath: nil, source: .unstaged) }
        for (name, look) in Self.looks {
            let (_, controller, window) = try await tab(in: repo, appearance: look) { $0.set(true, forKey: "wrapsLines") }
            controller.openFile(selections[0])
            try await settle()
            try Snapshot.assert(controller.view, named: "diff-wrapped-\(name)")
            controller.openFiles(selections)
            try await settle()
            try Snapshot.assert(controller.view, named: "diff-wrapped-stacked-\(name)")
            let text = controller.diff.text
            controller.diff.viewer.scrollText(to: controller.diff.y(ofLine: text.text.starts[1]) + Theme.Diff.headerHeight / 2)
            try await settle()
            try Snapshot.assert(controller.view, named: "diff-stacked-pushed-\(name)")
            window.close()
        }
    }

    /// A diff scrolled into its second hunk, with the hunk's header pinned at the top, and a moment later pushed up by the next one.
    func testDiffWithPinnedHunkHeader() async throws {
        let repo = try repository()
        let lines = (0..<200).map { "let value\($0) = \($0)" }
        try repo.write("Values.swift", lines.joined(separator: "\n") + "\n")
        _ = try repo.git(["add", "Values.swift"], date: nil)
        _ = try repo.git(["commit", "-q", "-m", "Add the values"], date: "2024-01-01T08:00:00+0000")
        let changed = lines.enumerated().map { index, line in (10..<40).contains(index) || (100..<130).contains(index) ? line + " * 2" : line }
        try repo.write("Values.swift", changed.joined(separator: "\n") + "\n")
        for (name, look) in Self.looks {
            let (_, controller, window) = try await tab(in: repo, appearance: look)
            controller.openFile(FileSelection(path: "Values.swift", originalPath: nil, source: .unstaged))
            try await settle()
            let diff = controller.diff
            for (shot, y) in [("pinned", diff.text.offset(ofHunk: 0) + 10 * Theme.TextViewer.lineHeight), ("pushed", diff.y(ofLine: diff.text.text.hunks[1].line) - Theme.Diff.hunkHeight / 2)] {
                diff.viewer.scrollText(to: y)
                try await settle()
                try Snapshot.assert(controller.view, named: "diff-sticky-\(shot)-\(name)")
            }
            window.close()
        }
    }

    /// The dividers over the unchanged lines before, between and after the hunks: collapsed, then partly expanded above the second hunk.
    func testDiffGaps() async throws {
        let repo = try repository()
        let lines = (0..<120).map { "let value\($0) = \($0)" }
        try repo.write("Values.swift", lines.joined(separator: "\n") + "\n")
        _ = try repo.git(["add", "Values.swift"], date: nil)
        _ = try repo.git(["commit", "-q", "-m", "Add the values"], date: "2024-01-01T08:00:00+0000")
        let changed = lines.enumerated().map { index, line in index == 8 || index == 70 || index == 112 ? line + " * 2" : line }
        try repo.write("Values.swift", changed.joined(separator: "\n") + "\n")
        for (name, look) in Self.looks {
            let (_, controller, window) = try await tab(in: repo, appearance: look)
            controller.openFile(FileSelection(path: "Values.swift", originalPath: nil, source: .unstaged))
            try await settle()
            try Snapshot.assert(controller.view, named: "diff-gaps-collapsed-\(name)")
            let diff = controller.diff
            diff.expandGap(1, .up, of: diff.files[0])
            try await waitUntil { diff.file?.gaps.hidden[1] == 35 }
            diff.viewer.scrollText(to: diff.text.offset(ofHunk: 0) + 4 * Theme.TextViewer.lineHeight)
            try await settle()
            try Snapshot.assert(controller.view, named: "diff-gaps-expanded-\(name)")
            window.close()
        }
    }

    /// Lines selected in one hunk of an unstaged diff: the selection over the washes, and the hunk's buttons acting on the lines.
    func testDiffWithSelectedLines() async throws {
        let repo = try repository()
        try repo.write("README.md", "# Bonsai tree\n\nA small tree,\ngrown slowly.\n")
        for (name, look) in Self.looks {
            let (_, controller, window) = try await tab(in: repo, appearance: look)
            controller.openFile(FileSelection(path: "README.md", originalPath: nil, source: .unstaged))
            try await settle()
            let viewer = controller.diff.viewer
            let text = viewer.textView.string as NSString
            let start = try XCTUnwrap(viewer.content).document.range(ofLine: controller.diff.lines(ofHunk: 0).lowerBound).location
            viewer.textView.selectionManager.setSelectedRanges([NSRange(location: start, length: text.range(of: "tree,").upperBound - start)])
            try await settle()
            try Snapshot.assert(controller.view, named: "diff-selected-lines-\(name)")
            window.close()
        }
    }

    /// The old version beside the new one: changes longer on either side, wrapped lines, a waiting side, a selection on one side, files side by side and in one text below each other, and a view too narrow for two columns.
    func testDiffSideBySide() async throws {
        let repo = try repository()
        let lines = (0..<90).map { "let value\($0) = \($0)" }
        try repo.write("Values.swift", lines.joined(separator: "\n") + "\n")
        try repo.write("Inline.swift", lines.joined(separator: "\n") + "\n")
        _ = try repo.git(["add", "."], date: nil)
        _ = try repo.git(["commit", "-q", "-m", "Add the values"], date: "2024-01-01T08:00:00+0000")
        var changed = lines
        changed[60] = "let value60 = 600 // " + String(repeating: "a long remark that wraps, ", count: 5)
        changed.replaceSubrange(30..<34, with: (0..<30).map { "let added\($0) = \"\($0)\"" })
        changed.remove(at: 14)
        changed[9] = "let value9 = 90"
        changed.insert(contentsOf: ["let inserted = true", "let more = true"], at: 6)
        try repo.write("Values.swift", changed.joined(separator: "\n") + "\n")
        try repo.write("Inline.swift", (["let first = 1"] + lines).joined(separator: "\n") + "\n")
        try repo.write("New.swift", "let new = true\n")
        let values = FileSelection(path: "Values.swift", originalPath: nil, source: .unstaged)
        let stacked = [FileSelection(path: "New.swift", originalPath: nil, source: .untracked), values, FileSelection(path: "Inline.swift", originalPath: nil, source: .unstaged)]
        for (name, look) in Self.looks {
            let (_, controller, window) = try await tab(in: repo, appearance: look, size: CGSize(width: 1500, height: 720)) { DiffPreferences(defaults: $0).mode = .sideBySide }
            let diff = controller.diff
            controller.openFile(values)
            try await settle()
            try Snapshot.assert(controller.view, named: "diff-sides-\(name)")
            // Marked words scrolled sideways end beside the line numbers.
            let new = try XCTUnwrap(diff.text.sidesView).new.viewer
            diff.viewer.scrollText(to: diff.viewer.lastTopOffset)
            new.scrollText(to: new.topOffset, sideways: 240)
            try await settle()
            try Snapshot.assert(controller.view, named: "diff-sides-sideways-\(name)")
            new.scrollText(to: new.topOffset, sideways: 0)
            let old = try XCTUnwrap(diff.text.sidesView).old.viewer
            let text = old.textView.string as NSString
            old.textView.selectionManager.setSelectedRanges([text.range(of: "let value9 = 9")])
            diff.viewer.scrollText(to: diff.y(ofLine: diff.text.text.hunks[1].line) + 12 * Theme.TextViewer.lineHeight)
            try await settle()
            try Snapshot.assert(controller.view, named: "diff-sides-waiting-\(name)")
            diff.viewer.scrollText(to: 0)
            try await settle()
            try Snapshot.assert(controller.view, named: "diff-sides-selected-\(name)")
            controller.context.settings.wrapsLines = true
            diff.viewer.scrollText(to: diff.viewer.lastTopOffset)
            try await settle()
            try Snapshot.assert(controller.view, named: "diff-sides-wrapped-\(name)")
            controller.openFiles(stacked)
            try await settle()
            diff.switchMode(to: .diff, of: diff.files[2])
            try await waitUntil { diff.files[2].mode == .diff }
            diff.viewer.scrollText(to: diff.viewer.lastTopOffset)
            try await settle()
            try Snapshot.assert(controller.view, named: "diff-sides-stacked-end-\(name)")
            diff.viewer.scrollText(to: 0)
            try await settle()
            try Snapshot.assert(controller.view, named: "diff-sides-stacked-\(name)")
            window.setContentSize(CGSize(width: 1100, height: 720))
            try await settle()
            try Snapshot.assert(controller.view, named: "diff-sides-narrow-\(name)")
            window.close()
        }
    }

    /// Changes at the first and the last line, and files without any line on one side, have no line beside them that could carry the hairline as usual.
    func testDiffSideBySideAtTheEnds() async throws {
        let repo = try repository()
        let lines = (0..<6).map { "let value\($0) = \($0)" }
        try repo.write("Ends.swift", lines.joined(separator: "\n") + "\n")
        try repo.write("Filled.swift", "")
        try repo.write("Emptied.swift", lines[..<3].joined(separator: "\n") + "\n")
        _ = try repo.git(["add", "."], date: nil)
        _ = try repo.git(["commit", "-q", "-m", "Add the values"], date: "2024-01-01T08:00:00+0000")
        try repo.write("Ends.swift", (["let first = 1", "let second = 2"] + lines.dropLast(2)).joined(separator: "\n") + "\n")
        try repo.write("Filled.swift", lines[..<3].joined(separator: "\n") + "\n")
        try repo.write("Emptied.swift", "")
        let files = ["Ends.swift", "Filled.swift", "Emptied.swift"].map { FileSelection(path: $0, originalPath: nil, source: .unstaged) }
        for (name, look) in Self.looks {
            let (_, controller, window) = try await tab(in: repo, appearance: look, size: CGSize(width: 1500, height: 720)) { DiffPreferences(defaults: $0).mode = .sideBySide }
            controller.openFiles(files)
            try await settle()
            try Snapshot.assert(controller.view, named: "diff-sides-ends-\(name)")
            window.close()
        }
    }

    /// Dates origin's last fetch three hours back, in FETCH_HEAD and in the tab, so the sidebar's relative time stays the same from run to run.
    private func pinLastFetch(in repo: FixtureRepo, state: RepositoryState?) throws {
        let date = Date().addingTimeInterval(-3 * 3600)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: repo.url.appendingPathComponent(".git/FETCH_HEAD").path)
        state?.remoteFetch.finished([Remote("origin")], at: date, failure: nil)
    }

    /// The sidebar with every kind of row: worktrees, a folder of branches, a branch ahead of its upstream, a remote and a collapsed folder.
    func testSidebar() async throws {
        let repo = try repository()
        let remote = Self.folder("gitbonsai-snapshots-sidebar-remote.git")
        let linked = Self.folder("gitbonsai-snapshots-linked")
        try? FileManager.default.removeItem(at: remote)
        try? FileManager.default.removeItem(at: linked)
        defer {
            try? FileManager.default.removeItem(at: remote)
            try? FileManager.default.removeItem(at: linked)
        }
        _ = try repo.git(["clone", "-q", "--bare", repo.url.path, remote.path])
        _ = try repo.git(["remote", "add", "origin", remote.path])
        _ = try repo.git(["fetch", "-q", "origin"])
        try pinLastFetch(in: repo, state: nil)
        _ = try repo.git(["branch", "-q", "--set-upstream-to=origin/main", "main"])
        _ = try repo.git(["commit", "-q", "--allow-empty", "-m", "Water the tree"], date: "2024-01-01T08:00:00+0000")
        _ = try repo.git(["branch", "bugfix/roots"])
        _ = try repo.git(["branch", "bugfix/bark"])
        _ = try repo.git(["worktree", "add", "-q", linked.path, "feature/leaves"])
        for (name, look) in Self.looks {
            let (fixture, controller, window) = try await tab(in: repo, appearance: look)
            try await waitUntil { fixture.model.state.snapshot.worktrees.count == 2 && fixture.model.state.snapshot.worktrees.allSatisfy { $0.status != nil } }
            try await settle()
            let sidebar = controller.sidebar
            sidebar.outlineView.onActivate?(try XCTUnwrap(sidebar.row(of: "folder:remote:origin/feature/")), true)
            try Snapshot.assert(sidebar, named: "sidebar-\(name)", background: true)
            window.close()
        }
    }

    /// The remotes' fetch states after a fetch of all remotes: origin fetched, backup unreachable with its warning.
    func testSidebarRemoteFetchStates() async throws {
        let repo = try repository()
        let remote = Self.folder("gitbonsai-snapshots-fetch-remote.git")
        try? FileManager.default.removeItem(at: remote)
        defer { try? FileManager.default.removeItem(at: remote) }
        _ = try repo.git(["clone", "-q", "--bare", repo.url.path, remote.path])
        _ = try repo.git(["remote", "add", "origin", remote.path])
        _ = try repo.git(["remote", "add", "backup", remote.path + "-missing"])
        for (name, look) in Self.looks {
            let (fixture, controller, window) = try await tab(in: repo, appearance: look)
            try await waitUntil { fixture.model.state.snapshot.remotes.count == 2 }
            _ = await controller.fetch.fetch(.allRemotes)
            try await waitUntil { fixture.model.state.remoteFetch[Remote("backup")].failure != nil }
            try pinLastFetch(in: repo, state: fixture.model.state)
            try await settle()
            try Snapshot.assert(controller.sidebar, named: "sidebar-remote-fetch-\(name)", background: true)
            window.close()
        }
    }

    /// Local and remote branches of one name share a pill, local glyphs first and the remotes' owners at its end; the owners here have no picture, so their stand-ins show.
    func testHistoryRemoteOwnerPills() async throws {
        let repo = try repository()
        let remote = Self.folder("gitbonsai-snapshots-owner-remote.git")
        try? FileManager.default.removeItem(at: remote)
        defer { try? FileManager.default.removeItem(at: remote) }
        _ = try repo.git(["clone", "-q", "--bare", repo.url.path, remote.path])
        for (name, url) in [("origin", "https://github.com/octo-cat/bonsai.git"), ("upstream", "git@github.com:bonsai-org/bonsai.git")] {
            _ = try repo.git(["remote", "add", name, remote.path])
            _ = try repo.git(["fetch", "-q", name])
            _ = try repo.git(["remote", "set-url", name, url])
        }
        for (name, look) in Self.looks {
            let (fixture, controller, window) = try await tab(in: repo, appearance: look)
            try await waitUntil { fixture.model.state.snapshot.remotes.count == 2 }
            try await settle()
            try Snapshot.assert(controller.view, named: "history-remote-owners-\(name)")
            window.close()
        }
    }

    /// The "Whole file" mode in the text viewer: old and new numbers, washed changes, the changed part marked, syntax colours and invisibles.
    func testWholeFileViewer() async throws {
        let repo = try repository()
        for (name, look) in Self.looks {
            let (fixture, controller, window) = try await tab(in: repo, appearance: look) { defaults in
                let preferences = DiffPreferences(defaults: defaults)
                preferences.mode = .file
                preferences.options = DiffOptions(showsInvisibles: true)
            }
            let head = try XCTUnwrap(fixture.model.state.history.commits.first)
            controller.openFile(FileSelection(path: "Leaves.swift", originalPath: nil, source: .commit(head)))
            try await settle()
            try Snapshot.assert(controller.view, named: "whole-file-\(name)")
            window.close()
        }
    }

    /// A long file changed near its top, middle and end in the "Whole file" mode: the overview strip marks each change and the visible part; a click on the strip scrolls there.
    func testDiffOverviewRuler() async throws {
        let folder = Self.folder("gitbonsai-snapshots-overview")
        try? FileManager.default.removeItem(at: folder)
        let repo = try FixtureRepo(at: folder)
        let date = "2024-01-01T08:00:00+0000"
        let original = (1...300).map { "let branch\($0) = \($0)" }
        try repo.write("Branches.swift", original.joined(separator: "\n") + "\n")
        _ = try repo.git(["add", "-A"], date: date)
        _ = try repo.git(["commit", "-q", "-m", "Grow the branches"], date: date)
        var changed = original
        changed[9] = "let branch10 = 100"
        changed.removeSubrange(149..<155)
        changed.insert(contentsOf: ["let twig1 = 1", "let twig2 = 2", "let twig3 = 3"], at: 280)
        try repo.write("Branches.swift", changed.joined(separator: "\n") + "\n")
        _ = try repo.git(["commit", "-q", "-am", "Prune and graft"], date: date)
        for (name, look) in Self.looks {
            let (fixture, controller, window) = try await tab(in: repo, appearance: look) { DiffPreferences(defaults: $0).mode = .file }
            let head = try XCTUnwrap(fixture.model.state.history.commits.first)
            controller.openFile(FileSelection(path: "Branches.swift", originalPath: nil, source: .commit(head)))
            try await settle()
            let ruler = controller.diff.text.overview
            XCTAssertFalse(ruler.isHidden)
            XCTAssertEqual(ruler.marks.runs.map(\.kind), [.removed, .added, .removed, .added])
            controller.diff.viewer.scrollToTop(line: 0, resettingSideways: true)
            try await settle()
            try Snapshot.assert(controller.view, named: "diff-overview-\(name)")
            ruler.scroll(toStripY: ruler.bounds.maxY)
            XCTAssertEqual(controller.diff.viewer.topOffset, controller.diff.viewer.lastTopOffset, accuracy: 1, "A click at the bottom of the strip scrolls to the end")
            window.close()
        }
    }

    /// The Tags list as its popover shows it.
    func testTagsPanel() async throws {
        let repo = try repository()
        _ = try repo.git(["tag", "-a", "v0.2", "-m", "Second release", "HEAD~1"])
        for (name, look) in Self.looks {
            let fixture = TabFixture(repo)
            let panel = fixture.controller.tagPanel
            try await fixture.load()
            await fixture.model.loader.reloadRemoteTags()
            let list = panel.list
            let window = Snapshot.window(for: list, size: list.fittingSize, appearance: look)
            try Snapshot.assert(list, named: "panel-tags-\(name)")
            window.close()
        }
    }

    /// The Tags list with a remote: the switch in the title line and a tag of each kind.
    func testTagsPanelWithRemote() async throws {
        let repo = try repository()
        let remote = Self.folder("gitbonsai-snapshots-remote.git")
        try? FileManager.default.removeItem(at: remote)
        defer { try? FileManager.default.removeItem(at: remote) }
        _ = try repo.git(["clone", "-q", "--bare", repo.url.path, remote.path])
        _ = try repo.git(["remote", "add", "origin", remote.path])
        _ = try repo.git(["-C", remote.path, "tag", "v0.0", "HEAD~1"])
        _ = try repo.git(["-C", remote.path, "tag", "-f", "v0.1", "feature/leaves"])
        _ = try repo.git(["tag", "v0.2", "HEAD~1"])
        for (name, look) in Self.looks {
            let fixture = TabFixture(repo)
            let panel = fixture.controller.tagPanel
            try await fixture.load()
            await fixture.model.loader.reloadRemoteTags()
            // The remote answers on its own; the list shows its marks only once it has.
            try await waitUntil { !fixture.isAskingRemoteTags && !panel.list.isBusy }
            let list = panel.list
            let window = Snapshot.window(for: list, size: list.fittingSize, appearance: look)
            try Snapshot.assert(list, named: "panel-tags-remote-\(name)")
            let scopes = try SheetUI.first(NSSegmentedControl.self, in: list)
            scopes.selectedSegment = 3
            scopes.sendAction(scopes.action, to: scopes.target)
            try Snapshot.assert(list, named: "panel-tags-remote-diverging-\(name)")
            window.close()
        }
    }

    /// A merge names both parents in the title line beside its SHA.
    func testMergeDetails() async throws {
        let repo = try repository()
        let merge = try repo.objectName("main")
        for (name, look) in Self.looks {
            let (fixture, controller, window) = try await tab(in: repo, appearance: look)
            controller.history.select(row: try fixture.row(of: merge), scroll: true)
            try await settle()
            try Snapshot.assert(controller.view, named: "merge-\(name)")
            window.close()
        }
    }

    /// A branch with a pull request on GitHub: the PR glyph on its pill in the state's colour, and the pull request's line in the commit's details.
    func testPullRequestAtBranch() async throws {
        let repo = try repository()
        _ = try repo.git(["remote", "add", "origin", "git@github.com:acme/bonsai.git"])
        _ = try repo.git(["update-ref", "refs/remotes/origin/feature/leaves", "feature/leaves"])
        _ = try repo.git(["branch", "-q", "--set-upstream-to=origin/feature/leaves", "feature/leaves"])
        let leaves = try repo.objectName("feature/leaves")
        let source = FixedPullRequests([PullRequest(number: 42, title: "Grow and measure the leaves", url: URL(string: "https://github.com/acme/bonsai/pull/42")!, state: .checksFailed, head: PullRequest.Head(owner: "acme", branch: "feature/leaves"))])
        for (name, look) in Self.looks {
            let (fixture, controller, window) = try await tab(in: repo, appearance: look, pullRequests: source)
            try await waitUntil { fixture.model.state.pullRequest(for: .localBranch("feature/leaves")) != nil }
            controller.history.select(row: try fixture.row(of: leaves), scroll: true)
            try await settle()
            try Snapshot.assert(controller.view, named: "pull-request-\(name)")
            // Hovering the pill shows the pull request's number and title on a second line.
            controller.history.refOverlay.open(try fixture.row(of: leaves))
            XCTAssertNotNil(controller.history.refOverlay.shownRow)
            try await settle()
            try Snapshot.assert(controller.view, named: "pull-request-hover-\(name)")
            window.close()
        }
    }

    /// A stash with staged, unstaged and untracked changes: two areas like the working directory, one parent, no helper commits in the history.
    func testStashDetails() async throws {
        let repo = try repository()
        try repo.write("README.md", "# Bonsai\n\nA small tree, staged.\n")
        _ = try repo.git(["add", "README.md"])
        try repo.write("README.md", "# Bonsai\n\nA small tree, staged and edited.\n")
        try repo.write("Notes.txt", "untracked\n")
        _ = try repo.git(["stash", "push", "-u", "-q", "-m", "Half a tree"], date: "2024-01-01T08:00:00+0000")
        for (name, look) in Self.looks {
            let (fixture, controller, window) = try await tab(in: repo, appearance: look)
            let stash = try XCTUnwrap(fixture.model.state.snapshot.stashes.first)
            controller.history.select(row: try fixture.row(of: stash.commitID), scroll: true)
            try await settle()
            try Snapshot.assert(controller.view, named: "stash-\(name)")
            window.close()
        }
    }

    /// The working directory with its parent link in the place a commit has it; an untracked file sorts in by path as an added one.
    func testWorkingDirectoryDetails() async throws {
        let repo = try repository()
        try repo.write("README.md", "# Bonsai\n\nA small tree, edited.\n")
        try repo.write("Notes.txt", "untracked\nand counted\n")
        for (name, look) in Self.looks {
            let (_, controller, window) = try await tab(in: repo, appearance: look)
            try Snapshot.assert(controller.view, named: "workdir-\(name)")
            window.close()
        }
    }

    /// The working directory as a folder tree: single folders share a row, each folder counts its files, one folder is collapsed; the header's switch shows the paths layout it switches to.
    func testWorkingDirectoryAsFolderTree() async throws {
        let repo = try repository()
        try repo.write("Sources/GitBonsai/App.swift", "app\n")
        try repo.write("Sources/GitBonsai/Views/Row.swift", "row\n")
        try repo.write("Sources/GitEngine/Git.swift", "git\n")
        try repo.write("Tests/Fixtures/one.txt", "one\n")
        try repo.write("docs/guide/intro.md", "intro\n")
        _ = try repo.git("add", "docs")
        try repo.write("README.md", "# Bonsai\n\nA small tree, edited.\n")
        for (name, look) in Self.looks {
            let (_, controller, window) = try await tab(in: repo, appearance: look) { $0.set("tree", forKey: "fileListLayout") }
            let list = try XCTUnwrap(controller.detail.files.list)
            let table = try XCTUnwrap(list.subviews.first { $0 is FileTable } as? FileTable)
            let fixtures = try XCTUnwrap(list.row(ofFolder: "Tests/Fixtures", inSection: 0))
            table.collapseItem(table.item(atRow: fixtures))
            try await settle()
            try Snapshot.assert(controller.view, named: "workdir-tree-\(name)")
            window.close()
        }
    }

    /// A commit compared with the working directory, through the commit menu's entry: the headline, the git command, tracked and untracked files.
    func testComparisonWithWorkingDirectory() async throws {
        let repo = try repository()
        try repo.write("README.md", "# Bonsai\n\nA small tree, edited.\n")
        try repo.write("Notes.txt", "untracked\n")
        let first = try repo.git(["rev-list", "--max-parents=0", "main"]).trimmingCharacters(in: .whitespacesAndNewlines)
        for (name, look) in Self.looks {
            let (fixture, controller, window) = try await tab(in: repo, appearance: look)
            let commit = try XCTUnwrap(fixture.model.state.history.commits.first { $0.id.rawValue == first })
            try XCTUnwrap(controller.rowMenu(for: commit.id).entry("Compare with Working Directory")).run()
            try await settle()
            XCTAssertTrue(SheetUI.descendants(of: controller.detail).contains { ($0 as? NSTextField)?.stringValue == "\(commit.shortID) → Working Directory" })
            try Snapshot.assert(controller.view, named: "compare-workdir-\(name)")
            window.close()
        }
    }

    /// A long subject and body scroll as one block; one person who committed later than they wrote shares one row with both dates; co-authors follow with a row each.
    func testCommitDetailsWithLongMessage() async throws {
        let repo = try repository()
        let subject = "Teach the bonsai to grow its branches in every direction the gardener points at, even where the light is poor and the pot is far too small for any of them"
        let body = (1...30).map { "Line \($0) of a long explanation why the branches grow where they grow." }.joined(separator: "\n")
        try repo.write("README.md", "# Bonsai\n\nA small tree, grown.\n")
        let coAuthors = "Co-authored-by: Grace Hopper <grace@example.com>\nCo-authored-by: Alan Turing <alan@example.com>"
        _ = try repo.git(["commit", "-q", "-am", subject, "-m", body, "-m", coAuthors], date: "2024-01-01T08:00:00+0000")
        _ = try repo.git(["commit", "-q", "--amend", "--no-edit"], date: "2024-01-01T11:00:00+0000")
        let commit = try repo.objectName("main")
        for (name, look) in Self.looks {
            let (fixture, controller, window) = try await tab(in: repo, appearance: look)
            controller.history.select(row: try fixture.row(of: commit), scroll: true)
            try await settle()
            try Snapshot.assert(controller.view, named: "long-message-\(name)")
            window.close()
        }
    }

    /// Commits that are not on one line: the headline names the oldest and newest with the count, each file section only its commit's short SHA.
    func testSeparateComparison() async throws {
        let repo = try repository()
        let picks = try ["main^1^1", "feature/leaves~1", "main^1"].map { try repo.objectName($0) }
        for (name, look) in Self.looks {
            let (fixture, controller, window) = try await tab(in: repo, appearance: look)
            let rows = IndexSet(try picks.map { try fixture.row(of: $0) })
            controller.history.select(rows: rows, scrollTo: rows.first!)
            try await settle()
            try await waitUntil { controller.comparison?.isBusy == false }
            try Snapshot.assert(controller.view, named: "compare-separate-\(name)")
            window.close()
        }
    }

    /// The New Branch sheet starting at HEAD.
    func testNewBranchSheet() async throws {
        let repo = try repository()
        for (name, look) in Self.looks {
            let repository = Repository(commonDirectory: FilePath(repo.path + "/.git"))
            let worktree = Worktree(path: FilePath(repo.path), head: nil, isMain: true, repository: repository)
            let refs = try await repository.refListing()
            let head = await worktree.commitSummary(.head)
            let current: [RefCatalog.Item] = head.map { [.head(branch: .localBranch("main"), commit: $0)] } ?? []
            let catalog = RefCatalog(refs: refs, current: current)
            let question = BranchWorktreeSheet.Question(worktree: worktree, purpose: .branch, checkoutBlocker: nil, existingBranches: ["main", "feature/leaves"], catalog: catalog, selection: current.first, suggestedName: nil)
            let picker = RefPicker(worktree: worktree)
            picker.setCatalog(catalog, selection: question.selection)
            let form = BranchWorktreeSheet(question: question, picker: picker, pasteboard: Pasteboard(pasteboard: NSPasteboard.withUniqueName()))
            let parent = Snapshot.window(for: NSView(), size: Theme.Window.defaultSize, appearance: look)
            defer { SheetUI.dismiss(on: parent); parent.close() }
            let presentation = Task { await form.run(on: parent) { _ in } }
            let window = try await SheetUI.presented(on: parent)
            window.appearance = NSAppearance(named: look)
            let field = try SheetUI.control(NSTextField.self, identifiedBy: "branchWorktree.name", in: window)
            SheetUI.enter("feature/roots", in: field)
            try await waitUntil { SheetUI.find(NSControl.self, identifiedBy: "branchWorktree.create", in: window)?.isEnabled == true }
            try Snapshot.assert(sheet: window, named: "sheet-newBranch-attached-\(name)")
            SheetUI.dismiss(on: parent)
            await presentation.value
        }
    }

    /// Every settings section.
    func testSettingsPanes() async throws {
        for (name, look) in Self.looks {
            let suite = "app.gitbonsai.snapshots.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            // An account without its picture, so the pane shows the stand-in beside the login.
            let avatars = AvatarStore(cacheDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(suite), fetcher: NoAvatars()) { .remoteHost }
            let accounts = AccountsModel(source: HostingAccounts(tokens: OneAccount(login: "octo-cat"), providers: [GitHubProvider(transport: NoNetwork())]), pasteboard: Pasteboard(pasteboard: NSPasteboard.withUniqueName()), avatars: avatars)
            let settings = SettingsWindowController(settings: AppSettings(persistence: Persistence(defaults: defaults)), accounts: accounts, updater: nil)
            let window = try XCTUnwrap(settings.window)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: look)
            for section in SettingsWindowController.Section.allCases {
                settings.select(section)
                // The window animates to each pane's height; a fixed pause can catch it midway, with the pane centred in the old height.
                var frame = NSRect.zero
                for _ in 0..<30 where window.frame != frame {
                    frame = window.frame
                    try await Task.sleep(for: .milliseconds(150))
                }
                try Snapshot.assert(sheet: window, named: "settings-\(section.rawValue)-\(name)")
            }
            window.close()
        }
    }

    /// The Git settings with a git too old for some features, which lists them below its version.
    func testGitSettingsWithMissingFeatures() async throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["GIT_BONSAI_GIT"] != nil, "GIT_BONSAI_GIT takes precedence over the preference")
        // The path shows in the pane, so it is the same in every run.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gitbonsai-snapshots-old-git", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let git = folder.appendingPathComponent("git").path
        try "#!/bin/sh\necho 'git version 2.40.1'\n".write(toFile: git, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: git)
        for (name, look) in Self.looks {
            let suite = "app.gitbonsai.snapshots.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let appSettings = AppSettings(persistence: Persistence(defaults: defaults))
            appSettings.gitPath = FilePath(git)
            let avatars = AvatarStore(cacheDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(suite), fetcher: NoAvatars()) { .remoteHost }
            let accounts = AccountsModel(source: HostingAccounts(tokens: OneAccount(login: "octo-cat"), providers: [GitHubProvider(transport: NoNetwork())]), pasteboard: Pasteboard(pasteboard: NSPasteboard.withUniqueName()), avatars: avatars)
            let settings = SettingsWindowController(settings: appSettings, accounts: accounts, updater: nil)
            let window = try XCTUnwrap(settings.window)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: look)
            settings.select(.git)
            try await Task.sleep(for: .seconds(1))
            try Snapshot.assert(sheet: window, named: "settings-git-missing-features-\(name)")
            window.close()
        }
    }

    /// Every glyph from an SVG file at the sizes the app draws, on the plain and the selected ground, then as template images in buttons.
    func testIconGlyphs() throws {
        for (name, look) in Self.looks {
            let sheet = GlyphSheet(frame: CGRect(origin: .zero, size: GlyphSheet.size))
            let window = Snapshot.window(for: sheet, size: GlyphSheet.size, appearance: look)
            try Snapshot.assert(sheet, named: "icon-glyphs-\(name)")
            window.close()
        }
    }

    /// The empty tab with a pinned and a recent repository side by side, as without repository folders.
    func testWelcome() async throws {
        // The welcome list draws the repository's parent folder too, so it lies in a fixed one, not in this process's.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gitbonsai-snapshots-welcome/gitbonsai-snapshots", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        let repo = try FixtureRepo(at: folder)
        defer { repo.remove() }
        try Self.build(repo)
        let pinned = try FixtureRepo(at: folder.deletingLastPathComponent().appendingPathComponent("bonsai-pinned", isDirectory: true))
        defer { pinned.remove() }
        try Self.build(pinned)
        for (name, look) in Self.looks {
            let fixture = TabFixture(repo)
            // No repository folders: the default would list the machine's own repositories.
            fixture.context.settings.repositoryFolders = []
            fixture.context.settings.favoriteRepositories = [FilePath(pinned.path)]
            let welcome = WelcomeView(settings: fixture.context.settings, discovery: fixture.context.app.discovery)
            welcome.recents = [FilePath(repo.path)]
            let window = Snapshot.window(for: welcome, size: Self.size, appearance: look)
            welcome.refresh()
            shownView = welcome
            try await settle()
            try Snapshot.assert(welcome, named: "welcome-\(name)")
            window.close()
        }
    }
}

/// A column per glyph and a row per size; the last row holds the template images.
private final class GlyphSheet: NSView {
    private static let glyphs: [NSImage] = [.laptop, .bonsaiMain, .bonsaiLinked, .bonsaiLocked, .bonsaiDetached, .bonsaiPrunable, .pencil, .stashBowl, .wrapLines, .ignoreWhitespace, .pullRequestOpen, .pullRequestDraft, .pullRequestClosed, .pullRequestMerged]
    private static let sizes: [CGFloat] = [10, 12, 14, 16, 18, 32]
    private static let cell: CGFloat = 40
    static let size = CGSize(width: cell * CGFloat(glyphs.count), height: cell * CGFloat(sizes.count * 2 + 1))

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        for (column, glyph) in Self.glyphs.enumerated() {
            let button = NSButton(image: glyph.sized(Theme.Icon.regular), target: nil, action: nil)
            button.frame = CGRect(x: CGFloat(column) * Self.cell, y: Self.size.height - Self.cell, width: Self.cell, height: Self.cell)
            addSubview(button)
        }
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        Theme.surface0.setFill()
        bounds.fill()
        for (half, (ground, color)) in [(Theme.surface0, Theme.ink), (NSColor.selectedContentBackgroundColor, NSColor.alternateSelectedControlTextColor)].enumerated() {
            let top = CGFloat(half * Self.sizes.count) * Self.cell
            ground.setFill()
            CGRect(x: 0, y: top, width: bounds.width, height: CGFloat(Self.sizes.count) * Self.cell).fill()
            for (row, size) in Self.sizes.enumerated() {
                for (column, glyph) in Self.glyphs.enumerated() {
                    let center = CGPoint(x: (CGFloat(column) + 0.5) * Self.cell, y: top + (CGFloat(row) + 0.5) * Self.cell)
                    glyph.draw(in: CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size), tint: color, context: context)
                }
            }
        }
    }
}

/// Answers every repository with the same pull requests.
private struct FixedPullRequests: PullRequestSource {
    let pullRequests: [PullRequest]
    init(_ pullRequests: [PullRequest]) { self.pullRequests = pullRequests }
    func pullRequests(in repository: HostedRepository, branches: [String]) async throws -> [PullRequest]? { pullRequests }
}
