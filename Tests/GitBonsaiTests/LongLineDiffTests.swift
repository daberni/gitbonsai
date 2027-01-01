import AppKit
import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// A diff with a very long line, as in a minified file.
@MainActor
final class LongLineDiffTests: XCTestCase {
    private var repo: FixtureRepo!
    private var tab: TabFixture!
    private var window: NSWindow!
    private var diff: DiffViewController { tab.controller.diff }

    private static let start = String(repeating: "call(a,b);", count: 2000)
    private let old = start + "last(1);" + "// and some more"
    private let new = start + "last(2);" + "// and some more"

    override func setUp() async throws {
        repo = try FixtureRepo(name: "long-line")
        try repo.commit("base", file: "min.js", contents: "first\n\(old)\nlast\n")
        try repo.write("min.js", "first\n\(new)\nlast\n")
        tab = TabFixture(repo)
        try await tab.load()
        window = Snapshot.window(for: tab.controller.view, size: CGSize(width: 1400, height: 500), appearance: .aqua)
        tab.controller.history.select(row: 0, scroll: true)
        tab.controller.openFile(FileSelection(path: "min.js", originalPath: nil, source: .unstaged))
        try await waitUntil { self.diff.hunkCount == 1 && !self.diff.model.isBusy }
        window.layoutIfNeeded()
    }

    override func tearDown() async throws {
        window.close()
        tab.context.lifecycle.close()
        repo.remove()
    }

    private func line(_ kind: DiffLine.Kind, of column: DiffColumn) throws -> Int {
        try XCTUnwrap((0..<column.lineCount).first { column.line($0)?.kind == kind })
    }

    private func select(_ range: Range<Int>, ofLine line: Int) throws {
        let document = try XCTUnwrap(diff.viewer.content?.document)
        diff.viewer.textView.selectionManager.setSelectedRange(TextViewer.range(of: range, inLine: line, of: document))
    }

    private func staged() throws -> String { try repo.git("show", ":min.js") }
    private func onDisk() throws -> String { try String(contentsOf: repo.url.appendingPathComponent("min.js"), encoding: .utf8) }

    func testTheChangeFarDownTheLineIsMarked() async throws {
        let change = Self.start.utf16.count + 5
        func assertMarks(_ column: DiffColumn, _ kinds: [DiffLine.Kind], line: UInt = #line) throws {
            for kind in kinds { XCTAssertEqual(column.decoration(ofLine: try self.line(kind, of: column))?.marks.map(\.columns), [change..<(change + 1)], line: line) }
        }
        try assertMarks(diff.text.text.main, [.removed, .added])

        diff.switchMode(to: .sideBySide, of: diff.files[0])
        try await waitUntil { self.diff.text.text.sides != nil }
        let sides = try XCTUnwrap(diff.text.text.sides)
        try assertMarks(sides.old, [.removed])
        try assertMarks(sides.new, [.added])
    }

    func testWrappingKeepsTheSelection() async throws {
        for mode in [DiffMode.diff, .sideBySide] {
            diff.switchMode(to: mode, of: diff.files[0])
            try await waitUntil { (self.diff.text.text.sides != nil) == (mode == .sideBySide) }
            let column = mode == .diff ? diff.text.text.main : try XCTUnwrap(diff.text.text.sides).new
            let viewer = mode == .diff ? diff.viewer : try XCTUnwrap(diff.text.sidesView).new.viewer
            let added = try line(.added, of: column)
            let end = Self.start.utf16.count
            viewer.textView.selectionManager.setSelectedRange(TextViewer.range(of: end..<(end + 8), inLine: added, of: column.document))
            for wraps in [true, false] {
                diff.wrapsLines = wraps
                window.layoutIfNeeded()
                XCTAssertEqual(viewer.selectedText, "last(2);", "\(mode), wraps \(wraps)")
                XCTAssertEqual(viewer.linePositions.rowCount(ofLine: added) > 50, wraps, "\(mode)")
            }
        }
    }

    func testWrappingKeepsTheLineAtTheTop() async throws {
        let (above, below) = ((1...100).map { "above \($0)" }.joined(separator: "\n"), (1...100).map { "below \($0)" }.joined(separator: "\n"))
        try repo.write("min.js", "\(above)\n\(new)\n\(below)\n")
        await tab.model.loader.refresh(notes: [], focus: .current)
        tab.controller.openFile(FileSelection(path: "min.js", originalPath: nil, source: .unstaged))
        try await waitUntil { self.diff.viewer.linePositions.lineCount > 200 && !self.diff.model.isBusy }
        let text = diff.viewer.textView.string as NSString
        let document = try XCTUnwrap(diff.viewer.content?.document)
        for line in [document.line(atOffset: text.range(of: "above 60").location), document.line(atOffset: text.range(of: "below 40").location)] {
            diff.viewer.scrollToTop(line: line, resettingSideways: false)
            let top = diff.viewer.topLine
            for wraps in [true, false] {
                diff.wrapsLines = wraps
                window.layoutIfNeeded()
                XCTAssertEqual(diff.viewer.topLine, top, "wraps \(wraps)")
            }
        }
    }

    func testStagingAndDiscardingTakeTheWholeLine() async throws {
        let added = try line(.added, of: diff.text.text.main)
        try select(0..<3, ofLine: added)
        diff.runHunkAction(0)
        try await waitUntil { (try? self.staged()) != (try? self.repo.git("show", "HEAD:min.js")) }
        XCTAssertEqual(try Set(staged().components(separatedBy: "\n")), ["first", old, new, "last"])

        try repo.git("reset", "-q")
        await tab.model.loader.refresh(notes: [], focus: .current)
        try await waitUntil { self.diff.hunkCount == 1 && !self.diff.model.isBusy }
        diff.viewer.clearSelection()
        diff.runHunkAction(0)
        try await waitUntil { (try? self.staged()) == ["first", self.new, "last"].joined(separator: "\n") }

        try repo.git("reset", "-q")
        await tab.model.loader.refresh(notes: [], focus: .current)
        tab.controller.openFile(FileSelection(path: "min.js", originalPath: nil, source: .unstaged))
        try await waitUntil { self.diff.hunkCount == 1 && !self.diff.model.isBusy }
        tab.prompter.replies = [.confirm]
        window.makeFirstResponder(diff.viewer.textView)
        XCTAssertTrue(diff.handleKey("d"))
        try await waitUntil { (try? self.onDisk()) == "first\n\(self.old)\nlast\n" }
    }
}
