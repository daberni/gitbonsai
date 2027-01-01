import GitBonsaiTestSupport
import AppKit
import CodeEditTextView
import XCTest
import GitEngine
@testable import GitBonsai
@testable import GitBonsaiCore

/// Editing a file of the working directory in place of its diff.
@MainActor
final class FileEditorTests: XCTestCase {
    private var repo: FixtureRepo!
    private var tab: TabFixture!
    private var window: NSWindow!
    private var controller: RepositoryViewController { tab.controller }
    private var diff: DiffViewController { controller.diff }
    private var editor: FileEditor { diff.editor! }
    private var textView: ViewerTextView { editor.viewer.textView }
    private let base = (1...60).map { "line \($0)" }

    override func setUp() async throws {
        repo = try FixtureRepo(name: "file-editor")
        let text = base.joined(separator: "\n") + "\n"
        try repo.commit("base a", file: "a.txt", contents: text)
        try repo.commit("base b", file: "b.txt", contents: text)
        try repo.write("a.txt", text.replacingOccurrences(of: "line 40\n", with: "changed 40\n"))
        try repo.write("b.txt", text.replacingOccurrences(of: "line 10\n", with: "ten\n"))
        tab = TabFixture(repo)
        try await tab.load()
        window = Snapshot.window(for: controller.view, size: CGSize(width: 1400, height: 400), appearance: .aqua)
        controller.history.select(row: 0, scroll: true)
        try await open("a.txt")
    }

    override func tearDown() async throws {
        window.close()
        tab.context.lifecycle.close()
        repo.remove()
    }

    private func selection(_ path: String) -> FileSelection { FileSelection(path: path, originalPath: nil, source: .unstaged) }

    private func open(_ path: String) async throws {
        controller.openFile(selection(path))
        try await waitUntil { self.diff.selection?.path == path }
    }

    private func press(_ character: String, code: UInt16) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code))
        try XCTUnwrap(window.firstResponder).keyDown(with: event)
    }

    private func startEditing() async throws {
        window.makeFirstResponder(diff.viewer.textView)
        try press("e", code: 14)
        try await waitUntil { self.diff.editor != nil }
    }

    private func command(_ spec: CommandSpec) throws -> Command {
        try XCTUnwrap(controller.allCommands().first { $0.id == spec.id })
    }

    private func save() async throws {
        editor.save()
        try await waitUntil { !self.editor.hasUnsavedEdits }
    }

    private func onDisk(_ path: String) throws -> String { try String(contentsOf: repo.url.appendingPathComponent(path), encoding: .utf8) }

    func testEditingOpensTheWholeFileAtTheLineInViewAndTypes() async throws {
        let place = diff.text.editingPlace
        try await startEditing()
        XCTAssertTrue(window.firstResponder === textView)
        XCTAssertEqual(textView.string.components(separatedBy: "\n").count, 60)
        XCTAssertEqual(editor.viewer.selections.first?.start.line, place.line)
        XCTAssertGreaterThan(place.line, 30, "The hunk starts below the unmodified lines")
        for key in ["j", "s", "d", " "] { textView.insertText(key) }
        XCTAssertTrue(textView.string.contains("jsd line"))
        XCTAssertEqual(try repo.git("diff", "--cached"), "")
        XCTAssertFalse(try command(.nextHunk).isEnabled)
        XCTAssertTrue(try command(.saveFile).isEnabled)
    }

    func testASaveShowsInTheDiffAndKeepsUndo() async throws {
        try await startEditing()
        XCTAssertFalse(try command(.saveFile).isEnabled)
        textView.selectionManager.setSelectedRange(NSRange(location: 0, length: 0))
        textView.insertText("new ")
        try await save()
        XCTAssertTrue(try onDisk("a.txt").hasPrefix("new line 1\n"))
        XCTAssertNotNil(diff.editor)
        try await waitUntil { self.diff.hunkCount == 2 }
        textView.undoManager?.undo()
        XCTAssertTrue(textView.string.hasPrefix("line 1\n"))
        XCTAssertTrue(editor.hasUnsavedEdits)
        try await save()
        XCTAssertTrue(try onDisk("a.txt").hasPrefix("line 1\n"))
        try press("\u{1b}", code: 53)
        try await waitUntil { self.diff.editor == nil }
        XCTAssertEqual(tab.prompter.asked, [])
        XCTAssertTrue(window.firstResponder === diff.viewer.textView)
    }

    /// The saved file has no changes left, but the text under the caret stays until editing ends.
    func testAFileWithoutChangesLeftStaysOpenUntilDone() async throws {
        try await startEditing()
        let range = (textView.string as NSString).range(of: "changed 40")
        textView.selectionManager.setSelectedRange(range)
        textView.insertText("line 40")
        try await save()
        try await waitUntil { self.tab.model.state.status?.unstaged.map(\.path) == ["b.txt"] && self.diff.files.first?.diff == nil }
        XCTAssertEqual(editor.selection.path, "a.txt")
        try press("\u{1b}", code: 53)
        try await waitUntil { self.diff.editor == nil }
        XCTAssertTrue(controller.historyPane.current === controller.history.view)
    }

    /// The working directory keeps its row without changes while the editor stays open.
    func testTheOnlyChangedFileStaysOpenWithoutChanges() async throws {
        _ = try repo.git("checkout", "--", "b.txt")
        await tab.model.loader.refresh()
        try await startEditing()
        textView.selectionManager.setSelectedRange((textView.string as NSString).range(of: "changed 40"))
        textView.insertText("line 40")
        try await save()
        try await waitUntil { self.tab.model.state.status?.entries.isEmpty == true && self.diff.files.first?.diff == nil && self.controller.detail.files.list?.models.isEmpty == true }
        XCTAssertEqual(controller.history.singleSelection?.kind, .wip)
        XCTAssertNotNil(diff.editor)
        XCTAssertTrue(controller.historyPane.current === diff.view)
        XCTAssertTrue(window.firstResponder === textView)

        textView.insertText("typed ")
        tab.prompter.replies = [.cancel]
        controller.history.select(row: 1, scroll: false)
        try await waitUntil { self.tab.prompter.asked.count == 1 && self.controller.history.singleSelection?.kind == .wip }
        XCTAssertNotNil(diff.editor)
        try await save()
        try await waitUntil { self.controller.history.singleSelection?.kind == .wip && self.diff.files.first?.diff != nil && self.controller.detail.files.list?.models.count == 1 }
        XCTAssertNotNil(diff.editor)

        try press("\u{1b}", code: 53)
        try await waitUntil { self.diff.editor == nil }
        XCTAssertTrue(controller.historyPane.current === diff.view)
    }

    func testDoneWithNoChangesLeftSelectsHead() async throws {
        _ = try repo.git("checkout", "--", "b.txt")
        await tab.model.loader.refresh()
        try await startEditing()
        textView.selectionManager.setSelectedRange((textView.string as NSString).range(of: "changed 40"))
        textView.insertText("line 40")
        try await save()
        try await waitUntil { self.tab.model.state.status?.entries.isEmpty == true && self.diff.files.first?.diff == nil }
        try press("\u{1b}", code: 53)
        try await waitUntil { self.diff.editor == nil && !self.tab.model.state.history.kinds.contains(.wip) }
        XCTAssertTrue(controller.historyPane.current === controller.history.view)
        XCTAssertEqual(controller.history.singleSelection?.row, 0)
        XCTAssertEqual(controller.shownSelection, [tab.model.state.history.commits[0].id])
    }

    /// Staging a new file and typing on leaves unstaged changes, which the editor then follows.
    func testANewFileStagedWhileEditedShowsItsUnstagedChanges() async throws {
        try repo.write("new.txt", "one\ntwo\n")
        await tab.model.loader.refresh()
        let file = FileSelection(path: "new.txt", originalPath: nil, source: .untracked)
        controller.edit(file)
        try await waitUntil { self.diff.editor?.selection == file }
        _ = try repo.git("add", "new.txt")
        await tab.model.loader.refresh()
        textView.insertText("typed ")
        try await save()
        try await waitUntil { self.editor.selection == self.selection("new.txt") && self.diff.files.first?.diff != nil }
        XCTAssertEqual(controller.detail.files.selectedFiles, [selection("new.txt")])
    }

    func testAnotherFileChosenWhileTheEditorOpensShowsItsDiff() async throws {
        diff.edit()
        try await open("b.txt")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(diff.editor)
        XCTAssertFalse(diff.text.isHidden)
    }

    /// The diff under the editor has a close button with the same key.
    func testEscapeOutsideTheTextEndsEditingAndKeepsTheDiff() async throws {
        try await startEditing()
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        XCTAssertTrue(window.performKeyEquivalent(with: event))
        try await waitUntil { self.diff.editor == nil }
        XCTAssertTrue(controller.historyPane.current === diff.view)
    }

    func testLeavingWithUnsavedEditsAsks() async throws {
        try await startEditing()
        textView.insertText("x")
        tab.prompter.replies = [.cancel]
        controller.detail.files.list?.onSelect?([selection("b.txt")])
        try await waitUntil { self.tab.prompter.asked.count == 1 && self.controller.detail.files.selectedFiles == [self.selection("a.txt")] }
        XCTAssertEqual(tab.prompter.lastButtons, ["Save", "Don’t Save", "Cancel"])
        XCTAssertTrue(editor.hasUnsavedEdits)

        tab.prompter.replies = [.confirm]
        controller.detail.files.list?.onSelect?([selection("b.txt")])
        try await waitUntil { self.diff.selection?.path == "b.txt" }
        XCTAssertNil(diff.editor)
        XCTAssertTrue(try onDisk("a.txt").contains("x"))
    }

    func testAnotherCommitWaitsForTheAnswer() async throws {
        try await startEditing()
        textView.insertText("x")
        let wip = controller.shownSelection
        tab.prompter.replies = [.cancel]
        controller.history.select(row: 2, scroll: true)
        try await waitUntil { self.tab.prompter.asked.count == 1 && self.controller.history.selectedRows == [0] }
        XCTAssertEqual(controller.shownSelection, wip)
        XCTAssertTrue(editor.hasUnsavedEdits)

        tab.prompter.replies = [.button("Don’t Save")]
        controller.history.select(row: 2, scroll: true)
        try await waitUntil { self.diff.editor == nil }
        XCTAssertEqual(controller.history.selectedRows, [2])
        XCTAssertFalse(try onDisk("a.txt").contains("x"))
    }

    func testAFileChangedOnDiskIsOverwrittenOnlyWhenConfirmed() async throws {
        try await startEditing()
        textView.insertText("x")
        try repo.write("a.txt", "theirs\n")
        tab.prompter.replies = [.cancel]
        editor.save()
        try await waitUntil { self.tab.prompter.asked.count == 1 }
        await Task.yield()
        XCTAssertEqual(try onDisk("a.txt"), "theirs\n")
        XCTAssertTrue(editor.hasUnsavedEdits)
        tab.prompter.replies = [.confirm]
        try await save()
        XCTAssertTrue(try onDisk("a.txt").contains("x"))
    }

    func testWithoutUnsavedEditsTheTextFollowsTheDisk() async throws {
        try await startEditing()
        try repo.write("a.txt", "theirs\n")
        controller.reloadDiffs()
        try await waitUntil { self.textView.string == "theirs" }
        XCTAssertFalse(editor.hasUnsavedEdits)
        XCTAssertFalse(textView.undoManager?.canUndo ?? true)
    }

    func testAFailedSaveKeepsTheEdits() async throws {
        try await startEditing()
        textView.insertText("x")
        let file = repo.url.appendingPathComponent("a.txt").path
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file)
        editor.save()
        try await waitUntil { !self.tab.prompter.reports.isEmpty }
        XCTAssertTrue(editor.hasUnsavedEdits)
    }

    private var caret: NSView? { textView.subviews.first { $0 is CursorView } }

    private func brightness(of caret: NSView?) throws -> CGFloat {
        caret?.displayIfNeeded()
        let color = try XCTUnwrap(caret?.layer?.backgroundColor.flatMap(NSColor.init(cgColor:))?.usingColorSpace(.sRGB))
        return color.brightnessComponent
    }

    /// The caret stands out from the window's background whatever appearance the system has, also after it moved.
    func testTheCaretHasTheInkOfTheWindow() async throws {
        try await startEditing()
        for (name, isDark) in [(NSAppearance.Name.darkAqua, true), (.aqua, false)] {
            window.appearance = NSAppearance(named: name)
            window.contentView?.layoutSubtreeIfNeeded()
            for location in [3, 12] {
                textView.selectionManager.setSelectedRange(NSRange(location: location, length: 0))
                let brightness = try brightness(of: caret)
                XCTAssertEqual(brightness > 0.5, isDark, "\(name.rawValue) at \(location): \(brightness)")
            }
        }
    }

    func testTheCaretComesBackWithTheFocus() async throws {
        try await startEditing()
        textView.selectionManager.setSelectedRange(NSRange(location: 12, length: 0))
        XCTAssertNotNil(caret)
        window.makeFirstResponder(nil)
        XCTAssertNil(caret)
        window.makeFirstResponder(textView)
        XCTAssertEqual(caret?.isHidden, false)
        XCTAssertEqual(textView.selectionManager.textSelections.map(\.range), [NSRange(location: 12, length: 0)])
    }

    func testTheFileMenuEditsAFileThatIsNotOpen() async throws {
        let menu = controller.fileMenus.fileMenu(for: [FileTarget(selection: selection("b.txt"), state: .modified)])
        try XCTUnwrap(menu.entry("Edit File")).run()
        try await waitUntil { self.diff.editor != nil }
        XCTAssertEqual(editor.selection, selection("b.txt"))
        XCTAssertEqual(controller.detail.files.selectedFiles, [selection("b.txt")])
        XCTAssertTrue(window.firstResponder === textView)
    }

    func testTheFileMenuAsksAboutUnsavedEditsFirst() async throws {
        try await startEditing()
        textView.insertText("x")
        tab.prompter.replies = [.cancel]
        let menu = controller.fileMenus.fileMenu(for: [FileTarget(selection: selection("b.txt"), state: .modified)])
        try XCTUnwrap(menu.entry("Edit File")).run()
        try await waitUntil { self.tab.prompter.asked.count == 1 }
        XCTAssertEqual(editor.selection, selection("a.txt"))
        XCTAssertTrue(editor.hasUnsavedEdits)
    }

    func testTheFileMenuEditsOnlyOneFileOfTheWorkingDirectory() throws {
        func menu(_ files: [FileTarget]) -> [[MenuEntry]] { controller.fileMenus.fileMenu(for: files) }
        let unstaged = FileTarget(selection: selection("a.txt"), state: .modified)
        let staged = FileTarget(selection: FileSelection(path: "b.txt", originalPath: nil, source: .staged), state: .modified)
        XCTAssertNil(menu([staged]).entry("Edit File"))
        XCTAssertNil(menu([FileTarget(selection: selection("a.txt"), state: .unmerged)]).entry("Edit File"))
        XCTAssertEqual(menu([unstaged, staged]).entry("Edit File")?.disabledReason, "Only a single text file of the working directory can be edited")
    }

    func testAFileWithAVeryLongLineIsEdited() async throws {
        let long = String(repeating: "call(a,b);", count: 2000)
        try repo.write("b.txt", "first\n\(long)\n")
        let menu = controller.fileMenus.fileMenu(for: [FileTarget(selection: selection("b.txt"), state: .modified)])
        try XCTUnwrap(menu.entry("Edit File")).run()
        try await waitUntil { self.diff.editor != nil }
        XCTAssertEqual(tab.prompter.reports, [])
    }

    func testOnlyASingleWorkingDirectoryFileIsEdited() async throws {
        XCTAssertFalse(diff.header.edit.isHidden)
        controller.openFiles([selection("a.txt"), selection("b.txt")])
        try await waitUntil { self.diff.files.count == 2 }
        XCTAssertTrue(diff.header.edit.isHidden)
    }
}
