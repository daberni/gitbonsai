import AppKit
import XCTest
import GitEngine
@testable import GitBonsai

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
        try repo.write("a.txt", wide)
        try repo.write("b.txt", wide.replacingOccurrences(of: "word", with: "other"))
        try repo.write("c.txt", (0..<20).map { "short \($0)" }.joined(separator: "\n") + "\n")
        tab = TabFixture(repo)
        try await tab.load()
        controller = RepositoryViewController(context: tab.context)
        window = Snapshot.window(for: controller.view, size: CGSize(width: 1000, height: 600), appearance: .aqua)
        controller.history.select(row: 0, scroll: true)
        try await Task.sleep(for: .milliseconds(600))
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
}
