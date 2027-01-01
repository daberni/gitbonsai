import AppKit
import GitBonsaiTestSupport
import GitEngine
import TextViewerModel
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// Typing in an editable text viewer, on its own and as the result of a merge.
@MainActor
final class TextEditingTests: XCTestCase {
    private var window: NSWindow?

    override func tearDown() async throws {
        window?.close()
    }

    private func editor(_ lines: [String], wrapping: Bool = false) -> TextViewer {
        let viewer = TextViewer()
        let window = Snapshot.window(for: viewer, size: CGSize(width: 400, height: 200), appearance: .aqua)
        self.window = window
        viewer.isEditable = true
        viewer.wrapsLines = wrapping
        viewer.show(.init(document: TextDocument(lines: lines), language: nil))
        viewer.layoutSubtreeIfNeeded()
        window.makeFirstResponder(viewer.textView)
        return viewer
    }

    private func type(_ text: String, at offset: Int, in viewer: TextViewer) {
        viewer.textView.selectionManager.setSelectedRange(NSRange(location: offset, length: 0))
        for character in text {
            viewer.textView.insertText(String(character))
            viewer.layoutSubtreeIfNeeded()
        }
    }

    private func assertCaretInView(of viewer: TextViewer, file: StaticString = #filePath, line: UInt = #line) throws {
        let offset = try XCTUnwrap(viewer.textView.selectionManager.textSelections.first?.range.location, "The caret is gone", file: file, line: line)
        let caret = try XCTUnwrap(viewer.textView.layoutManager.rectForOffset(offset), file: file, line: line)
        let visible = viewer.textView.visibleRect
        XCTAssertTrue(visible.minX <= caret.minX && caret.minX <= visible.maxX, "Caret at x \(caret.minX), in view \(visible)", file: file, line: line)
        XCTAssertTrue(visible.minY <= caret.minY && caret.maxY <= visible.maxY + 1, "Caret at y \(caret), in view \(visible)", file: file, line: line)
    }

    private let digits = String(repeating: "0123456789", count: 12)

    func testTypingPastTheRightEdgeScrollsAlong() throws {
        let viewer = editor(["short", "line"])
        type(digits, at: 5, in: viewer)
        try assertCaretInView(of: viewer)
        XCTAssertGreaterThan(viewer.textView.visibleRect.minX, 0)
    }

    func testTypingPastTheBottomScrollsAlong() throws {
        for wrapping in [false, true] {
            let viewer = editor(["short"], wrapping: wrapping)
            type(String(repeating: "word word word word word word word word word word\n", count: 20), at: 5, in: viewer)
            try assertCaretInView(of: viewer)
            XCTAssertGreaterThan(viewer.topOffset, 0)
            XCTAssertEqual(viewer.content?.document.lineCount, 21)
        }
    }

    func testUndoAndRedoGoThroughTheEdits() throws {
        let viewer = editor(["first", "second"])
        type("\nnew", at: 5, in: viewer)
        XCTAssertEqual(viewer.textView.string, "first\nnew\nsecond")
        let undo = try XCTUnwrap(viewer.textView.undoManager)
        while undo.canUndo { undo.undo() }
        XCTAssertEqual(viewer.textView.string, "first\nsecond")
        XCTAssertEqual(viewer.content?.document.lineCount, 2)
        while undo.canRedo { undo.redo() }
        XCTAssertEqual(viewer.textView.string, "first\nnew\nsecond")
        XCTAssertEqual(viewer.content?.document.lineCount, 3)
    }

    /// Pieces of an undo and of several carets arrive together, far apart and with other numbers of lines; what follows the edits must equal what a new count gives.
    func testLinesFollowEditsAtSeveralCaretsAndTheirUndo() throws {
        let long = String(repeating: "word ", count: 40)
        for wrapping in [false, true] {
            let viewer = editor((0..<60).map { $0 % 7 == 0 ? "\($0) \(long)" : "line \($0) 🙂" }, wrapping: wrapping)
            let manager = try XCTUnwrap(viewer.textView.layoutManager)
            func assertLines(_ message: String, line: UInt = #line) throws {
                viewer.layoutSubtreeIfNeeded()
                let document = TextDocument(lines: viewer.textView.string.components(separatedBy: "\n"))
                XCTAssertEqual(viewer.content?.document.text, document.text, message, line: line)
                XCTAssertEqual(viewer.content?.document.lineStarts, document.lineStarts, message, line: line)
                XCTAssertEqual(viewer.content?.document.length, document.length, message, line: line)
                let positions = viewer.linePositions.wrapWidth.map { LinePositions(document, wrappedAt: $0) } ?? LinePositions(lineCount: document.lineCount, rowHeight: Theme.TextViewer.lineHeight)
                XCTAssertEqual(viewer.linePositions, positions, message, line: line)
                XCTAssertEqual(manager.lineCount, document.lineCount, message, line: line)
                for index in 0..<document.lineCount { XCTAssertEqual(try XCTUnwrap(manager.textLineForIndex(index)).height, positions.height(ofLine: index), accuracy: 0.5, "\(message), line \(index)", line: line) }
            }
            let edits: [([NSRange], String)] = [
                ([NSRange(location: 3, length: 0), NSRange(location: 400, length: 5), NSRange(location: 900, length: 0)], "x\n\(long)\ny"),
                ([NSRange(location: 10, length: 300), NSRange(location: 700, length: 40)], ""),
                ([NSRange(location: 0, length: 0)], "\n"),
                ([NSRange(location: 50, length: 200)], "🙂"),
            ]
            for (index, edit) in edits.enumerated() {
                viewer.textView.selectionManager.setSelectedRanges(edit.0)
                viewer.textView.insertText(edit.1)
                try assertLines("Edit \(index), wrapping \(wrapping)")
            }
            let undo = try XCTUnwrap(viewer.textView.undoManager)
            while undo.canUndo { undo.undo(); try assertLines("Undo, wrapping \(wrapping)") }
            while undo.canRedo { undo.redo(); try assertLines("Redo, wrapping \(wrapping)") }
        }
    }

    /// Typed faster than the text is parsed, the colours are in the end those of the text opened anew, also far below an opened comment.
    func testColoursFollowTheEdits() async throws {
        let lines = (0..<400).map { "let value\($0) = \"text\" // note" }
        func colours(of viewer: TextViewer) throws -> [NSColor?] {
            let visible = try XCTUnwrap(viewer.visibleLineRange)
            let document = try XCTUnwrap(viewer.content?.document)
            var colours = [NSColor?](repeating: nil, count: document.range(ofLine: visible.upperBound).upperBound)
            for (range, colour) in try XCTUnwrap(viewer.highlighting).colours(in: NSRange(location: 0, length: colours.count)) {
                for index in range.location..<range.upperBound { colours[index] = colour }
            }
            return colours
        }
        func opened(_ lines: [String]) -> TextViewer {
            let viewer = editor(lines)
            viewer.show(.init(document: TextDocument(lines: lines), language: .swift))
            viewer.layoutSubtreeIfNeeded()
            return viewer
        }
        let viewer = opened(lines)
        let editing = window
        defer { editing?.close() }
        func assertFreshColours(line: UInt = #line) async throws {
            try await waitUntil { viewer.highlighting?.isBusy == false }
            let fresh = opened(viewer.textView.string.components(separatedBy: "\n"))
            defer { window?.close() }
            try await waitUntil { fresh.highlighting?.isBusy == false }
            XCTAssertEqual(try colours(of: viewer), try colours(of: fresh), line: line)
        }
        // While the first parse still runs.
        type("var typed = 1 // 🙂\n", at: 0, in: viewer)
        try await assertFreshColours()
        type("/* ", at: 20, in: viewer)
        try await assertFreshColours()
        for character in "*/ func a() {}\n" {
            viewer.textView.insertText(String(character))
            await Task.yield()
        }
        try await assertFreshColours()
        while viewer.textView.undoManager?.canUndo == true { viewer.textView.undoManager?.undo() }
        XCTAssertEqual(viewer.textView.string, lines.joined(separator: "\n"))
        try await assertFreshColours()
    }

    func testAPasteTurnsItsLineBreaksIntoLineFeeds() {
        XCTAssertEqual(TextDocument.withLineFeeds("a\r\nb\rc\u{2028}d\n\ne"), "a\nb\nc\nd\n\ne")
        let viewer = editor(["text"])
        viewer.textView.selectionManager.setSelectedRange(NSRange(location: 0, length: 0))
        viewer.textView.insertText("a\r\nb")
        XCTAssertEqual(viewer.textView.string, "text", "Text with other line breaks would put the lines out of step")
    }

    func testCutWithoutASelectionKeepsTheText() {
        let viewer = editor(["text"])
        viewer.textView.selectionManager.setSelectedRange(NSRange(location: 2, length: 0))
        viewer.textView.cut(self as AnyObject)
        XCTAssertEqual(viewer.textView.string, "text")
    }

    /// The matches move with the text, and the next one is the first after the caret.
    func testFindFollowsAnEdit() {
        let viewer = editor(["one", "two", "one"])
        viewer.showFindBar(.find)
        viewer.search("one")
        XCTAssertEqual(viewer.found.count, 2)
        type("one ", at: 4, in: viewer)
        XCTAssertEqual(viewer.found.count, 3)
        XCTAssertNil(viewer.currentFound)
        viewer.findNext(forward: true)
        XCTAssertEqual(viewer.currentFound, 2)
    }

    func testTypingInTheMergeResultKeepsCaretAndUndo() throws {
        let change = MergeChange(base: ["base"], ours: ["ours"], theirs: ["theirs"], kind: .conflict)
        let document = MergeDocument(regions: [.same(["first\r", "second"]), .change(change), .same(["last"])], encoding: .utf8, endsWithNewline: true)
        var resolution = MergeResolution(document: document)
        let columns = MergeColumnsView()
        let window = Snapshot.window(for: columns, size: CGSize(width: 1000, height: 300), appearance: .aqua)
        self.window = window
        func show() { columns.show(resolution, sides: ConflictSides(ours: .revision("HEAD"), theirs: .stash), path: "a.txt", showsInvisibles: false) }
        columns.onEdit = { resolution.edit($0, with: $1); show() }
        show()
        columns.layoutSubtreeIfNeeded()
        let viewer = try XCTUnwrap(columns.subviews.compactMap { $0 as? TextViewer }.first(where: \.isEditable))
        window.makeFirstResponder(viewer.textView)
        type(digits, at: 5, in: viewer)
        try assertCaretInView(of: viewer)
        XCTAssertEqual(resolution.segments.first?.lines, ["first\(digits)\r", "second"], "Every line keeps its own ending")
        let undo = try XCTUnwrap(viewer.textView.undoManager)
        XCTAssertTrue(undo.canUndo)
        while undo.canUndo { undo.undo() }
        XCTAssertEqual(resolution, MergeResolution(document: document))
    }

    /// The result has no line then, where the text view counts one.
    func testAnEmptiedMergeResultTakesWholeLinesAndUndo() throws {
        let document = MergeDocument(regions: [.same(["a", "b"]), .change(MergeChange(base: [], ours: ["ours"], theirs: ["theirs"], kind: .conflict))], encoding: .utf8, endsWithNewline: true)
        var resolution = MergeResolution(document: document)
        let columns = MergeColumnsView()
        window = Snapshot.window(for: columns, size: CGSize(width: 900, height: 300), appearance: .aqua)
        func show() { columns.show(resolution, sides: ConflictSides(ours: .revision("HEAD"), theirs: .stash), path: "a.txt", showsInvisibles: false) }
        columns.onEdit = { resolution.edit($0, with: $1); show() }
        show()
        let result = try XCTUnwrap(columns.subviews.compactMap { $0 as? TextViewer }.first(where: \.isEditable))
        window?.makeFirstResponder(result.textView)
        result.textView.selectAll(nil)
        result.textView.insertText("")
        XCTAssertEqual(resolution.segments.flatMap(\.lines), [])
        result.textView.insertText("x\n")
        XCTAssertEqual(resolution.segments.flatMap(\.lines), ["x", ""])
        while result.textView.undoManager?.canUndo == true { result.textView.undoManager?.undo() }
        XCTAssertEqual(resolution, MergeResolution(document: document))
    }

    func testALongLineIsTakenWholeInTheMergeColumnsAndTypedInto() throws {
        let start = String(repeating: "call(a,b);", count: 2000)
        let document = MergeDocument(regions: [.same(["first"]), .change(MergeChange(base: [start + "0"], ours: [start + "ours"], theirs: [start + "theirs"], kind: .conflict))], encoding: .utf8, endsWithNewline: true)
        var resolution = MergeResolution(document: document)
        let columns = MergeColumnsView()
        window = Snapshot.window(for: columns, size: CGSize(width: 900, height: 300), appearance: .aqua)
        resolution.take(.theirs, at: 0)
        columns.show(resolution, sides: ConflictSides(ours: .revision("HEAD"), theirs: .stash), path: "min.js", showsInvisibles: false)
        let viewers = columns.subviews.compactMap { $0 as? TextViewer }
        // The sides show their change against the base.
        let (ours, result, theirs) = ([start + "0", start + "ours"], [start + "theirs"], [start + "0", start + "theirs"])
        XCTAssertEqual(viewers.map { $0.content?.document.text }, [ours, result, theirs].map { (["first"] + $0).joined(separator: "\n") })
        XCTAssertEqual(viewers.map(\.isEditable), [false, true, false])
    }

    /// An empty file has no lines, where the text view counts one and draws its gutter.
    func testTheMergeColumnsDrawAnEmptySide() throws {
        let document = MergeDocument(regions: [.change(MergeChange(base: [], ours: [], theirs: ["theirs"], kind: .conflict))], encoding: .utf8, endsWithNewline: true)
        let columns = MergeColumnsView()
        window = Snapshot.window(for: columns, size: CGSize(width: 900, height: 300), appearance: .aqua)
        columns.show(MergeResolution(document: document), sides: ConflictSides(ours: .revision("HEAD"), theirs: .stash), path: "f.dat", showsInvisibles: false)
        columns.layoutSubtreeIfNeeded()
        XCTAssertNotNil(Snapshot.render(columns))
    }

    func testTheConflictFileViewDrawsAnEmptyFile() throws {
        let view = ConflictFileView()
        window = Snapshot.window(for: view, size: CGSize(width: 900, height: 300), appearance: .aqua)
        view.show(Conflict(path: "f.dat", stages: ConflictStages(), content: .oneSided(side: .ours, remaining: "")), changes: nil)
        view.layoutSubtreeIfNeeded()
        XCTAssertNotNil(Snapshot.render(view))
    }

    /// The base standing in for an open conflict is no result: with it back in the text, the conflict needs a decision again.
    func testUndoingWhatWasTypedIntoAnOpenConflictOpensItAgain() throws {
        let change = MergeChange(base: ["base"], ours: ["ours"], theirs: ["theirs"], kind: .conflict)
        let taken = MergeChange(base: ["old"], ours: ["old"], theirs: ["new\r"], kind: .theirs)
        let document = MergeDocument(regions: [.same(["first\r", "second"]), .change(change), .same(["last"]), .change(taken)], encoding: .utf8, endsWithNewline: true)
        let undecided = MergeResolution(document: document)
        let conflict = Conflict(path: "a.txt", stages: ConflictStages(), content: .text(document))
        let session = ConflictSession(conflict: conflict, document: document, sides: ConflictSides(ours: .revision("HEAD"), theirs: .stash), states: [], file: nil)
        let columns = MergeColumnsView()
        let window = Snapshot.window(for: columns, size: CGSize(width: 1000, height: 300), appearance: .aqua)
        self.window = window
        func show() { columns.show(session.resolution, sides: session.sides, path: "a.txt", showsInvisibles: false) }
        columns.onEdit = { removed, inserted in session.update { $0.edit(removed, with: inserted) }; show() }
        show()
        columns.layoutSubtreeIfNeeded()
        let viewer = try XCTUnwrap(columns.subviews.compactMap { $0 as? TextViewer }.first(where: \.isEditable))
        window.makeFirstResponder(viewer.textView)
        let undo = try XCTUnwrap(viewer.textView.undoManager)
        let text = viewer.textView.string as NSString
        for range in [text.range(of: "base"), NSRange(location: 0, length: text.length)] {
            viewer.textView.selectionManager.setSelectedRange(range)
            viewer.textView.insertText("typed")
            XCTAssertEqual(session.resolution.openConflicts, 0)
            let typed = session.resolution
            while undo.canUndo { undo.undo() }
            XCTAssertEqual(viewer.textView.string, text as String)
            XCTAssertEqual(session.resolution, undecided)
            while undo.canRedo { undo.redo() }
            XCTAssertEqual(session.resolution, typed)
            while undo.canUndo { undo.undo() }
            XCTAssertEqual(session.resolution, undecided)
        }
    }
}
