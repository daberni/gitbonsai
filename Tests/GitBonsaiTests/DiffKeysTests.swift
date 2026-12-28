import GitBonsaiTestSupport
import AppKit
import XCTest
import GitEngine
@testable import GitBonsai
import GitBonsaiCore

/// Which hunk `j` and `k` step to, and what the single-key commands do while the diff has the focus.
final class HunkNavigationTests: XCTestCase {
    func testFirstPressMarksTheHunkAtTheTop() {
        XCTAssertEqual(HunkNavigation.target(current: nil, top: 2, count: 4, forward: true), 2)
        XCTAssertEqual(HunkNavigation.target(current: nil, top: 2, count: 4, forward: false), 2)
        XCTAssertNil(HunkNavigation.target(current: nil, top: 0, count: 0, forward: true))
    }

    func testStepsStopAtEitherEnd() {
        XCTAssertEqual(HunkNavigation.target(current: 1, top: 0, count: 3, forward: true), 2)
        XCTAssertNil(HunkNavigation.target(current: 2, top: 0, count: 3, forward: true))
        XCTAssertEqual(HunkNavigation.target(current: 1, top: 0, count: 3, forward: false), 0)
        XCTAssertNil(HunkNavigation.target(current: 0, top: 0, count: 3, forward: false))
    }

    /// A mark left behind by a reload with fewer hunks starts again from the top hunk.
    func testAStaleMarkStartsOverAtTheTop() {
        XCTAssertEqual(HunkNavigation.target(current: 5, top: 1, count: 3, forward: true), 1)
    }

    /// Staging the current hunk removes it; the mark stays at its place, so the next hunk is current, and after the last one the new last.
    func testAReloadKeepsTheMarkInPlace() {
        XCTAssertEqual(HunkNavigation.kept(current: 1, count: 2), 1)
        XCTAssertEqual(HunkNavigation.kept(current: 2, count: 2), 1)
        XCTAssertNil(HunkNavigation.kept(current: 0, count: 0))
        XCTAssertNil(HunkNavigation.kept(current: nil, count: 3))
    }
}

@MainActor
final class DiffKeysTests: XCTestCase {
    private var repo: FixtureRepo!
    private var tab: TabFixture!
    private var controller: RepositoryViewController!
    private var window: NSWindow!
    private let base = (1...60).map { "line \($0)" }

    override func setUp() async throws {
        repo = try FixtureRepo(name: "diff-keys")
        let text = base.joined(separator: "\n") + "\n"
        try repo.commit("base a", file: "a.txt", contents: text)
        try repo.commit("base b", file: "b.txt", contents: text)
        var changed = base
        for index in [4, 29, 54] { changed[index] = "changed \(index)" }
        try repo.write("a.txt", changed.joined(separator: "\n") + "\n")
        try repo.write("b.txt", text.replacingOccurrences(of: "line 10\n", with: "ten\n"))
        tab = TabFixture(repo)
        try await tab.load()
        controller = tab.controller
        window = Snapshot.window(for: controller.view, size: CGSize(width: 1000, height: 300), appearance: .aqua)
        controller.history.select(row: 0, scroll: true)
        controller.openFile(FileSelection(path: "a.txt", originalPath: nil, source: .unstaged))
        try await waitUntil { self.diff.selection?.path == "a.txt" && self.diff.hunkCount == 3 }
    }

    override func tearDown() async throws {
        window.close()
        tab.context.lifecycle.close()
        repo.remove()
    }

    private var diff: DiffViewController { controller.diff }

    private func command(_ spec: CommandSpec) throws -> Command {
        try XCTUnwrap(controller.allCommands().first { $0.id == spec.id })
    }

    /// A key typed at whatever has the focus, so it travels the responder chain as typing does.
    private func press(_ character: String, code: UInt16) throws {
        let responder = try XCTUnwrap(window.firstResponder)
        responder.keyDown(with: try Self.key(character, code: code))
    }

    private func focusDiff() throws {
        let viewer = diff.viewer
        XCTAssertTrue(window.makeFirstResponder(viewer.textView))
    }

    func testCommandsWaitForTheFocusInTheDiff() throws {
        window.makeFirstResponder(controller.history.tableView)
        XCTAssertNil(DiffRootView.focused(in: window))
        XCTAssertEqual(try command(.nextHunk).disabledReason, CommandRules.Blocker.diffNotFocused.reason.text)
        try focusDiff()
        XCTAssertTrue(DiffRootView.focused(in: window) === diff.view)
        XCTAssertTrue(try command(.nextHunk).isEnabled)
        XCTAssertTrue(try command(.stageHunk).isEnabled)
        XCTAssertFalse(try command(.unstageHunk).isEnabled, "an unstaged diff has nothing to unstage")
    }

    /// The staging commands act on the hunk until changed lines are selected, then on the lines; `s` then stages only those lines.
    func testSelectedLinesTurnTheHunkCommandsIntoLineCommands() async throws {
        let ids = { Set(self.controller.allCommands().map(\.id)) }
        XCTAssertFalse(ids().contains(CommandSpec.stageHunk.id), "nothing has the focus yet")
        try focusDiff()
        XCTAssertTrue(ids().contains(CommandSpec.stageHunk.id))
        let viewer = diff.viewer
        let text = viewer.textView.string as NSString
        viewer.textView.selectionManager.setSelectedRanges([text.range(of: "changed 4")])
        XCTAssertTrue(ids().contains(CommandSpec.stageLines.id))
        XCTAssertFalse(ids().contains(CommandSpec.stageHunk.id))
    }

    /// A field that takes typing inside the diff, such as the find bar, keeps every key.
    func testAnEditableTextInsideTheDiffKeepsTheKeys() throws {
        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 50, height: 20))
        diff.view.addSubview(field)
        defer { field.removeFromSuperview() }
        XCTAssertTrue(window.makeFirstResponder(field))
        XCTAssertNil(DiffRootView.focused(in: window))
    }

    /// A click into a hunk's text leaves the focus in that text, so ⌘C and Edit › Copy reach its selection.
    func testAClickIntoHunkTextKeepsTheFocusThere() throws {
        window.makeFirstResponder(controller.history.tableView)
        let viewer = diff.viewer
        let text = viewer.textView.string as NSString
        let rect = try XCTUnwrap(viewer.textView.layoutManager.rectForOffset(text.range(of: "changed 4").location))
        let point = viewer.textView.convert(CGPoint(x: rect.midX + 4, y: rect.midY), to: nil)
        // Sent to the text itself: a window that is not key drops the click before the view sees it.
        viewer.textView.mouseDown(with: try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        XCTAssertTrue(window.firstResponder === viewer.textView)
    }

    func testStepsMarkHunksAndStagingKeepsTheMarkAndTheFocus() async throws {
        try focusDiff()
        try press("j", code: 38)
        XCTAssertEqual(diff.text.currentHunk, 0)
        try press("j", code: 38)
        XCTAssertEqual(diff.text.currentHunk, 1)
        XCTAssertEqual(diff.viewer.topOffset, diff.text.offset(ofHunk: 1), accuracy: 1)
        try press("s", code: 1)
        try await waitUntil { (try? self.repo.git("diff", "--cached", "--unified=0")).map { $0.contains("+changed 29") } == true && self.diff.hunkCount == 2 }
        XCTAssertFalse(try repo.git("diff", "--cached").contains("changed 4"), "only the current hunk is staged")
        XCTAssertEqual(diff.text.currentHunk, 1, "the hunk after the staged one moved into its place")
        XCTAssertTrue(DiffRootView.focused(in: window) === diff.view, "the focus stays in the diff after the reload")
        try press("k", code: 40)
        XCTAssertEqual(diff.text.currentHunk, 0)
    }

    /// The mark stays behind in no file that was left: the keys then mean what the next file shows.
    func testSteppingToTheNextFileLeavesTheMarkedHunkBehind() async throws {
        controller.openFiles(["b.txt", "a.txt"].map { FileSelection(path: $0, originalPath: nil, source: .unstaged) })
        try await waitUntil { self.diff.files.count == 2 && self.diff.hunkCount == 4 }
        try focusDiff()
        try press("j", code: 38)
        try press("n", code: 45)
        try press("s", code: 1)
        try await waitUntil { (try? self.repo.git("diff", "--cached", "--name-only"))?.isEmpty == false }
        XCTAssertEqual(try repo.git("diff", "--cached", "--name-only").trimmingCharacters(in: .newlines), "a.txt")
    }

    func testNextFileSelectsTheFollowingFileInTheList() async throws {
        try focusDiff()
        try press("n", code: 45)
        try await waitUntil { self.diff.selection?.path == "b.txt" }
        XCTAssertEqual(diff.text.currentHunk, nil, "another file starts without a mark")
    }

    /// In the focused file list letters type-select and the letter staging keys stay off; Space stages or unstages the selected files and ⌘⌫ offers to discard them.
    func testTheFileListStagesWithSpaceAndKeepsLettersForTypeSelect() async throws {
        try await waitUntil { self.fileTable?.list?.takesFocus == true }
        let table = try XCTUnwrap(fileTable)
        XCTAssertTrue(window.makeFirstResponder(table))
        XCTAssertFalse(controller.allCommands().contains { $0.id == CommandSpec.stageHunk.id }, "the hunk commands wait for the diff")
        XCTAssertTrue(try command(.discardFile).isEnabled)
        table.keyDown(with: try Self.key(" ", code: 49))
        try await waitUntil { (try? self.repo.git("diff", "--cached", "--name-only")) == "a.txt" }
        XCTAssertEqual(try repo.git("diff", "--name-only"), "b.txt", "only the selected file")
        try await waitUntil { self.controller.detail.files.selectedFiles == [FileSelection(path: "b.txt", originalPath: nil, source: .unstaged)] }
        XCTAssertTrue(window.firstResponder === table, "the next file takes the staged file's place and the focus stays in the list")
        try await waitUntil { table.list?.models.map(\.selection.path) == ["b.txt", "a.txt"] }
        table.keyDown(with: try Self.key("a", code: 0))
        XCTAssertEqual(controller.detail.files.selectedFiles, [FileSelection(path: "a.txt", originalPath: nil, source: .staged)], "letters type-select")
        try await waitUntil { (try? self.command(.discardFile).isEnabled) == false }
        XCTAssertFalse(try command(.discardFile).isEnabled, "staged changes are not discarded")
        table.keyDown(with: try Self.key(" ", code: 49))
        try await waitUntil { (try? self.repo.git("diff", "--cached", "--name-only")) == "" }
    }

    private var fileTable: FileTable? { controller.detail.files.list?.subviews.first { $0 is FileTable } as? FileTable }

    private static func key(_ character: String, code: UInt16) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code))
    }
}

/// A bare key on a menu item would be matched before the focused view sees it, taking type-select and typing everywhere; the single keys live in the views.
@MainActor
final class MenuShortcutTests: XCTestCase {
    func testNoMenuCommandTakesABareKey() {
        let bare = MainMenu.sections.flatMap(\.entries).compactMap { entry -> String? in
            guard let spec = entry.spec, let shortcut = spec.shortcut, shortcut.modifiers.isEmpty else { return nil }
            return spec.id
        }
        XCTAssertEqual(bare, [])
    }
}

final class FileKeyRulesTests: XCTestCase {
    func testSelectionDecidesWhatTheKeysDo() {
        let unstaged = FileKeyState(count: 2, allStageable: true)
        let staged = FileKeyState(count: 1, allUnstageable: true)
        let mixed = FileKeyState(count: 2)
        XCTAssertNil(CommandRules.toggleFiles(unstaged))
        XCTAssertNil(CommandRules.toggleFiles(staged))
        XCTAssertNil(CommandRules.discardFiles(unstaged))
        XCTAssertEqual(CommandRules.discardFiles(staged), .stagedChanges)
        XCTAssertEqual(CommandRules.toggleFiles(mixed), .notAllStageable, "Space needs one side for every selected file")
        XCTAssertEqual(CommandRules.toggleFiles(FileKeyState()), .notWorkingDirectory)
        let withConflict = FileKeyState(count: 2, allStageable: true, hasConflicts: true)
        XCTAssertEqual(CommandRules.toggleFiles(withConflict), .conflicts, "Space does not mark a conflict resolved")
        XCTAssertNil(CommandRules.stageFiles(withConflict), "the explicit Stage accepts the selected files as they are on disk")
        XCTAssertEqual(CommandRules.discardFiles(withConflict), .conflicts)
    }
}
