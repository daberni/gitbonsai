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
        try await waitUntil { self.diff.hunks.viewer(ofHunk: 0) != nil }
        window.layoutIfNeeded()
    }

    override func tearDown() async throws {
        window.close()
        tab.context.lifecycle.close()
        fixture.remove()
    }

    private func file(_ name: String) -> FileSelection { FileSelection(path: name, originalPath: nil, source: .unstaged) }

    private func press(_ character: String, code: Int) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: UInt16(code)))
        window.sendEvent(event)
    }

    private func showWholeFile() async throws {
        diff.switchMode(to: .file)
        try await waitUntil { self.diff.pane == .file }
        window.layoutIfNeeded()
    }

    func testTheSettingWrapsTheDiffAndTheWholeFile() async throws {
        let settings = tab.context.settings
        settings.wrapsLines = false
        window.layoutIfNeeded()
        let flat = diff.hunks.contentHeight
        diff.scrollToTop(hunk: 1)

        settings.wrapsLines = true
        window.layoutIfNeeded()
        XCTAssertGreaterThan(diff.hunks.contentHeight, flat)
        XCTAssertFalse(diff.scroll.hasHorizontalScroller)
        XCTAssertLessThanOrEqual(diff.hunks.frame.width, diff.scroll.contentView.bounds.width)
        XCTAssertEqual(diff.scroll.contentView.bounds.minY, diff.hunks.offset(ofHunk: 1), accuracy: 1, "the second hunk stays at the top")
        let slot = try XCTUnwrap(diff.hunks.viewer(ofHunk: 1))
        XCTAssertEqual(slot.linePositions, diff.hunks.linePositions(ofHunk: 1))
        XCTAssertEqual(slot.frame.height, slot.contentHeight, accuracy: 1)
        XCTAssertEqual(slot.convert(NSPoint.zero, to: diff.hunks).y, diff.hunks.linesOffset(ofHunk: 1), accuracy: 1)

        // Every hunk replaces twenty lines; the marks of the added ones span all their rows.
        let positions = diff.hunks.linePositions(ofHunk: 0)
        let lines = diff.shownLines(ofHunk: 0)
        let firstAdded = try XCTUnwrap(lines.firstIndex { $0.kind == .added })
        let lastAdded = try XCTUnwrap(lines.lastIndex { $0.kind == .added })
        let top = diff.hunks.linesOffset(ofHunk: 0)
        let mark = try XCTUnwrap(diff.hunksOverview.marks.runs.first { $0.kind == .added })
        XCTAssertEqual(mark.minY, top + positions.y(ofLine: firstAdded), accuracy: 0.5)
        XCTAssertEqual(mark.maxY, top + positions.y(ofLine: lastAdded + 1), accuracy: 0.5)
        XCTAssertGreaterThan(positions.rowCount(ofLine: firstAdded), 1)

        diff.switchMode(to: .file)
        try await waitUntil { self.diff.pane == .file }
        window.layoutIfNeeded()
        XCTAssertEqual(diff.fileViewer.topLine, diff.hunkStarts.first, "opens at the first change")
        diff.jumpToChange(forward: true)
        XCTAssertEqual(diff.fileViewer.topLine, diff.hunkStarts[1])

        settings.wrapsLines = false
        diff.switchMode(to: .diff)
        try await waitUntil { self.diff.pane == .hunks }
        window.layoutIfNeeded()
        XCTAssertEqual(diff.hunks.contentHeight, flat)
        XCTAssertTrue(diff.scroll.hasHorizontalScroller)
    }

    /// The toggles in the header of one file and in the bar of several show and change the same setting.
    func testTheDiffHeadersTogglesFollowAndChangeTheSetting() {
        let header = diff.header.toggles
        let last = header.segmentCount - 1
        let bar = tab.controller.stackedDiff.bar.toggles
        XCTAssertTrue(header.isSelected(forSegment: last), "a new tab shows the stored setting")
        XCTAssertTrue(bar.isSelected(forSegment: 0), "a new tab shows the stored setting")
        for (pressed, segment) in [(header, last), (bar, 0)] {
            for expected in [false, true] {
                pressed.selectedSegment = segment
                pressed.setSelected(expected, forSegment: segment)
                pressed.sendAction(pressed.action, to: pressed.target)
                XCTAssertEqual(tab.context.settings.wrapsLines, expected)
                XCTAssertEqual(header.isSelected(forSegment: last), expected)
                XCTAssertEqual(bar.isSelected(forSegment: 0), expected)
            }
        }
    }

    func testSelectedLinesOfAWrappedHunkAreStaged() async throws {
        let viewer = try XCTUnwrap(diff.hunks.viewer(ofHunk: 0))
        let added = try XCTUnwrap(diff.shownLines(ofHunk: 0).firstIndex { $0.kind == .added })
        let document = try XCTUnwrap(viewer.content?.document)
        // A few characters in the line's second row select the line.
        let range = document.range(ofLine: added)
        viewer.textView.selectionManager.setSelectedRange(NSRange(location: NSMaxRange(range) - 5, length: 3))
        XCTAssertEqual(diff.hunks.selectedLines(ofHunk: 0), [added])
        diff.runHunkAction(0)
        try await waitUntil { (try? self.fixture.repo.git("diff", "--cached", "--numstat")).map { "\($0)".contains("1\t0\tone.txt") } == true }
    }

    func testJAndKStepToWrappedHunksAndChanges() async throws {
        XCTAssertTrue(window.makeFirstResponder(try XCTUnwrap(diff.hunks.viewer(ofHunk: 0)).textView))
        for (key, code, hunk) in [("j", kVK_ANSI_J, 0), ("j", kVK_ANSI_J, 1), ("j", kVK_ANSI_J, 2), ("k", kVK_ANSI_K, 1)] {
            try press(key, code: code)
            XCTAssertEqual(diff.hunks.currentHunk, hunk)
            XCTAssertEqual(diff.scroll.contentView.bounds.minY, diff.hunks.offset(ofHunk: hunk), accuracy: 1)
        }
        try await showWholeFile()
        XCTAssertTrue(window.makeFirstResponder(diff.fileViewer.textView))
        for (key, code, change) in [("j", kVK_ANSI_J, 1), ("j", kVK_ANSI_J, 2), ("k", kVK_ANSI_K, 1)] {
            try press(key, code: code)
            XCTAssertEqual(diff.fileViewer.topLine, diff.hunkStarts[change])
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
        try jump(diff.hunksOverview, in: diff.scroll)
        window.layoutIfNeeded()
        try checkHunks("after the jump")
        try await showWholeFile()
        try jump(diff.fileOverview, in: diff.fileViewer.scroll)
        XCTAssertTrue(diff.fileViewer.visibleLines().contains { $0.line == diff.hunkStarts[2] + 30 })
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

    private func checkHunks(_ message: String) throws {
        for hunk in 0..<diff.hunks.hunkCount {
            guard let viewer = diff.hunks.viewer(ofHunk: hunk) else { continue }
            XCTAssertEqual(viewer.convert(NSPoint.zero, to: diff.hunks).y, diff.hunks.linesOffset(ofHunk: hunk), accuracy: 0.5, message)
            XCTAssertEqual(viewer.linePositions, diff.hunks.linePositions(ofHunk: hunk), message)
            try checkRows(viewer, message)
        }
    }

    /// The widths of a window edge dragged in and out again.
    private static let widths = Array(stride(from: CGFloat(1100), through: 760, by: -7)) + Array(stride(from: CGFloat(760), through: 1300, by: 11)) + [1100]

    func testResizingStepByStepKeepsTheTopLineOfTheHunks() throws {
        let line = 24
        let top = { self.diff.hunks.linesOffset(ofHunk: 1) + self.diff.hunks.linePositions(ofHunk: 1).y(ofLine: line) }
        diff.scroll.contentView.scroll(to: NSPoint(x: 0, y: top()))
        window.layoutIfNeeded()
        for width in Self.widths {
            window.setContentSize(CGSize(width: width, height: 600))
            window.layoutIfNeeded()
            XCTAssertEqual(diff.scroll.contentView.bounds.minY, top(), accuracy: 1, "at \(width)")
            try checkHunks("at \(width)")
        }
    }

    func testResizingStepByStepKeepsTheTopLineOfTheWholeFile() async throws {
        try await showWholeFile()
        let viewer = diff.fileViewer
        let line = diff.hunkStarts[1] + 25
        viewer.scrollToTop(line: line, resettingSideways: false)
        for width in Self.widths {
            window.setContentSize(CGSize(width: width, height: 600))
            window.layoutIfNeeded()
            XCTAssertEqual(viewer.topOffset, viewer.linePositions.y(ofLine: line), accuracy: 1, "at \(width)")
            try checkRows(viewer, "at \(width)")
        }
    }

    func testResizingStepByStepKeepsTheTopLineAndTheHeightsOfStackedFiles() async throws {
        let stack = tab.controller.stackedDiff
        tab.controller.openFiles([file("one.txt"), file("two.txt")])
        try await waitUntil { stack.parts.count == 2 && stack.parts.allSatisfy { $0.hunks.viewer(ofHunk: 2) != nil } }
        window.layoutIfNeeded()
        let part = stack.parts[1]
        let scroll = try XCTUnwrap(part.view.enclosingScrollView)
        let top = { part.hunks.convert(NSPoint(x: 0, y: part.hunks.linesOffset(ofHunk: 1) + part.hunks.linePositions(ofHunk: 1).y(ofLine: 24)), to: scroll.documentView).y }
        func check(_ message: String) {
            XCTAssertEqual(scroll.contentView.bounds.minY, top(), accuracy: 1, message)
            // Without the horizontal scroller, which takes space of its own where scroll bars always show.
            for part in stack.parts { XCTAssertEqual(part.scroll.contentSize.height, part.hunks.contentHeight, accuracy: 1, message) }
        }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: top()))
        window.layoutIfNeeded()
        for width in Self.widths {
            window.setContentSize(CGSize(width: width, height: 600))
            window.layoutIfNeeded()
            check("at \(width)")
            for hunk in 0..<3 { try checkRows(try XCTUnwrap(part.hunks.viewer(ofHunk: hunk)), "at \(width)") }
        }
        tab.context.settings.wrapsLines = false
        window.layoutIfNeeded()
        check("without wrapping")
    }

    // MARK: Tabs

    /// A tab in the background is out of the window: the setting reaches it there, and the window can have another width when it comes back.
    func testATabInTheBackgroundRewrapsAndKeepsItsPlace() throws {
        let container = TabContentView()
        window.contentView = container
        container.show(tab.controller.view)
        window.setContentSize(CGSize(width: 1100, height: 600))
        window.layoutIfNeeded()
        diff.scrollToTop(hunk: 1)
        for (wraps, width) in [(false, 1100), (true, 1100), (true, 850), (false, 1000), (true, 1200)] as [(Bool, CGFloat)] {
            container.show(NSView())
            window.layoutIfNeeded()
            tab.context.settings.wrapsLines = wraps
            window.setContentSize(CGSize(width: width, height: 600))
            window.layoutIfNeeded()
            container.show(tab.controller.view)
            window.layoutIfNeeded()
            let message = "\(wraps ? "wrapped" : "not wrapped") at \(width)"
            XCTAssertEqual(diff.scroll.contentView.bounds.minY, diff.hunks.offset(ofHunk: 1), accuracy: 1, message)
            XCTAssertEqual(diff.scroll.hasHorizontalScroller, !wraps, message)
            try checkHunks(message)
        }
    }
}
