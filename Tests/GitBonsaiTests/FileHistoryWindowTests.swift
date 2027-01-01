import GitBonsaiTestSupport
import AppKit
import GitEngine
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// Where the history window leads: from blamed lines to the commit that made them, and which window a file opens in.
@MainActor
final class FileHistoryWindowTests: XCTestCase {
    private var repo: FixtureRepo!
    private var tab: TabFixture!
    private var added: ObjectName!
    private var edited: ObjectName!

    /// `old.txt` is edited and renamed to `new.txt`; then another file takes the old name.
    override func setUp() async throws {
        repo = try FixtureRepo()
        let lines = (1...8).map { "line \($0)\n" }
        added = try repo.commit("add", file: "old.txt", contents: lines.joined())
        edited = try repo.commit("edit", file: "old.txt", contents: (lines + ["edited\n"]).joined())
        try repo.git("mv", "old.txt", "new.txt")
        try repo.git("commit", "-q", "-m", "rename")
        try repo.commit("another", file: "old.txt", contents: "something else\n")
        tab = TabFixture(repo)
        try await tab.load()
    }

    override func tearDown() async throws {
        tab.controller.fileHistory.closeAll()
        tab.context.lifecycle.close()
        repo.remove()
    }

    private func open(_ path: String, _ source: DiffSource) async throws -> FileHistoryWindowController {
        let history = tab.controller.fileHistory
        history.open(try XCTUnwrap(FileHistoryModel.Start(FileSelection(path: path, originalPath: nil, source: source), status: tab.controller.viewModel.state.status)), blames: true)
        let window = try XCTUnwrap(history.windows.last)
        try await settle(window)
        return window
    }

    private func settle(_ window: FileHistoryWindowController) async throws {
        try await waitUntil { !window.model.isBusy && !window.diff.model.isBusy }
    }

    /// The renaming commit's file starts below a notice.
    private func firstLine(_ window: FileHistoryWindowController) -> Int { window.diff.text.text.main.blocks.first?.lines.lowerBound ?? 0 }

    /// The lines count from the start of the file.
    private func blameTarget(_ window: FileHistoryWindowController, line: Int) throws -> TextViewerSideTarget {
        try XCTUnwrap(window.diff.viewer.content?.sideColumn?.target(line: line + firstLine(window), x: 0))
    }

    func testBlamedLinesLeadToTheirCommit() async throws {
        let window = try await open("new.txt", .unstaged)
        // The renaming commit changed no line, so its blame shows the file all the same.
        XCTAssertEqual(window.diff.file?.fileLines.count, 9)
        let block = try blameTarget(window, line: 8)
        let first = firstLine(window)
        XCTAssertEqual(block.lines, (first + 8)...(first + 8))
        XCTAssertEqual(try blameTarget(window, line: 3).lines, first...(first + 7))

        try XCTUnwrap(block.onClick)()
        try await settle(window)
        XCTAssertEqual(window.model.selected?.id, .commit(edited))
        let shown = try XCTUnwrap(window.diff.viewer.content)
        XCTAssertTrue((firstLine(window)..<shown.document.lineCount).allSatisfy { shown.decoration($0) == nil }, "blame shows the file, not its changes")
        XCTAssertNil(try blameTarget(window, line: 8).onClick, "the shown commit's own lines lead nowhere else")

        let items = try blameTarget(window, line: 8).menuItems()
        XCTAssertEqual(items.first?.title, "Blame previous Version")
        let previous = try XCTUnwrap(items.first)
        _ = previous.target?.perform(try XCTUnwrap(previous.action), with: previous)
        try await settle(window)
        XCTAssertEqual(window.model.selected?.id, .commit(added))
        XCTAssertEqual(try blameTarget(window, line: 0).menuItems().first?.isEnabled, false, "the first version has none before it")
    }

    /// An image stored with Git LFS shows its pointer, which is text.
    func testAnLFSPointerOfAnImageIsBlamed() async throws {
        let pointer = { (digit: String) in "version https://git-lfs.github.com/spec/v1\noid sha256:\(String(repeating: digit, count: 64))\nsize 12345\n" }
        try repo.commit("add logo", file: "logo.png", contents: pointer("a"))
        try repo.commit("edit logo", file: "logo.png", contents: pointer("b"))
        let window = try await open("logo.png", .unstaged)
        XCTAssertEqual(window.diff.file?.showsBlame, true)
        XCTAssertNotNil(window.diff.file?.blame.shown)
    }

    func testAReusedNameGetsAWindowOfItsOwn() async throws {
        let old = try await open("old.txt", .revisions(base: added, target: edited))
        XCTAssertEqual(old.model.path, "new.txt")
        let other = try await open("old.txt", .unstaged)
        XCTAssertFalse(old === other)
        _ = try await open("new.txt", .unstaged)
        XCTAssertEqual(tab.controller.fileHistory.windows.count, 2)
    }
}
