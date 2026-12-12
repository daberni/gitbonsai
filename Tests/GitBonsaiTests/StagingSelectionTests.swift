import GitBonsaiTestSupport
import AppKit
import XCTest
import GitEngine
@testable import GitBonsai
import GitBonsaiCore

/// A file staged or unstaged away from its section hands the selection and the open diff to its neighbour in that section, in one step, however it was staged.
@MainActor
final class StagingSelectionTests: XCTestCase {
    private var repo: FixtureRepo!
    private var tab: TabFixture!
    private var controller: RepositoryViewController!
    private var window: NSWindow!
    /// Every file selection the list handed on, in order.
    private var chosen: [[String]] = []
    private var closed = 0

    override func setUp() async throws {
        repo = try FixtureRepo(name: "staging-selection")
        for name in ["a", "b", "c"] { try repo.commit("add \(name)", file: "\(name).txt", contents: "one\ntwo\n") }
        for name in ["a", "b", "c"] { try repo.write("\(name).txt", "one\nchanged\n") }
        tab = TabFixture(repo)
        try await tab.load()
        controller = tab.controller
        window = Snapshot.window(for: controller.view, size: CGSize(width: 1000, height: 400), appearance: .aqua)
        controller.history.select(row: 0, scroll: true)
        try await waitUntil { self.list?.models.count == 3 }
        let select = controller.detail.files.onSelectFiles
        controller.detail.files.onSelectFiles = { [weak self] files in
            self?.chosen.append(files.map(\.path))
            select?(files)
        }
        let close = controller.diff.onClose
        controller.diff.onClose = { [weak self] in
            self?.closed += 1
            close?()
        }
        controller.openFile(unstaged("b"))
        try await waitUntil { self.controller.diff.selection == self.unstaged("b") && self.controller.diff.shown != nil }
        window.makeFirstResponder(fileTable)
        chosen = []
    }

    override func tearDown() async throws {
        window.close()
        tab.context.lifecycle.close()
        repo.remove()
    }

    func testSpaceSelectsTheNextFileOnce() async throws {
        fileTable?.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)))
        try await assertNextFileShown()
    }

    /// The last file of a section hands over to the one above it; the table must not first pick whatever row now sits at its index.
    func testSpaceOnTheLastFileSelectsTheFileAboveOnce() async throws {
        _ = try repo.git("add", "a.txt")
        _ = await controller.viewModel.loader.reconcile()
        try await waitUntil { self.list?.models.contains { $0.selection == self.staged("a") } == true }
        controller.openFile(unstaged("c"))
        try await waitUntil { self.controller.diff.selection == self.unstaged("c") && self.controller.diff.shown != nil }
        window.makeFirstResponder(fileTable)
        chosen = []
        fileTable?.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)))
        try await waitUntil { self.list?.models.contains { $0.selection == self.staged("c") } == true }
        try await waitUntil { self.controller.diff.selection == self.unstaged("b") && self.controller.diff.shown?.path == "b.txt" }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(controller.detail.files.selectedFiles, [unstaged("b")])
        XCTAssertEqual(chosen, [["b.txt"]], "the file above is chosen once, with nothing in between")
        XCTAssertEqual(closed, 0)
    }

    func testStageButtonSelectsTheNextFile() async throws {
        list?.onAction?([unstaged("b")], .stage)
        try await assertNextFileShown()
    }

    func testStagingTheLastHunkInTheDiffSelectsTheNextFile() async throws {
        controller.diff.runHunkAction(0)
        try await assertNextFileShown()
    }

    func testStagingAllLinesInTheDiffSelectsTheNextFile() async throws {
        let lines = controller.diff.changedLines(IndexSet(0..<10), inHunk: 0)
        controller.diff.runLineAction(lines, inHunk: 0, discarding: false)
        try await assertNextFileShown()
    }

    func testUnstageButtonSelectsTheNextStagedFile() async throws {
        _ = try repo.git("add", "a.txt", "b.txt", "c.txt")
        _ = await controller.viewModel.loader.reconcile()
        try await waitUntil { self.list?.models.allSatisfy { $0.selection.source == .staged } == true }
        controller.openFile(staged("b"))
        try await waitUntil { self.controller.diff.selection == self.staged("b") && self.controller.diff.shown != nil }
        chosen = []
        list?.onAction?([staged("b")], .unstage)
        try await waitUntil { (try? self.repo.git("diff", "--name-only")) == "b.txt" }
        try await waitUntil { self.controller.diff.selection == self.staged("c") && self.controller.diff.shown?.path == "c.txt" }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(controller.detail.files.selectedFiles, [staged("c")])
        XCTAssertEqual(chosen, [["c.txt"]])
        XCTAssertEqual(closed, 0)
    }

    private func assertNextFileShown() async throws {
        try await waitUntil { (try? self.repo.git("diff", "--cached", "--name-only")) == "b.txt" }
        try await waitUntil { self.list?.models.count == 3 && self.list?.models.contains { $0.selection == self.staged("b") } == true }
        try await waitUntil { self.controller.diff.selection == self.unstaged("c") && self.controller.diff.shown?.path == "c.txt" }
        // Late reads of the staged file must not move or close anything.
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(controller.detail.files.selectedFiles, [unstaged("c")])
        XCTAssertEqual(controller.diff.selection, unstaged("c"))
        XCTAssertTrue(controller.historyPane.current === controller.diff.view, "the diff stays open")
        XCTAssertEqual(chosen, [["c.txt"]], "the next file is chosen once, with nothing in between")
        XCTAssertEqual(closed, 0)
    }

    private var list: FileListView? { controller.detail.files.list }
    private var fileTable: FileTable? { list?.subviews.first { $0 is FileTable } as? FileTable }
    private func unstaged(_ name: String) -> FileSelection { FileSelection(path: "\(name).txt", originalPath: nil, source: .unstaged) }
    private func staged(_ name: String) -> FileSelection { FileSelection(path: "\(name).txt", originalPath: nil, source: .staged) }
}
