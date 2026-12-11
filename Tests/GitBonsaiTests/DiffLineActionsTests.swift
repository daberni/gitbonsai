import GitBonsaiTestSupport
import AppKit
import XCTest
import GitEngine
@testable import GitBonsai
@testable import GitBonsaiCore

/// Text selected in a hunk of the "Diff" mode: what Copy takes, and that the hunk's buttons and menu then act on the selected lines only.
@MainActor
final class DiffLineActionsTests: XCTestCase {
    private var repo: FixtureRepo!
    private var tab: TabFixture!
    private var controller: RepositoryViewController!
    private var window: NSWindow!

    override func setUp() async throws {
        repo = try FixtureRepo(name: "diff-lines")
        try repo.commit("base", file: "f.txt", contents: "one\ntwo\nthree\nfour\n")
        try repo.write("f.txt", "ONE\ntwo\nTHREE\nfour\n")
        tab = TabFixture(repo)
        try await tab.load()
        controller = tab.controller
        window = Snapshot.window(for: controller.view, size: CGSize(width: 1000, height: 600), appearance: .aqua)
        // The history selects its first row once it shows, which would close a diff opened before.
        controller.history.select(row: 0, scroll: true)
        try await Task.sleep(for: .milliseconds(600))
        controller.openFile(FileSelection(path: "f.txt", originalPath: nil, source: .unstaged))
        try await waitUntil { self.controller.diff.hunks.viewer(ofHunk: 0) != nil && self.controller.diff.selection != nil }
    }

    override func tearDown() async throws {
        window.close()
        tab.context.lifecycle.close()
        repo.remove()
    }

    /// Selects from the start of the line `from` to the end of the line `to` in the first hunk.
    private func select(from: String, to: String) throws -> TextViewer {
        let viewer = try XCTUnwrap(controller.diff.hunks.viewer(ofHunk: 0))
        let text = viewer.textView.string as NSString
        let start = text.range(of: from).location
        let end = NSMaxRange(text.range(of: to))
        viewer.textView.selectionManager.setSelectedRanges([NSRange(location: start, length: end - start)])
        return viewer
    }

    func testCopyTakesTheCodeWithoutSignsOrNumbers() throws {
        let viewer = try select(from: "one", to: "ONE")
        XCTAssertEqual(viewer.selectedText, "one\nONE")
    }

    func testHunkButtonStagesOnlyTheSelectedLines() async throws {
        _ = try select(from: "one", to: "ONE")
        XCTAssertEqual(controller.diff.hunks.header(ofHunk: 0)?.action.title, "Stage Lines")
        controller.diff.runHunkAction(0)
        try await waitUntil { (try? self.repo.git("show", ":f.txt")) == "ONE\ntwo\nthree\nfour" }
        XCTAssertEqual(try repo.git("diff", "--cached", "--numstat"), "1\t1\tf.txt")
    }

    func testDiscardAsksAndKeepsTheOtherChange() async throws {
        let viewer = try select(from: "three", to: "THREE")
        let discard = try XCTUnwrap(viewer.contextMenuItems?(nil).first { $0.title == "Discard Lines…" })
        tab.prompter.replies = [.confirm]
        _ = discard.target?.perform(discard.action, with: discard)
        try await waitUntil { (try? String(contentsOf: self.repo.url.appendingPathComponent("f.txt"), encoding: .utf8)) == "ONE\ntwo\nthree\nfour\n" }
        XCTAssertEqual(tab.prompter.asked, ["Discard selected Lines?"])
    }

    func testOnlyContextLinesSelectedDisablesLineActions() throws {
        let viewer = try select(from: "two", to: "two")
        let header = try XCTUnwrap(controller.diff.hunks.header(ofHunk: 0))
        XCTAssertEqual(header.action.title, "Stage Lines")
        XCTAssertFalse(header.action.isEnabled)
        XCTAssertFalse(header.discard.isEnabled)
        XCTAssertTrue(window.makeFirstResponder(viewer.textView))
        let commands = controller.diff.stagingCommands()
        XCTAssertEqual(commands.map(\.id), [CommandSpec.stageLines.id, CommandSpec.unstageLines.id, CommandSpec.toggleLines.id, CommandSpec.discardLines.id])
        XCTAssertTrue(commands.allSatisfy { !$0.isEnabled })
        XCTAssertEqual(viewer.contextMenuItems?(nil).map(\.isEnabled), [false, false])
    }

    /// Every hunk takes the sideways offset of the diff, and a hunk scrolled by itself, as a drag past its edge does, moves the others along.
    func testHunksScrollSidewaysTogether() async throws {
        let long = String(repeating: "x", count: 400)
        try repo.commit("long", file: "g.txt", contents: (1...30).map { "\($0) \(long)" }.joined(separator: "\n") + "\n")
        try repo.write("g.txt", (1...30).map { $0 == 2 || $0 == 28 ? "changed \($0)" : "\($0) \(long)" }.joined(separator: "\n") + "\n")
        controller.openFile(FileSelection(path: "g.txt", originalPath: nil, source: .unstaged))
        try await waitUntil { self.controller.diff.hunks.hunkCount == 2 && self.controller.diff.hunks.viewer(ofHunk: 1) != nil }
        let scroll = controller.diff.scroll
        scroll.contentView.scroll(to: NSPoint(x: 120, y: 0))
        scroll.reflectScrolledClipView(scroll.contentView)
        XCTAssertEqual(controller.diff.hunks.viewer(ofHunk: 0)?.sidewaysOffset, 120)
        XCTAssertEqual(controller.diff.hunks.viewer(ofHunk: 1)?.sidewaysOffset, 120)
        controller.diff.hunks.viewer(ofHunk: 1)?.sidewaysOffset = 200
        XCTAssertEqual(scroll.contentView.bounds.minX, 200)
        XCTAssertEqual(controller.diff.hunks.viewer(ofHunk: 0)?.sidewaysOffset, 200)
    }

    /// A drag past the hunk's bottom used to scroll its text up inside the hunk and show empty rows below.
    func testHunkTextStaysAtTheTopOfItsHunk() throws {
        let viewer = try XCTUnwrap(controller.diff.hunks.viewer(ofHunk: 0))
        viewer.scroll.contentView.scroll(to: NSPoint(x: 0, y: 3 * Theme.TextViewer.lineHeight))
        XCTAssertEqual(viewer.scroll.contentView.bounds.minY, 0)
    }

    /// The diff is read again whenever the app becomes active; the same text must keep the hunks, or a click that activates the app ends the selection it starts.
    func testReadingTheSameDiffAgainKeepsTheSelection() async throws {
        let viewer = try select(from: "one", to: "ONE")
        controller.diff.reload()
        try await waitUntil { !self.controller.diff.model.isReading }
        XCTAssertTrue(controller.diff.hunks.viewer(ofHunk: 0) === viewer)
        XCTAssertEqual(viewer.selectedText, "one\nONE")
    }

    func testReadingTheSameFileAgainKeepsTheWholeFileSelection() async throws {
        controller.diff.switchMode(to: .file)
        try await waitUntil { self.controller.diff.fileViewer.content != nil }
        let viewer = controller.diff.fileViewer
        let text = viewer.textView.string as NSString
        viewer.textView.selectionManager.setSelectedRanges([text.range(of: "two")])
        controller.diff.reload()
        try await waitUntil { !self.controller.diff.model.isReading }
        XCTAssertEqual(viewer.selectedText, "two")
        controller.diff.switchMode(to: .diff)
    }
}
