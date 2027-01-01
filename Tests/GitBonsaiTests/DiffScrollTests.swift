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
        try await waitUntil { self.controller.diff.selection?.path == path && self.controller.diff.hunkCount > 0 }
    }

    /// The hunk header above the first line is no unchanged part of the file.
    func testTheOverviewOfANewFileIsMarkedFromTopToBottom() async throws {
        try repo.write("new.txt", (0..<200).map { "line \($0)" }.joined(separator: "\n") + "\n")
        try await tab.load()
        controller.openFile(FileSelection(path: "new.txt", originalPath: nil, source: .untracked))
        try await waitUntil { self.controller.diff.hunkCount > 0 }
        let diff = controller.diff
        XCTAssertEqual(diff.text.overview.marks.runs, [OverviewMarks.Run(kind: .added, minY: 0, maxY: diff.viewer.contentHeight)])

        // A change in the first line of a file that goes on unchanged stays beside its line.
        try repo.write("d.txt", (0..<300).map { $0 == 0 ? "changed" : "line \($0)" }.joined(separator: "\n") + "\n")
        try await tab.load()
        try await open("d.txt")
        XCTAssertEqual(diff.text.overview.marks.runs.first?.minY, diff.y(ofLine: diff.lines(ofHunk: 0).lowerBound))
    }

    func testAnotherFileStartsAtTheLeft() async throws {
        try await open("a.txt")
        let diff = try XCTUnwrap(controller.diff)
        diff.viewer.sidewaysOffset = 400
        XCTAssertEqual(diff.viewer.sidewaysOffset, 400)
        try await open("b.txt")
        XCTAssertEqual(diff.viewer.sidewaysOffset, 0)
    }

    /// A narrower file shrinks the document while the old offset is still in place; the text must not keep that offset.
    func testANarrowerFileStartsAtTheLeft() async throws {
        try await open("a.txt")
        let diff = try XCTUnwrap(controller.diff)
        diff.viewer.sidewaysOffset = 1500
        try await open("c.txt")
        XCTAssertEqual(diff.viewer.sidewaysOffset, 0)
    }

    func testAnotherFileStartsAtTheLeftInTheWholeFile() async throws {
        try await open("a.txt")
        let diff = try XCTUnwrap(controller.diff)
        diff.switchMode(to: .file, of: diff.files[0])
        try await waitUntil { diff.file?.mode == .file && diff.text.text.hunks.first?.hasHeader == false }
        diff.viewer.sidewaysOffset = 400
        XCTAssertEqual(diff.viewer.sidewaysOffset, 400)
        controller.openFile(FileSelection(path: "b.txt", originalPath: nil, source: .unstaged))
        try await waitUntil { diff.selection?.path == "b.txt" }
        XCTAssertEqual(diff.viewer.sidewaysOffset, 0)
    }

    /// The text's clip view reaches under the overview ruler; a selection dragged past the visible text scrolls sideways before the pointer leaves the clip view.
    func testDraggingPastTheVisibleTextScrollsSideways() async throws {
        try await open("a.txt")
        // The diff has loaded, but the window lays it out only in its next display pass; until then the text has no height, and AppKit scrolls by the whole distance from its left edge.
        window.layoutIfNeeded()
        let diff = try XCTUnwrap(controller.diff)
        let viewer = diff.viewer
        let clip = viewer.scroll.contentView
        let textEdge = clip.bounds.maxX - viewer.scroll.contentInsets.right
        let point = NSPoint(x: textEdge + 6, y: clip.bounds.midY)
        XCTAssertLessThan(point.x, clip.bounds.maxX, "inside the clip view")
        let location = clip.convert(point, to: nil)
        let drag = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDragged, location: location, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let before = viewer.sidewaysOffset
        XCTAssertTrue(viewer.textView.autoscroll(with: drag))
        XCTAssertEqual(viewer.sidewaysOffset - before, 6)
    }

    func testTheHunkAtTheTopKeepsItsHeaderPinned() async throws {
        try await open("d.txt")
        let diff = try XCTUnwrap(controller.diff)
        let text = diff.text
        XCTAssertEqual(diff.hunkCount, 3)
        text.scrollToTop(hunk: 1)
        XCTAssertNil(text.stickyHunk, "a jump shows the hunk's own header")
        diff.viewer.scrollText(to: text.offset(ofHunk: 1) + 200)
        XCTAssertEqual(text.stickyHunk, 1)
        XCTAssertEqual(text.pinnedHeader?.frame.minY, 0)
        XCTAssertEqual(text.pinnedHeader?.action.title, "Stage Hunk", "the pinned header carries the hunk's buttons")
        diff.viewer.scrollText(to: text.offset(ofHunk: 2) - 10)
        XCTAssertEqual(text.stickyHunk, 1)
        XCTAssertEqual(text.pinnedHeader?.frame.maxY, 10, "the next header pushes it up")
        diff.viewer.scrollText(to: 0)
        XCTAssertNil(text.pinnedHeader)
    }

    func testThePinnedHeaderFollowsSeveralFiles() async throws {
        controller.openFiles(["c.txt", "d.txt"].map { FileSelection(path: $0, originalPath: nil, source: .unstaged) })
        let diff = try XCTUnwrap(controller.diff)
        try await waitUntil { diff.files.count == 2 }
        // The first hunk is that of c.txt, the next three those of d.txt.
        XCTAssertEqual(diff.hunkCount, 4)
        let text = diff.text
        diff.viewer.scrollText(to: text.offset(ofHunk: 2) + 200)
        XCTAssertEqual(text.stickyHunk, 2)
        XCTAssertEqual(text.pinnedHeader?.frame.minY, 0)
        let end = diff.y(ofLine: text.text.starts[1])
        diff.viewer.scrollText(to: end - 10)
        XCTAssertEqual(text.stickyHunk, 0)
        XCTAssertEqual(text.pinnedHeader?.frame.maxY, 10, "the end of its file pushes it up")
    }

    /// The header of the file at the top stays above the text until the next file's header has slid into its place.
    func testTheFileAtTheTopKeepsItsHeader() async throws {
        controller.openFiles(["c.txt", "d.txt"].map { FileSelection(path: $0, originalPath: nil, source: .unstaged) })
        let diff = try XCTUnwrap(controller.diff)
        try await waitUntil { diff.files.count == 2 }
        window.layoutIfNeeded()
        let text = diff.text
        let height = Theme.Diff.headerHeight
        XCTAssertEqual(text.topFile, 0)
        XCTAssertEqual(diff.header.frame.minY, 0)
        let space = diff.y(ofLine: text.text.starts[1])
        diff.viewer.scrollText(to: space - 1)
        XCTAssertEqual(diff.header.frame.minY, 0)
        diff.viewer.scrollText(to: space + 10)
        XCTAssertEqual(text.topFile, 0)
        XCTAssertEqual(diff.header.frame.minY, -10, "the next file pushes it out")
        diff.viewer.scrollText(to: space + Theme.Diff.stackedGap + height)
        XCTAssertEqual(text.topFile, 1)
        XCTAssertEqual(diff.header.frame.minY, 0)
        for control in [diff.header.close, diff.header.toggles, diff.header.hunkSteps] as [NSView] {
            XCTAssertTrue(control.isHidden, "the bar has what applies to every file")
        }
    }

    /// N and P bring the first line of a file right below its header, and the steps through hunks go on across files.
    func testSteppingThroughFilesLandsBelowTheHeader() async throws {
        controller.openFiles(["c.txt", "d.txt"].map { FileSelection(path: $0, originalPath: nil, source: .unstaged) })
        let diff = try XCTUnwrap(controller.diff)
        try await waitUntil { diff.files.count == 2 }
        window.layoutIfNeeded()
        XCTAssertFalse(diff.text.stepFile(forward: false))
        XCTAssertTrue(diff.text.stepFile(forward: true))
        XCTAssertEqual(diff.viewer.topOffset, diff.text.offset(ofHunk: 1), accuracy: 1)
        XCTAssertFalse(diff.text.stepFile(forward: true))
        diff.jumpToHunk(forward: true)
        XCTAssertEqual(diff.viewer.topOffset, diff.text.offset(ofHunk: 2), accuracy: 1)
        XCTAssertTrue(diff.text.stepFile(forward: false))
        XCTAssertEqual(diff.viewer.topOffset, 0)
        diff.jumpToHunk(forward: true)
        XCTAssertEqual(diff.viewer.topOffset, diff.text.offset(ofHunk: 1), accuracy: 1)
    }
}
