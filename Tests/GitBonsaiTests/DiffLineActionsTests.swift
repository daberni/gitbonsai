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
        controller.openFile(FileSelection(path: "f.txt", originalPath: nil, source: .unstaged))
        try await waitUntil { self.controller.diff.hunkCount == 1 }
    }

    override func tearDown() async throws {
        window.close()
        tab.context.lifecycle.close()
        repo.remove()
    }

    /// Selects from the start of the line `from` to the end of the line `to` in the first hunk.
    private func select(from: String, to: String) throws -> TextViewer {
        let viewer = controller.diff.viewer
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
        XCTAssertEqual(controller.diff.text.header(ofHunk: 0)?.action.title, "Stage Lines")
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
        let header = try XCTUnwrap(controller.diff.text.header(ofHunk: 0))
        XCTAssertEqual(header.action.title, "Stage Lines")
        XCTAssertFalse(header.action.isEnabled)
        XCTAssertFalse(header.discard.isEnabled)
        XCTAssertTrue(window.makeFirstResponder(viewer.textView))
        let commands = controller.diff.stagingCommands()
        XCTAssertEqual(commands.map(\.id), [CommandSpec.stageLines.id, CommandSpec.unstageLines.id, CommandSpec.toggleLines.id, CommandSpec.discardLines.id])
        XCTAssertTrue(commands.allSatisfy { !$0.isEnabled })
        XCTAssertEqual(viewer.contextMenuItems?(nil).map(\.isEnabled), [false, false])
    }

    /// Another file whose hunks are the same, line for line, starts with its own gaps: it never shows the lines expanded in the file before.
    func testEqualHunksInAnotherFileStartWithTheirOwnGaps() async throws {
        let lines = (1...60).map { "line \($0)" }
        let changed = lines.map { $0 == "line 50" ? $0.uppercased() : $0 }.joined(separator: "\n") + "\n"
        try repo.commit("pair", file: "a.txt", contents: lines.joined(separator: "\n") + "\n")
        try repo.commit("pair", file: "b.txt", contents: lines.joined(separator: "\n") + "\n")
        try repo.write("a.txt", changed)
        try repo.write("b.txt", changed)
        let diff = controller.diff
        controller.openFile(FileSelection(path: "a.txt", originalPath: nil, source: .unstaged))
        try await waitUntil { diff.selection?.path == "a.txt" && diff.hunkCount == 1 }
        XCTAssertEqual(diff.file?.gaps.hidden.first, 46)
        diff.expandGap(0, .up, of: diff.files[0])
        try await waitUntil { diff.file?.gaps.hidden == [26, 7] }
        controller.openFile(FileSelection(path: "b.txt", originalPath: nil, source: .unstaged))
        try await waitUntil { diff.selection?.path == "b.txt" && diff.hunkCount == 1 }
        XCTAssertEqual(diff.file?.gaps.hidden.first, 46)
    }

    /// The row after the last hunk tells how many lines follow once the file was read in the background, for a language with syntax colours and for one without; where none follow, there is no row.
    func testTheRowAfterTheLastHunkCountsTheLinesBelowIt() async throws {
        let lines = (1...60).map { "// line \($0)" }
        var files: [(name: String, below: Int, changed: String)] = []
        for type in ["swift", "txt"] {
            for (ending, suffix) in [("\n", ""), ("", "-open")] {
                for (line, below) in [(30, 27), (57, 0), (59, 0)] {
                    let name = "count\(line)\(suffix).\(type)"
                    try repo.write(name, lines.joined(separator: "\n") + ending)
                    files.append((name, below, lines.map { $0 == "// line \(line)" ? $0.uppercased() : $0 }.joined(separator: "\n") + ending))
                }
            }
        }
        try repo.commit("long")
        for file in files { try repo.write(file.name, file.changed) }
        let diff = controller.diff
        for (name, below, _) in files {
            controller.openFile(FileSelection(path: name, originalPath: nil, source: .unstaged))
            try await waitUntil { diff.selection?.path == name && diff.hunkCount == 1 && diff.file?.gaps.hidden.last == below }
            let rows = diff.text.subviews.flatMap(\.subviews).compactMap { $0 as? DiffGapView }.filter { !$0.isHidden && $0.accessibilityIdentifier() == "diff.gap.expandDown" }
            XCTAssertEqual(rows.map { $0.accessibilityLabel()?.contains("27 unmodified lines") }, below == 0 ? [] : [true], name)
        }
        // The lines themselves are read with the first click and fit the number.
        controller.openFile(FileSelection(path: "count30.swift", originalPath: nil, source: .unstaged))
        try await waitUntil { diff.selection?.path == "count30.swift" && diff.file?.gaps.hidden.last == 27 }
        diff.expandGap(1, .down, of: diff.files[0])
        try await waitUntil { diff.file?.gaps.hidden == [26, 7] }
    }

    /// Exactly the context git gives after the last change leaves open whether more follows; the row leaves once the file is read, and the text keeps its selection and gets its colours.
    func testTheRowAfterTheLastHunkLeavesWithoutTheSelection() async throws {
        let lines = (1...60).map { "let value\($0) = 0" }
        try repo.commit("long", file: "g.swift", contents: lines.joined(separator: "\n") + "\n")
        try repo.write("g.swift", lines.map { $0 == "let value57 = 0" ? "let value57 = 1" : $0 }.joined(separator: "\n") + "\n")
        let diff = controller.diff
        controller.openFile(FileSelection(path: "g.swift", originalPath: nil, source: .unstaged))
        try await waitUntil { diff.selection?.path == "g.swift" && diff.file?.style.syntax != nil }
        let syntax = try XCTUnwrap(diff.file?.style.syntax)
        window.setContentSize(NSSize(width: 1600, height: 520))
        window.layoutIfNeeded()
        for mode in [DiffMode.diff, .sideBySide] {
            // The same diff before the file was read.
            let file = DiffFile(diff.files[0].selection, blame: DiffBlame())
            var settings = diff.model.settings(of: file.selection)
            settings.mode = mode
            file.take(.success(DiffViewModel.Read(diff: diff.files[0].diff)), of: file.selection, settings: settings, options: diff.model.options)
            file.needsColours = false
            diff.text.show([file], scroll: .keep)
            XCTAssertEqual(file.gaps.hidden, [53, nil])
            let viewers = mode == .diff ? [diff.viewer] : try XCTUnwrap(diff.text.sidesView.map { [$0.old.viewer, $0.new.viewer] })
            // Only one side holds a selection.
            let selected = try XCTUnwrap(viewers.last)
            selected.textView.selectionManager.setSelectedRanges([(selected.textView.string as NSString).range(of: "value57")])
            XCTAssertTrue(file.take(syntax))
            diff.text.show([file], scroll: .keep)
            XCTAssertEqual(file.gaps.hidden, [53, 0])
            XCTAssertEqual(selected.selectedText, "value57", "\(mode)")
            for viewer in viewers {
                let start = (viewer.textView.string as NSString).range(of: "let value57").location
                XCTAssertEqual(viewer.textView.textStorage.attribute(.foregroundColor, at: start, effectiveRange: nil) as? NSColor, Theme.Syntax.color(.keyword), "\(mode)")
            }
        }
    }

    /// Lines shown from a gap above a hunk shift its lines in the viewer; a selection maps back to the hunk's own lines, and lines of the gap are never staged.
    func testExpandedGapLinesAreContextOnly() async throws {
        let lines = (1...60).map { "line \($0)" }
        try repo.commit("long", file: "g.txt", contents: lines.joined(separator: "\n") + "\n")
        try repo.write("g.txt", lines.map { $0 == "line 5" || $0 == "line 50" ? $0.uppercased() : $0 }.joined(separator: "\n") + "\n")
        let diff = controller.diff
        controller.openFile(FileSelection(path: "g.txt", originalPath: nil, source: .unstaged))
        try await waitUntil { diff.selection?.path == "g.txt" && diff.hunkCount == 2 }
        XCTAssertEqual(diff.file?.gaps.hidden.prefix(2), [1, 38])
        diff.expandGap(1, .up, of: diff.files[0])
        try await waitUntil { diff.file?.gaps.hidden == [1, 18, 7] }
        diff.expandGap(1, .down, of: diff.files[0])
        XCTAssertEqual(diff.file?.gaps.hidden, [1, 0, 7])
        diff.expandGap(2, .down, of: diff.files[0])
        diff.expandGap(0, .up, of: diff.files[0])
        XCTAssertEqual(diff.file?.gaps.hidden, [0, 0, 0])
        try await waitUntil { diff.string(ofHunk: 1).hasPrefix("line 27\n") }
        diff.text.scrollToTop(hunk: 1)
        let viewer = diff.viewer
        func select(_ from: String, _ to: String) {
            let text = viewer.textView.string as NSString
            let start = text.range(of: from + "\n").location
            viewer.textView.selectionManager.setSelectedRanges([NSRange(location: start, length: NSMaxRange(text.range(of: to)) - start)])
        }
        // The 4th and 5th line shown come from the gap, where the hunk's own 4th and 5th line are its change.
        select("line 30", "line 31")
        XCTAssertFalse(try XCTUnwrap(diff.text.header(ofHunk: 1)).action.isEnabled)
        select("line 49", "LINE 50")
        XCTAssertTrue(try XCTUnwrap(diff.text.header(ofHunk: 1)).action.isEnabled)
        diff.runHunkAction(1)
        try await waitUntil { (try? self.repo.git("diff", "--cached", "--numstat")) == "1\t1\tg.txt" }
        XCTAssertEqual(try repo.git("diff", "--cached", "-U0", "--", "g.txt").components(separatedBy: "\n").filter { $0.hasPrefix("+") && !$0.hasPrefix("+++") }, ["+LINE 50"])
    }

    /// The diff is read again whenever the app becomes active; the same text must keep the hunks, or a click that activates the app ends the selection it starts.
    func testReadingTheSameDiffAgainKeepsTheSelection() async throws {
        let viewer = try select(from: "one", to: "ONE")
        controller.diff.reload()
        try await waitUntil { !self.controller.diff.model.isReading }
        XCTAssertEqual(viewer.selectedText, "one\nONE")
    }

    /// With every line between two hunks shown, a selection goes on across both and stages what it holds of each; hidden lines or another file end it.
    func testASelectionCrossesHunksOnceNothingIsHiddenBetweenThem() async throws {
        let lines = (1...30).map { "line \($0)" }
        try repo.commit("long", file: "g.txt", contents: lines.joined(separator: "\n") + "\n")
        try repo.write("g.txt", lines.map { $0 == "line 5" || $0 == "line 20" ? $0.uppercased() : $0 }.joined(separator: "\n") + "\n")
        let diff = controller.diff
        controller.openFile(FileSelection(path: "g.txt", originalPath: nil, source: .unstaged))
        try await waitUntil { diff.selection?.path == "g.txt" && diff.hunkCount == 2 }
        func selectFromFirstToSecondHunk() {
            let text = diff.viewer.textView.string as NSString
            let start = text.range(of: "LINE 5").location
            diff.viewer.textView.selectionManager.setSelectedRange(NSRange(location: start, length: 0))
            diff.viewer.textView.selectionManager.setSelectedRange(NSRange(location: start, length: NSMaxRange(text.range(of: "LINE 20")) - start))
        }
        selectFromFirstToSecondHunk()
        XCTAssertEqual(Array(diff.text.selectedLines.keys), [0], "the lines between are hidden")

        diff.expandGap(1, .up, of: diff.files[0])
        try await waitUntil { diff.file?.gaps.hidden[1] == 0 }
        selectFromFirstToSecondHunk()
        XCTAssertEqual(diff.text.selectedLines.keys.sorted(), [0, 1])
        XCTAssertEqual(diff.viewer.selectedText, (["LINE 5"] + lines[5..<19] + ["line 20", "LINE 20"]).joined(separator: "\n"), "the header between is no text")
        diff.runHunkAction(1)
        try await waitUntil { (try? self.repo.git("diff", "--cached", "--numstat")) == "2\t1\tg.txt" }
    }

    func testReadingTheSameFileAgainKeepsTheWholeFileSelection() async throws {
        controller.diff.switchMode(to: .file, of: controller.diff.files[0])
        try await waitUntil { self.controller.diff.hunkCount > 0 && self.controller.diff.text.text.hunks[0].hasHeader == false }
        let viewer = controller.diff.viewer
        let text = viewer.textView.string as NSString
        viewer.textView.selectionManager.setSelectedRanges([text.range(of: "two")])
        controller.diff.reload()
        try await waitUntil { !self.controller.diff.model.isReading }
        XCTAssertEqual(viewer.selectedText, "two")
        controller.diff.switchMode(to: .diff, of: controller.diff.files[0])
    }

    /// The file changed on disk after its diff was read, so its lines no longer fit the hunks: the gaps close, and the selected lines can still be staged.
    func testLinesStayStageableAfterTheSurroundingLinesFailedToLoad() async throws {
        let lines = (1...60).map { "line \($0)" }
        try repo.commit("long", file: "g.txt", contents: lines.joined(separator: "\n") + "\n")
        try repo.write("g.txt", lines.map { $0 == "line 30" ? "LINE 30" : $0 }.joined(separator: "\n") + "\n")
        let diff = controller.diff
        controller.openFile(FileSelection(path: "g.txt", originalPath: nil, source: .unstaged))
        try await waitUntil { diff.selection?.path == "g.txt" && diff.hunkCount == 1 }
        try repo.git("checkout", "--", "g.txt")
        diff.expandGap(0, .up, of: diff.files[0])
        try await waitUntil { diff.file?.gaps.hidden.isEmpty == true }

        _ = try select(from: "line 30", to: "LINE 30")
        XCTAssertEqual(diff.text.header(ofHunk: 0)?.action.title, "Stage Lines")
        XCTAssertEqual(diff.text.header(ofHunk: 0)?.action.isEnabled, true)
    }
}
