import AppKit
import Carbon.HIToolbox
import CodeEditTextView
import GitBonsaiTestSupport
import GitEngine
import TextViewerModel
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// Wrapped lines in a tab: the setting, staging, keys, the overview strip, a changing width and a tab in the background.
@MainActor
final class WrappedDiffTests: XCTestCase {
    private static let sentence = "The quick brown fox jumps over the lazy dog, again and again; then it rests. "

    private var fixture: RepositoryFixture!
    private var tab: TabFixture!
    private var window: NSWindow!
    private var diff: DiffViewController { tab.controller.diff }

    /// Two files with three hunks of long lines each, the first one open.
    override func setUp() async throws {
        fixture = try RepositoryFixture()
        let base = (0..<300).map { "line \($0)" }
        let changed = base.enumerated().map { index, line in [20, 120, 220].contains { (0..<20).contains(index - $0) } ? line + " " + String(repeating: Self.sentence, count: 2 + index % 3) : line }
        for name in ["one.txt", "two.txt"] { try fixture.repo.write(name, base.joined(separator: "\n") + "\n") }
        try fixture.repo.git("add", "-A")
        try fixture.repo.commit("base", file: "base.txt", contents: "base\n")
        for name in ["one.txt", "two.txt"] { try fixture.repo.write(name, changed.joined(separator: "\n") + "\n") }
        tab = TabFixture(fixture.repo) { $0.set(true, forKey: "wrapsLines") }
        try await tab.load()
        window = Snapshot.window(for: tab.controller.view, size: CGSize(width: 1100, height: 600), appearance: .aqua)
        tab.controller.history.select(row: 0, scroll: true)
        tab.controller.openFile(file("one.txt"))
        try await waitUntil { self.diff.hunkCount == 3 }
        window.layoutIfNeeded()
    }

    override func tearDown() async throws {
        window.close()
        tab.context.lifecycle.close()
        fixture.remove()
    }

    /// Where the changes of the whole file start.
    private var changeStarts: [Int] { diff.text.text.hunks.map(\.line) }

    private func file(_ name: String) -> FileSelection { FileSelection(path: name, originalPath: nil, source: .unstaged) }

    private func press(_ character: String, code: Int) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: UInt16(code)))
        window.sendEvent(event)
    }

    private func showWholeFile() async throws {
        diff.switchMode(to: .file, of: diff.files[0])
        try await waitUntil { self.diff.text.text.hunks[0].hasHeader == false }
        window.layoutIfNeeded()
    }

    func testTheSettingWrapsTheDiffAndTheWholeFile() async throws {
        let settings = tab.context.settings
        settings.wrapsLines = false
        window.layoutIfNeeded()
        let flat = diff.viewer.contentHeight
        diff.text.scrollToTop(hunk: 1)

        settings.wrapsLines = true
        window.layoutIfNeeded()
        XCTAssertGreaterThan(diff.viewer.contentHeight, flat)
        XCTAssertFalse(diff.viewer.scroll.hasHorizontalScroller)
        XCTAssertLessThanOrEqual(diff.viewer.textView.frame.width, diff.viewer.scroll.contentView.bounds.width)
        XCTAssertEqual(diff.viewer.topOffset, diff.text.offset(ofHunk: 1), accuracy: 1, "the second hunk stays at the top")
        try checkHeaders("in the wrapped diff")

        // Every hunk replaces twenty lines; the marks of the added ones span all their rows.
        let positions = diff.viewer.linePositions
        let lines = diff.files[0].shownLines(ofHunk: 0)
        let firstAdded = try XCTUnwrap(lines.firstIndex { $0.kind == .added })
        let lastAdded = try XCTUnwrap(lines.lastIndex { $0.kind == .added })
        let first = diff.lines(ofHunk: 0).lowerBound
        let mark = try XCTUnwrap(diff.text.overview.marks.runs.first { $0.kind == .added })
        XCTAssertEqual(mark.minY, positions.y(ofLine: first + firstAdded), accuracy: 0.5)
        XCTAssertEqual(mark.maxY, positions.y(ofLine: first + lastAdded + 1), accuracy: 0.5)
        XCTAssertGreaterThan(positions.rowCount(ofLine: first + firstAdded), 1)

        diff.switchMode(to: .file, of: diff.files[0])
        try await waitUntil { self.diff.text.text.hunks[0].hasHeader == false }
        window.layoutIfNeeded()
        XCTAssertEqual(diff.viewer.topLine, changeStarts.first, "opens at the first change")
        diff.jumpToHunk(forward: true)
        XCTAssertEqual(diff.viewer.topLine, changeStarts[1])

        settings.wrapsLines = false
        diff.switchMode(to: .diff, of: diff.files[0])
        try await waitUntil { self.diff.text.text.hunks[0].hasHeader }
        window.layoutIfNeeded()
        XCTAssertEqual(diff.viewer.contentHeight, flat)
        XCTAssertTrue(diff.viewer.scroll.hasHorizontalScroller)
    }

    /// The toggle in a file's header shows and changes the setting of every file.
    func testTheDiffHeadersTogglesFollowAndChangeTheSetting() {
        let header = diff.header.toggles
        let last = header.segmentCount - 1
        XCTAssertTrue(header.isSelected(forSegment: last), "a new tab shows the stored setting")
        for expected in [false, true] {
            header.selectedSegment = last
            header.setSelected(expected, forSegment: last)
            header.sendAction(header.action, to: header.target)
            XCTAssertEqual(tab.context.settings.wrapsLines, expected)
            XCTAssertEqual(header.isSelected(forSegment: last), expected)
        }
    }

    func testSelectedLinesOfAWrappedHunkAreStaged() async throws {
        let viewer = diff.viewer
        let added = try XCTUnwrap(diff.files[0].shownLines(ofHunk: 0).firstIndex { $0.kind == .added })
        let document = try XCTUnwrap(viewer.content?.document)
        // A few characters in the line's second row select the line.
        let range = document.range(ofLine: diff.lines(ofHunk: 0).lowerBound + added)
        viewer.textView.selectionManager.setSelectedRange(NSRange(location: NSMaxRange(range) - 5, length: 3))
        XCTAssertEqual(diff.text.selectedLines, [0: [added]])
        diff.runHunkAction(0)
        try await waitUntil { (try? self.fixture.repo.git("diff", "--cached", "--numstat")).map { "\($0)".contains("1\t0\tone.txt") } == true }
    }

    func testJAndKStepToWrappedHunksAndChanges() async throws {
        XCTAssertTrue(window.makeFirstResponder(diff.viewer.textView))
        for (key, code, hunk) in [("j", kVK_ANSI_J, 0), ("j", kVK_ANSI_J, 1), ("j", kVK_ANSI_J, 2), ("k", kVK_ANSI_K, 1)] {
            try press(key, code: code)
            XCTAssertEqual(diff.text.currentHunk, hunk)
            XCTAssertEqual(diff.viewer.topOffset, diff.text.offset(ofHunk: hunk), accuracy: 1)
        }
        try await showWholeFile()
        XCTAssertTrue(window.makeFirstResponder(diff.viewer.textView))
        for (key, code, change) in [("j", kVK_ANSI_J, 1), ("j", kVK_ANSI_J, 2), ("k", kVK_ANSI_K, 1)] {
            try press(key, code: code)
            XCTAssertEqual(diff.viewer.topLine, changeStarts[change])
        }
    }

    /// The strip's marks and the scroll position it jumps to count the rows of wrapped lines.
    func testTheOverviewStripJumpsToTheLinesBesideAMark() async throws {
        func jump(_ ruler: OverviewRuler, in scroll: NSScrollView) throws {
            let scroller = try XCTUnwrap(ruler.subviews.compactMap { $0 as? OverviewScroller }.first)
            let run = try XCTUnwrap(ruler.marks.runs.last { $0.kind == .added })
            let middle = (run.minY + run.maxY) / 2
            let area = scroller.markArea
            ruler.scroll(toStripY: scroller.frame.minY + area.minY + middle * ruler.scale(forHeight: area.height))
            let visible = scroll.contentView.bounds
            let expected = min(middle - visible.height / 2, try XCTUnwrap(scroll.documentView).frame.height - visible.height)
            XCTAssertEqual(visible.minY, expected, accuracy: 2)
        }
        try jump(diff.text.overview, in: diff.viewer.scroll)
        window.layoutIfNeeded()
        try checkRows(diff.viewer, "after the jump")
        try await showWholeFile()
        try jump(diff.text.overview, in: diff.viewer.scroll)
        XCTAssertTrue(diff.viewer.visibleLines().contains { $0.line == changeStarts[2] + 30 })
    }

    // MARK: A changing width

    /// Every row in view is drawn once, where the counted heights put it.
    private func checkRows(_ viewer: TextViewer, _ message: String) throws {
        let visible = viewer.textView.visibleRect
        guard visible.height > 0 else { return }
        let positions = viewer.linePositions
        var expected: [CGFloat] = []
        for line in positions.line(at: visible.minY)...positions.line(at: visible.maxY - 1) {
            for row in 0..<positions.rowCount(ofLine: line) { expected.append(positions.y(ofLine: line) + CGFloat(row) * Theme.TextViewer.lineHeight) }
        }
        let inView = { (y: CGFloat) in y < visible.maxY - 1 && y + Theme.TextViewer.lineHeight > visible.minY + 1 }
        let drawn = viewer.textView.subviews.filter { $0 is LineFragmentView && !$0.isHidden }.map(\.frame.minY).filter(inView).sorted()
        let wanted = expected.filter(inView)
        XCTAssertEqual(drawn.count, wanted.count, message)
        for (drawn, wanted) in zip(drawn, wanted) { XCTAssertEqual(drawn, wanted, accuracy: 1, message) }
    }

    /// Every header in view sits in the room its line keeps.
    private func checkHeaders(_ message: String) throws {
        for hunk in 0..<diff.hunkCount {
            guard let header = diff.text.header(ofHunk: hunk) else { continue }
            XCTAssertEqual(header.frame.minY, diff.y(ofLine: diff.text.text.hunks[hunk].line) - diff.viewer.topOffset, accuracy: 0.5, message)
        }
    }

    /// The widths of a window edge dragged in and out again.
    private static let widths = Array(stride(from: CGFloat(1100), through: 760, by: -7)) + Array(stride(from: CGFloat(760), through: 1300, by: 11)) + [1100]

    /// Shows a line of a hunk at the top and drags the window's edge.
    private func checkResizing(line: Int) throws {
        let viewer = diff.viewer
        viewer.scrollToTop(line: line, resettingSideways: false)
        for width in Self.widths {
            window.setContentSize(CGSize(width: width, height: 600))
            window.layoutIfNeeded()
            XCTAssertEqual(viewer.topOffset, diff.y(ofLine: line), accuracy: 1, "at \(width)")
            try checkRows(viewer, "at \(width)")
            try checkHeaders("at \(width)")
        }
    }

    func testResizingStepByStepKeepsTheTopLineOfTheHunks() throws {
        try checkResizing(line: diff.lines(ofHunk: 1).lowerBound + 24)
    }

    func testResizingStepByStepKeepsTheTopLineOfTheWholeFile() async throws {
        try await showWholeFile()
        try checkResizing(line: changeStarts[1] + 25)
    }

    func testResizingStepByStepKeepsTheTopLineOfSeveralFiles() async throws {
        tab.controller.openFiles([file("one.txt"), file("two.txt")])
        try await waitUntil { self.diff.files.count == 2 }
        window.layoutIfNeeded()
        // The second hunk of the second file.
        let line = diff.lines(ofHunk: 4).lowerBound + 24
        try checkResizing(line: line)
        tab.context.settings.wrapsLines = false
        window.layoutIfNeeded()
        XCTAssertEqual(diff.viewer.topOffset, diff.y(ofLine: line), accuracy: 1, "without wrapping")
    }

    // MARK: Tabs

    /// A tab in the background is out of the window: the setting reaches it there, and the window can have another width when it comes back.
    func testATabInTheBackgroundRewrapsAndKeepsItsPlace() throws {
        let container = TabContentView()
        window.contentView = container
        container.show(tab.controller.view)
        window.setContentSize(CGSize(width: 1100, height: 600))
        window.layoutIfNeeded()
        diff.text.scrollToTop(hunk: 1)
        for (wraps, width) in [(false, 1100), (true, 1100), (true, 850), (false, 1000), (true, 1200)] as [(Bool, CGFloat)] {
            container.show(NSView())
            window.layoutIfNeeded()
            tab.context.settings.wrapsLines = wraps
            window.setContentSize(CGSize(width: width, height: 600))
            window.layoutIfNeeded()
            container.show(tab.controller.view)
            window.layoutIfNeeded()
            let message = "\(wraps ? "wrapped" : "not wrapped") at \(width)"
            XCTAssertEqual(diff.viewer.topOffset, diff.text.offset(ofHunk: 1), accuracy: 1, message)
            XCTAssertEqual(diff.viewer.scroll.hasHorizontalScroller, !wraps, message)
            try checkRows(diff.viewer, message)
            try checkHeaders(message)
        }
    }
}
