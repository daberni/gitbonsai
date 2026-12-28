import AppKit
import CodeEditTextView
import GitBonsaiTestSupport
import GitEngine
import TextViewerModel
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// The old version beside the new one in a tab: alignment while scrolling, the mouse, selection and staging from both sides, find, go to line, wrapping and narrow views.
@MainActor
final class SideBySideDiffTests: XCTestCase {
    private var fixture: RepositoryFixture!
    private var tab: TabFixture!
    private var window: NSWindow!
    private var diff: DiffViewController { tab.controller.diff }
    private var sides: DiffSidesView { diff.text.sidesView! }
    private var old: TextViewer { sides.old.viewer }
    private var new: TextViewer { sides.new.viewer }

    /// Hunks: two lines replaced by forty, forty removed, forty added and thirty removed close together, and a line replaced by a very long one.
    override func setUp() async throws {
        fixture = try RepositoryFixture()
        let base = (0..<400).map { "line \($0)" }
        var changed = base
        changed[350] = "line 350 " + String(repeating: "and on ", count: 60)
        changed.removeSubrange(255..<285)
        changed.insert(contentsOf: (0..<40).map { "inserted \($0)" }, at: 250)
        changed.removeSubrange(120..<160)
        changed.replaceSubrange(20..<22, with: (0..<40).map { "replaced \($0)" })
        for name in ["one.txt", "two.txt"] { try fixture.repo.write(name, base.joined(separator: "\n") + "\n") }
        try fixture.repo.git("add", "-A")
        try fixture.repo.commit("base", file: "base.txt", contents: "base\n")
        for name in ["one.txt", "two.txt"] { try fixture.repo.write(name, changed.joined(separator: "\n") + "\n") }
        try fixture.repo.write("new.txt", "new\n")
        tab = TabFixture(fixture.repo) { DiffPreferences(defaults: $0).mode = .sideBySide }
        try await tab.load()
        window = Snapshot.window(for: tab.controller.view, size: CGSize(width: 1500, height: 600), appearance: .aqua)
        tab.controller.history.select(row: 0, scroll: true)
        tab.controller.openFile(file("one.txt"))
        try await waitUntil { self.diff.hunkCount == 4 }
        window.layoutIfNeeded()
    }

    override func tearDown() async throws {
        window.close()
        tab.context.lifecycle.close()
        fixture.remove()
    }

    private func file(_ name: String, _ source: DiffSource = .unstaged) -> FileSelection { FileSelection(path: name, originalPath: nil, source: source) }

    /// Where the line with a text stands in the diff's view.
    private func y(_ text: String, in viewer: TextViewer) throws -> CGFloat {
        viewer.linePositions.y(ofLine: try line(text, in: viewer)) - viewer.topOffset
    }

    private func line(_ text: String, in viewer: TextViewer) throws -> Int {
        try XCTUnwrap(viewer.content?.document.text.components(separatedBy: "\n").firstIndex(of: text), text)
    }

    private func select(_ first: String, to last: String? = nil, in viewer: TextViewer) throws {
        let document = try XCTUnwrap(viewer.content?.document)
        let start = document.range(ofLine: try line(first, in: viewer)).location
        let end = NSMaxRange(document.range(ofLine: try line(last ?? first, in: viewer)))
        viewer.textView.selectionManager.setSelectedRanges([NSRange(location: start, length: end - start)])
    }

    private func scroll(to y: CGFloat) {
        diff.viewer.scrollText(to: y)
        window.layoutIfNeeded()
    }

    // MARK: Alignment

    func testEveryHunkStartsAtTheSameHeightOnBothSides() throws {
        for text in ["line 17", "line 117", "line 247", "line 347"] { XCTAssertEqual(try y(text, in: old), try y(text, in: new), text) }
    }

    /// What follows a change stands side by side once the longer range has passed, whichever side has it.
    func testTheShorterSideWaitsUntilWhatFollowsTheChangeIsAligned() throws {
        let row = Theme.TextViewer.lineHeight
        let resting = Theme.Diff.hunkHeight + CGFloat(Theme.Diff.linesAboveWaiting) * row
        for (long, longText, short, following) in [(new, "replaced 20", old, "line 23"), (old, "line 140", new, "line 161")] {
            XCTAssertNotEqual(try y(following, in: old), try y(following, in: new), "not aligned at rest")
            scroll(to: long.linePositions.y(ofLine: try line(longText, in: long)))
            let waiting = short === old ? try y("line 20", in: old) : try y("line 160", in: new)
            XCTAssertLessThanOrEqual(waiting, resting, "at most the lines above it stay in view")
            XCTAssertGreaterThanOrEqual(waiting, Theme.Diff.hunkHeight, "below the pinned header")
            scroll(to: diff.viewer.topOffset + 24 * row)
            XCTAssertEqual(try y(following, in: old), try y(following, in: new), accuracy: 0.5, following)
        }
    }

    /// At every step neither side goes back or jumps, both draw their rows where they are counted, and the hunks below keep their place.
    func testScrollingMovesBothSidesSteadily() throws {
        let rests = ["line 347"].map { text in (text, new.linePositions.y(ofLine: try! line(text, in: new))) }
        let step: CGFloat = 13
        var before: (old: CGFloat, new: CGFloat)?
        for top in stride(from: 0, through: diff.viewer.lastTopOffset, by: step) {
            scroll(to: top)
            XCTAssertEqual(old.topOffset, top)
            XCTAssertEqual(new.topOffset, top)
            let places = (old: try y("line 257", in: old), new: try y("inserted 5", in: new))
            if let before {
                for (now, last) in [(places.old, before.old), (places.new, before.new)] {
                    XCTAssertLessThanOrEqual(now, last + 0.5, "no side goes back at \(top)")
                    XCTAssertGreaterThanOrEqual(now, last - 2 * step - 0.5, "no side jumps at \(top)")
                }
            }
            before = places
            try checkRows(old, "old at \(top)")
            try checkRows(new, "new at \(top)")
            if top < rests[0].1 - 600 { XCTAssertEqual(new.linePositions.y(ofLine: try line(rests[0].0, in: new)), rests[0].1, accuracy: 0.5) }
        }
    }

    /// The text's rows in view are drawn once, where the positions have them.
    private func checkRows(_ viewer: TextViewer, _ message: String) throws {
        let positions = viewer.linePositions
        let top = viewer.topOffset, end = top + viewer.scroll.contentView.bounds.height
        let inView = { (y: CGFloat) in y > top + 1 && y < end - 1 }
        var wanted: [CGFloat] = []
        for line in positions.line(at: top)...positions.line(at: end) where !positions.isSpacer(line) {
            wanted += (0..<positions.rowCount(ofLine: line)).map { positions.y(ofLine: line) + CGFloat($0) * Theme.TextViewer.lineHeight }.filter(inView)
        }
        let drawn = viewer.textView.subviews.filter { $0 is LineFragmentView && !$0.isHidden }.map(\.frame.minY).filter { y in inView(y) && !positions.isSpacer(positions.line(at: y + 1)) }.sorted()
        XCTAssertEqual(drawn.count, wanted.count, message)
        for (drawn, wanted) in zip(drawn, wanted) { XCTAssertEqual(drawn, wanted, accuracy: 1, message) }
    }

    func testScrollingOneSideMovesEverything() throws {
        old.scroll.contentView.scroll(to: NSPoint(x: 0, y: 500))
        XCTAssertEqual(diff.viewer.topOffset, 500)
        XCTAssertEqual(new.topOffset, 500)
        new.scroll.contentView.scroll(to: NSPoint(x: 120, y: 500))
        XCTAssertEqual(new.sidewaysOffset, 120)
        XCTAssertEqual(old.sidewaysOffset, 0, "all of the old version fits")
    }

    /// The wheel scrolls everything, over either side, the bands and the hunk's header.
    func testTheWheelScrollsOverEveryPart() async throws {
        let bands = NSPoint(x: old.frame.maxX + Theme.Diff.bandWidth / 2, y: 200)
        for place in [NSPoint(x: 300, y: 200), NSPoint(x: new.frame.minX + 200, y: 200), bands, NSPoint(x: 300, y: Theme.Diff.hunkHeight / 2)] {
            scroll(to: 0)
            let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -60, wheel2: 0, wheel3: 0).flatMap(NSEvent.init(cgEvent:)))
            try XCTUnwrap(hit(place, in: sides)).scrollWheel(with: event)
            try await waitUntil { self.diff.viewer.topOffset > 0 }
            XCTAssertEqual(old.topOffset, diff.viewer.topOffset, "at \(place)")
            XCTAssertEqual(new.topOffset, diff.viewer.topOffset, "at \(place)")
        }
    }

    // MARK: Mouse

    private func hit(_ point: NSPoint, in view: NSView) -> NSView? {
        window.contentView?.superview?.hitTest(window.contentView!.superview!.convert(view.convert(point, to: nil), from: nil))
    }

    func testTheMouseReachesTheSideUnderIt() throws {
        for viewer in [old, new] {
            let place = NSPoint(x: 20, y: viewer.linePositions.y(ofLine: try line("line 18", in: viewer)) + 5)
            XCTAssertTrue(hit(place, in: viewer.textView) === viewer.textView)
        }
        let header = try XCTUnwrap(diff.text.header(ofHunk: 0))
        XCTAssertTrue(hit(NSPoint(x: header.action.bounds.midX, y: header.action.bounds.midY), in: header.action) === header.action)
    }

    /// A drag selects in the side it starts in and ends a selection in the other.
    func testADragSelectsInOneSideOnly() throws {
        try select("line 18", in: old)
        let start = NSPoint(x: 1, y: new.linePositions.y(ofLine: try line("replaced 3", in: new)) + 5)
        let end = NSPoint(x: 40, y: start.y + Theme.TextViewer.lineHeight)
        func event(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: new.textView.convert(point, to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        new.placeCaret(at: start)
        new.textView.mouseDown(with: try event(.leftMouseDown, start))
        new.textView.mouseDragged(with: try event(.leftMouseDragged, start))
        new.textView.mouseDragged(with: try event(.leftMouseDragged, end))
        XCTAssertTrue(new.selectedText.hasPrefix("replaced 3\n"), new.selectedText)
        XCTAssertEqual(old.selectedText, "")
    }

    // MARK: Staging

    private func staged() throws -> [String] {
        try fixture.repo.git("diff", "--cached", "-U0").components(separatedBy: "\n").filter { ($0.hasPrefix("+") || $0.hasPrefix("-")) && !$0.hasPrefix("+++") && !$0.hasPrefix("---") }
    }

    func testALineSelectedOnTheNewSideIsStagedWithTheOneItReplaces() async throws {
        try select("replaced 0", in: new)
        XCTAssertEqual(old.linesSelectedWith?.lines, [try line("line 20", in: old)])
        XCTAssertEqual(diff.text.header(ofHunk: 0)?.action.title, "Stage Lines")
        diff.runHunkAction(0)
        try await waitUntil { (try? self.staged()) == ["-line 20", "+replaced 0"] }
    }

    func testALineSelectedOnTheOldSideIsStagedWithAllThatReplaceIt() async throws {
        try select("line 21", in: old)
        diff.runHunkAction(0)
        try await waitUntil { (try? self.staged()) == ["-line 21"] + (1..<40).map { "+replaced \($0)" } }
    }

    func testRemovedLinesWithoutCounterpartAreStagedAlone() async throws {
        try select("line 130", to: "line 131", in: old)
        XCTAssertEqual(new.linesSelectedWith?.lines.isEmpty, true)
        diff.runHunkAction(1)
        try await waitUntil { (try? self.staged()) == ["-line 130", "-line 131"] }
    }

    func testStagedLinesAreUnstagedFromASide() async throws {
        try fixture.repo.git("add", "one.txt")
        tab.controller.openFile(file("one.txt", .staged))
        try await waitUntil { self.diff.selection?.source == .staged && self.diff.hunkCount == 4 }
        window.layoutIfNeeded()
        try select("replaced 0", in: new)
        diff.runHunkAction(0)
        try await waitUntil { (try? self.fixture.repo.git("diff", "-U0", "one.txt"))?.contains("-line 20\n+replaced 0") == true }
    }

    func testTheContextMenuDiscardsAReplacementFromEitherSide() async throws {
        let index = try line("replaced 0", in: new)
        let discard = try XCTUnwrap(new.contextMenuItems?(index).first { $0.title == "Discard Lines…" })
        tab.prompter.replies = [.confirm]
        _ = discard.target?.perform(discard.action, with: discard)
        try await waitUntil { (try? String(contentsOf: self.fixture.repo.url.appendingPathComponent("one.txt"), encoding: .utf8))?.contains("line 19\nline 20\nreplaced 1\n") == true }
    }

    // MARK: Find and go to line

    /// The diff runs on behind the sidebar and the detail panel; the bar's controls must not.
    func testTheFindBarStandsBetweenThePanels() throws {
        let bar = diff.viewer.findBar
        for mode in [TextViewerFindBar.Mode.find, .goToLine] {
            diff.viewer.showFindBar(mode)
            window.layoutIfNeeded()
            let insets = diff.sideInsets
            XCTAssertGreaterThan(insets.leading, 0)
            XCTAssertGreaterThan(insets.trailing, 0)
            let field: NSTextField = mode == .find ? bar.searchField : bar.lineField
            XCTAssertGreaterThanOrEqual(field.convert(field.bounds, to: bar).minX, insets.leading)
            let controls = try XCTUnwrap(field.superview).subviews.filter { !$0.isHidden }.map { $0.convert($0.bounds, to: bar).maxX }
            XCTAssertLessThanOrEqual(try XCTUnwrap(controls.max()), bar.bounds.width - insets.trailing)
        }
    }

    func testFindSearchesBothSidesAndCountsUnchangedLinesOnce() throws {
        diff.viewer.findBar.searchField.stringValue = "line 1"
        diff.viewer.search("line 1")
        let unchanged = [17, 18, 19].count
        let secondHunk = (117..<120).count + (160..<163).count
        XCTAssertEqual(diff.viewer.found.count, unchanged + secondHunk + 40)
        // From top to bottom, whichever side has the match.
        let places = diff.viewer.found.map { found in found.viewer.linePositions.y(ofLine: found.viewer.content!.document.line(atOffset: found.viewer.find!.matches[found.match].location)) }
        XCTAssertEqual(places, places.sorted())
        diff.viewer.search("line 150")
        XCTAssertEqual(diff.viewer.found.count, 1)
        XCTAssertEqual(old.currentMatch, 0)
        XCTAssertEqual(try y("line 150", in: old), sides.bounds.height / 2, accuracy: Theme.TextViewer.lineHeight, "in the middle of the view")
    }

    /// A diff closed while its find bar is open goes away with its matches.
    func testAnOpenSearchDoesNotKeepTheTextsAlive() {
        weak var closed: TextViewer?
        autoreleasepool {
            let viewer = TextViewer()
            viewer.show(.init(document: TextDocument(lines: ["one", "one"]), language: nil))
            viewer.search("one")
            XCTAssertEqual(viewer.found.count, 2)
            closed = viewer
        }
        XCTAssertNil(closed)
    }

    func testTheTextsOfBothSidesGoAwayWithTheirView() {
        weak var old: DiffPane?
        weak var new: DiffPane?
        autoreleasepool {
            let view = DiffSidesView()
            (old, new) = (view.old, view.new)
        }
        XCTAssertNil(old)
        XCTAssertNil(new)
    }

    func testGoToLineFindsTheNewNumberFirstAndTheLineInTheMiddle() throws {
        diff.viewer.goToLine(numbered: 50)
        XCTAssertEqual(new.selections.first?.start.line, try line("replaced 29", in: new))
        XCTAssertEqual(try y("replaced 29", in: new), sides.bounds.height / 2, accuracy: Theme.TextViewer.lineHeight)
        XCTAssertTrue(window.firstResponder === new.textView)
    }

    func testJAndKStepToTheHunks() throws {
        XCTAssertTrue(window.makeFirstResponder(new.textView))
        for (key, hunk) in [("j", 0), ("j", 1), ("j", 2), ("k", 1)] {
            XCTAssertTrue(diff.handleKey(key))
            XCTAssertEqual(diff.text.currentHunk, hunk)
            XCTAssertEqual(old.topOffset, diff.text.offset(ofHunk: hunk), accuracy: 1)
        }
    }

    // MARK: Modes, widths and wrapping

    func testFilesKeepTheirOwnModeAndAddedOnesShowOneText() async throws {
        tab.controller.openFiles([file("new.txt", .untracked), file("one.txt"), file("two.txt")])
        try await waitUntil { self.diff.files.count == 3 }
        window.layoutIfNeeded()
        XCTAssertEqual(diff.text.text.sides?.pairs.count, 8, "the added file has no sides")
        diff.switchMode(to: .diff, of: diff.files[1])
        try await waitUntil { self.diff.files[1].mode == .diff }
        window.layoutIfNeeded()
        XCTAssertEqual(diff.text.text.sides?.pairs.count, 4)
        XCTAssertEqual(diff.text.text.main.blocks.count, 5)
        XCTAssertEqual(try y("line 17", in: old), try y("line 17", in: new))
        XCTAssertEqual(DiffPreferences(defaults: tab.context.app.persistence.defaults).mode, .diff, "the choice is remembered")
    }

    func testANarrowViewShowsOneTextWithTheSameHunkAtTheTop() throws {
        diff.text.scrollToTop(hunk: 2)
        window.setContentSize(CGSize(width: 1000, height: 600))
        window.layoutIfNeeded()
        XCTAssertNil(diff.text.text.sides)
        XCTAssertTrue(sides.isHidden)
        XCTAssertEqual(diff.text.topHunk, 2)
        XCTAssertEqual(diff.files[0].mode, .sideBySide, "the mode stays chosen")
        window.setContentSize(CGSize(width: 1500, height: 600))
        window.layoutIfNeeded()
        XCTAssertEqual(diff.text.text.sides?.pairs.count, 4)
        XCTAssertFalse(sides.isHidden)
        XCTAssertEqual(diff.text.topHunk, 2)
        XCTAssertEqual(try y("line 247", in: old), try y("line 247", in: new))
    }

    func testWrappingAndResizingKeepTheLineAtTheTop() throws {
        let settings = tab.context.settings
        func top() throws -> CGFloat { try y("replaced 30", in: new) }
        scroll(to: new.linePositions.y(ofLine: try line("replaced 30", in: new)))
        settings.wrapsLines = true
        window.layoutIfNeeded()
        XCTAssertEqual(try top(), 0, accuracy: 1)
        let long = try XCTUnwrap(sides.sides).new.blocks[3].lines
        XCTAssertGreaterThan(new.linePositions.height(ofLines: long), CGFloat(long.count) * Theme.TextViewer.lineHeight)
        for width in Array(stride(from: CGFloat(1500), through: 1300, by: -17)) + Array(stride(from: CGFloat(1300), through: 1700, by: 23)) {
            window.setContentSize(CGSize(width: width, height: 600))
            window.layoutIfNeeded()
            XCTAssertEqual(try top(), 0, accuracy: 1, "at \(width)")
            try checkRows(old, "old at \(width)")
            try checkRows(new, "new at \(width)")
        }
        XCTAssertEqual(try y("line 347", in: old), try y("line 347", in: new))
        settings.wrapsLines = false
        window.layoutIfNeeded()
        XCTAssertEqual(try top(), 0, accuracy: 1)
    }

    /// Wrapped text cannot stay scrolled sideways, so it scrolls back while the lines are still being laid out.
    func testWrappingSeveralScrolledFilesWrapsTheDrawnLines() async throws {
        tab.controller.openFiles([file("one.txt"), file("two.txt")])
        try await waitUntil { self.diff.files.count == 2 }
        window.layoutIfNeeded()
        for wraps in [true, false, true] {
            new.scroll.contentView.scroll(to: NSPoint(x: 120, y: new.topOffset))
            tab.context.settings.wrapsLines = wraps
            window.layoutIfNeeded()
            let long = try XCTUnwrap(new.content?.document.text.components(separatedBy: "\n").lastIndex { $0.hasPrefix("line 350 and") })
            scroll(to: new.linePositions.y(ofLine: long) - 200)
            try checkRows(old, "old, wrapped: \(wraps)")
            try checkRows(new, "new, wrapped: \(wraps)")
            XCTAssertEqual(try XCTUnwrap(new.visibleLines().first { $0.line == long }).rows.count > 1, wraps)
        }
    }

    /// The sides still have the text of the files before when they come back at another size.
    func testMoreHunksThanBeforeShowAfterTheSidesWereHidden() async throws {
        tab.controller.openFile(file("new.txt", .untracked))
        try await waitUntil { self.diff.text.text.sides == nil }
        window.setContentSize(CGSize(width: 1500, height: 500))
        window.layoutIfNeeded()
        tab.controller.openFiles([file("one.txt"), file("two.txt")])
        try await waitUntil { self.diff.files.count == 2 }
        window.layoutIfNeeded()
        XCTAssertEqual(diff.text.text.sides?.pairs.count, 8)
        XCTAssertEqual(try y("line 17", in: old), try y("line 17", in: new))
    }

    func testASelectionInASideEndsWithItsFile() async throws {
        for side in [old, new] {
            tab.controller.openFile(file("one.txt"))
            try await waitUntil { self.diff.text.text.sides != nil }
            window.layoutIfNeeded()
            try select("line 247", in: side)
            XCTAssertEqual(Array(diff.text.selectedLines.keys), [2])
            tab.controller.openFile(file("new.txt", .untracked))
            try await waitUntil { self.diff.text.text.sides == nil }
            XCTAssertEqual(diff.text.selectedLines, [:])
        }
    }

    /// The menus ask for the commands whenever a shortcut is typed.
    func testCommandsAreAskedForAfterAFileWithoutHunksClosed() async throws {
        try fixture.repo.write("empty.txt", "")
        tab.controller.openFile(file("empty.txt", .untracked))
        try await waitUntil { self.diff.files.first?.selection.path == "empty.txt" }
        XCTAssertEqual(diff.text.text.hunks.count, 0)
        diff.close()
        XCTAssertFalse(diff.commands(tab.controller.commandState).isEmpty)
    }

    func testTheSameFileReadAgainKeepsSelectionAndPlace() async throws {
        try select("replaced 5", in: new)
        scroll(to: 200)
        diff.reload()
        try await waitUntil { !self.diff.model.isBusy }
        window.layoutIfNeeded()
        XCTAssertEqual(new.selectedText, "replaced 5")
        XCTAssertEqual(diff.viewer.topOffset, 200)
        XCTAssertEqual(new.topOffset, 200)
    }
}
