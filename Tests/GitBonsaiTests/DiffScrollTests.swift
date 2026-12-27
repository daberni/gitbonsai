import GitBonsaiTestSupport
import AppKit
import XCTest
import GitEngine
@testable import GitBonsai
@testable import GitBonsaiCore

/// Where the diff starts when another file is selected.
@MainActor
final class DiffScrollTests: XCTestCase {
    private var repo: FixtureRepo!
    private var tab: TabFixture!
    private var controller: RepositoryViewController!
    private var window: NSWindow!

    override func setUp() async throws {
        repo = try FixtureRepo(name: "diff-scroll")
        let wide = (0..<20).map { "line \($0) " + String(repeating: "word ", count: 80) }.joined(separator: "\n") + "\n"
        try repo.commit("base", file: "a.txt", contents: "a\n")
        try repo.commit("base b", file: "b.txt", contents: "b\n")
        try repo.commit("base c", file: "c.txt", contents: "c\n")
        let long = (0..<300).map { "line \($0)" }
        try repo.commit("base d", file: "d.txt", contents: long.joined(separator: "\n") + "\n")
        try repo.write("a.txt", wide)
        try repo.write("b.txt", wide.replacingOccurrences(of: "word", with: "other"))
        try repo.write("c.txt", (0..<20).map { "short \($0)" }.joined(separator: "\n") + "\n")
        // Three hunks, each taller than the view.
        try repo.write("d.txt", long.enumerated().map { index, line in [20, 120, 220].contains { (index - $0) >= 0 && (index - $0) < 30 } ? line + " changed" : line }.joined(separator: "\n") + "\n")
        tab = TabFixture(repo)
        try await tab.load()
        controller = tab.controller
        window = Snapshot.window(for: controller.view, size: CGSize(width: 1000, height: 600), appearance: .aqua)
        controller.history.select(row: 0, scroll: true)
    }

    override func tearDown() async throws {
        window.close()
        tab.context.lifecycle.close()
        repo.remove()
    }

    private func open(_ path: String) async throws {
        controller.openFile(FileSelection(path: path, originalPath: nil, source: .unstaged))
        try await waitUntil { self.controller.diff.selection?.path == path && self.controller.diff.hunks.viewer(ofHunk: 0) != nil }
    }

    /// The hunk header above the first line is no unchanged part of the file.
    func testTheOverviewOfANewFileIsMarkedFromTopToBottom() async throws {
        try repo.write("new.txt", (0..<200).map { "line \($0)" }.joined(separator: "\n") + "\n")
        try await tab.load()
        controller.openFile(FileSelection(path: "new.txt", originalPath: nil, source: .untracked))
        try await waitUntil { self.controller.diff.hunks.viewer(ofHunk: 0) != nil }
        let diff = controller.diff
        XCTAssertEqual(diff.hunksOverview.marks.runs, [OverviewMarks.Run(kind: .added, minY: 0, maxY: diff.hunks.contentHeight)])

        // A change in the first line of a file that goes on unchanged stays beside its line.
        try repo.write("d.txt", (0..<300).map { $0 == 0 ? "changed" : "line \($0)" }.joined(separator: "\n") + "\n")
        try await tab.load()
        try await open("d.txt")
        XCTAssertEqual(diff.hunksOverview.marks.runs.first?.minY, diff.hunks.linesOffset(ofHunk: 0))
    }

    func testAnotherFileStartsAtTheLeft() async throws {
        try await open("a.txt")
        let diff = try XCTUnwrap(controller.diff)
        diff.scroll.contentView.scroll(to: NSPoint(x: 400, y: 0))
        diff.scroll.reflectScrolledClipView(diff.scroll.contentView)
        XCTAssertEqual(diff.scroll.contentView.bounds.minX, 400)
        try await open("b.txt")
        XCTAssertEqual(diff.scroll.contentView.bounds.minX, 0, "the scroll view")
        XCTAssertEqual(diff.hunks.viewer(ofHunk: 0)?.sidewaysOffset, 0, "the hunk's text")
    }

    /// A narrower file shrinks the document while the old offset is still in place; its hunks must not keep that offset.
    func testANarrowerFileStartsAtTheLeft() async throws {
        try await open("a.txt")
        let diff = try XCTUnwrap(controller.diff)
        diff.scroll.contentView.scroll(to: NSPoint(x: 1500, y: 0))
        diff.scroll.reflectScrolledClipView(diff.scroll.contentView)
        try await open("c.txt")
        let viewer = try XCTUnwrap(diff.hunks.viewer(ofHunk: 0))
        XCTAssertEqual(diff.scroll.contentView.bounds.minX, 0, "the scroll view")
        XCTAssertEqual(viewer.superview?.frame.minX, 0, "the hunk with its line numbers")
        XCTAssertEqual(viewer.sidewaysOffset, 0, "the hunk's text")
    }

    func testAnotherFileStartsAtTheLeftAfterScrollingInsideAHunk() async throws {
        try await open("a.txt")
        let diff = try XCTUnwrap(controller.diff)
        let viewer = try XCTUnwrap(diff.hunks.viewer(ofHunk: 0))
        viewer.scroll.contentView.scroll(to: NSPoint(x: 400, y: 0))
        viewer.scroll.reflectScrolledClipView(viewer.scroll.contentView)
        try await waitUntil { diff.scroll.contentView.bounds.minX == 400 }
        try await open("b.txt")
        XCTAssertEqual(diff.scroll.contentView.bounds.minX, 0, "the scroll view")
        XCTAssertEqual(diff.hunks.viewer(ofHunk: 0)?.sidewaysOffset, 0, "the hunk's text")
    }

    func testAnotherFileStartsAtTheLeftInTheWholeFile() async throws {
        try await open("a.txt")
        let diff = try XCTUnwrap(controller.diff)
        diff.switchMode(to: .file)
        try await waitUntil { !diff.fileViewer.isHidden }
        diff.fileViewer.sidewaysOffset = 400
        XCTAssertEqual(diff.fileViewer.sidewaysOffset, 400)
        controller.openFile(FileSelection(path: "b.txt", originalPath: nil, source: .unstaged))
        try await waitUntil { diff.selection?.path == "b.txt" && !diff.fileViewer.isHidden }
        XCTAssertEqual(diff.fileViewer.sidewaysOffset, 0)
    }

    /// The diff's clip view reaches under the panels and the overview ruler beside the hunks; a selection dragged past the hunks' visible text scrolls sideways before the pointer leaves the clip view.
    func testDraggingPastTheVisibleTextScrollsSideways() async throws {
        try await open("a.txt")
        let diff = try XCTUnwrap(controller.diff)
        let clip = diff.scroll.contentView
        let textEdge = clip.bounds.maxX - diff.hunks.sideInsets.trailing - diff.scroll.contentInsets.right
        let point = NSPoint(x: textEdge + 6, y: clip.bounds.midY)
        XCTAssertLessThan(point.x, clip.bounds.maxX, "inside the clip view")
        let location = diff.hunks.convert(point, to: nil)
        let drag = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDragged, location: location, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        XCTAssertTrue(diff.hunks.autoscroll(with: drag))
        XCTAssertEqual(clip.bounds.minX, 6)
    }

    private func scroll(_ scroll: NSScrollView, toY y: CGFloat) {
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    func testTheHunkAtTheTopKeepsItsHeaderPinned() async throws {
        try await open("d.txt")
        let diff = try XCTUnwrap(controller.diff)
        let hunks = diff.hunks
        XCTAssertEqual(hunks.hunkCount, 3)
        diff.scrollToTop(hunk: 1)
        XCTAssertNil(hunks.stickyHunk, "a jump shows the hunk's own header")
        scroll(diff.scroll, toY: hunks.offset(ofHunk: 1) + 200)
        XCTAssertEqual(hunks.stickyHunk, 1)
        XCTAssertFalse(hunks.stickyHeader.isHidden)
        XCTAssertEqual(hunks.stickyHeader.frame.minY, diff.scroll.contentView.bounds.minY)
        XCTAssertEqual(hunks.stickyHeader.action.title, "Stage Hunk", "the pinned header carries the hunk's buttons")
        scroll(diff.scroll, toY: hunks.offset(ofHunk: 2) - 10)
        XCTAssertEqual(hunks.stickyHunk, 1)
        XCTAssertEqual(hunks.stickyHeader.frame.maxY, hunks.offset(ofHunk: 2), "the next header pushes it up")
        scroll(diff.scroll, toY: 0)
        XCTAssertNil(hunks.stickyHunk)
        XCTAssertTrue(hunks.stickyHeader.isHidden)
    }

    func testThePinnedHeaderFollowsTheStackOfFiles() async throws {
        controller.openFiles(["c.txt", "d.txt"].map { FileSelection(path: $0, originalPath: nil, source: .unstaged) })
        let stacked = controller.stackedDiff
        try await waitUntil { stacked.parts.count == 2 && stacked.parts[1].hunks.hunkCount == 3 }
        let part = stacked.parts[1]
        let outer = try XCTUnwrap(part.view.enclosingScrollView)
        try await waitUntil { part.view.frame.height > 1000 }
        let hunkTop = part.hunks.convert(CGPoint(x: 0, y: part.hunks.offset(ofHunk: 1)), to: outer.documentView).y
        scroll(outer, toY: hunkTop + 200)
        XCTAssertEqual(part.hunks.stickyHunk, 1)
        XCTAssertEqual(stacked.parts[0].hunks.stickyHunk, nil, "the file above is out of view")
        let pinnedTop = part.hunks.convert(part.hunks.stickyHeader.frame.origin, to: outer.documentView).y
        XCTAssertEqual(pinnedTop, outer.contentView.bounds.minY, accuracy: 0.5)
    }
}
