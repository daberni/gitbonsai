import AppKit
import TextViewerModel
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// Clicks and drags in read-only text select as in a native text view: a double click the word, a triple click the line, a drag also while the pointer is over the line numbers.
@MainActor
final class TextViewerClickTests: XCTestCase {
    private var viewer: TextViewer!
    private var window: NSWindow!

    override func setUp() async throws {
        viewer = TextViewer()
        window = Snapshot.window(for: viewer, size: CGSize(width: 500, height: 300), appearance: .aqua)
        viewer.show(.init(document: TextDocument(lines: ["let first = 1", "let second = 2"]), language: nil))
        viewer.layoutSubtreeIfNeeded()
        viewer.textView.updateFrameIfNeeded()
    }

    override func tearDown() async throws {
        window.close()
    }

    func testDoubleClickSelectsTheWord() throws {
        try click(atOffset: 20, count: 2)
        XCTAssertEqual(viewer.selectedText, "second")
    }

    func testTripleClickSelectsTheLine() throws {
        try click(atOffset: 20, count: 3)
        XCTAssertEqual(viewer.selectedText.trimmingCharacters(in: .newlines), "let second = 2")
    }

    func testDoubleClickReplacesAnEarlierSelection() throws {
        viewer.textView.selectionManager.setSelectedRanges([NSRange(location: 0, length: 3)])
        try click(atOffset: 6, count: 2)
        XCTAssertEqual(viewer.selectedText, "first")
    }

    /// Left of the text a drag selects to the start of the line beside the pointer.
    func testADragOverTheLineNumbersSelectsToTheStartOfTheLine() throws {
        viewer.placeCaret(at: try point(atOffset: 20))
        viewer.textView.mouseDragged(with: try event(.leftMouseDragged, at: viewer.textView.convert(point(atOffset: 20), to: nil)))
        let secondLine = try point(atOffset: 14).y
        let gutter = viewer.gutter
        for x in [gutter.bounds.maxX - 1, gutter.bounds.midX, 1] {
            let besideSecondLine = NSPoint(x: gutter.convert(NSPoint(x: x, y: 0), to: nil).x, y: viewer.textView.convert(NSPoint(x: 0, y: secondLine), to: nil).y)
            viewer.textView.mouseDragged(with: try event(.leftMouseDragged, at: besideSecondLine))
            XCTAssertEqual(viewer.selectedText, "let se", "at \(x) in the line numbers")
        }
        let besideFirstLine = NSPoint(x: gutter.convert(NSPoint(x: 1, y: 0), to: nil).x, y: viewer.textView.convert(try point(atOffset: 0), to: nil).y)
        viewer.textView.mouseDragged(with: try event(.leftMouseDragged, at: besideFirstLine))
        XCTAssertEqual(viewer.selectedText, "let first = 1\nlet se")
    }

    /// Beside a wrapped line the pointer picks the row it is next to, not the line.
    func testADragOverTheLineNumbersSelectsToTheStartOfTheRowOfAWrappedLine() throws {
        viewer.wrapsLines = true
        let text = String(repeating: "wrapped words ", count: 20)
        viewer.show(.init(document: TextDocument(lines: [text]), language: nil))
        window.layoutIfNeeded()
        viewer.textView.layoutManager.layoutLines()
        let rows = try XCTUnwrap(viewer.visibleLines().first).rows
        XCTAssertGreaterThan(rows.count, 2)
        let start = rows[2].range.location + 5
        viewer.placeCaret(at: try point(atOffset: start))
        viewer.textView.mouseDragged(with: try event(.leftMouseDragged, at: viewer.textView.convert(point(atOffset: start), to: nil)))
        for row in rows[...2].reversed() {
            let y = viewer.textView.convert(try point(atOffset: row.range.location), to: nil).y
            viewer.textView.mouseDragged(with: try event(.leftMouseDragged, at: NSPoint(x: viewer.gutter.convert(NSPoint(x: 1, y: 0), to: nil).x, y: y)))
            XCTAssertEqual(viewer.selectedText, (text as NSString).substring(with: NSRange(location: row.range.location, length: start - row.range.location)))
        }
    }

    /// The padding belongs to the text: a click there and a drag into it reach the start of the line.
    func testThePaddingBeforeTheTextBelongsToTheLine() throws {
        let padding = NSPoint(x: 2 - Theme.TextViewer.textInset, y: try point(atOffset: 14).y)
        XCTAssertTrue(viewer.textView.visibleRect.contains(padding))
        viewer.placeCaret(at: padding)
        XCTAssertEqual(viewer.textView.selectionManager.textSelections.map(\.range), [NSRange(location: 14, length: 0)])
        viewer.placeCaret(at: try point(atOffset: 20))
        viewer.textView.mouseDragged(with: try event(.leftMouseDragged, at: viewer.textView.convert(point(atOffset: 20), to: nil)))
        viewer.textView.mouseDragged(with: try event(.leftMouseDragged, at: viewer.textView.convert(padding, to: nil)))
        XCTAssertEqual(viewer.selectedText, "let se")
    }

    private func point(atOffset offset: Int) throws -> NSPoint {
        let rect = try XCTUnwrap(viewer.textView.layoutManager.rectForOffset(offset))
        return NSPoint(x: rect.minX + 1, y: rect.midY)
    }

    private func event(_ type: NSEvent.EventType, at location: NSPoint, clickCount: Int = 1) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clickCount, pressure: 1))
    }

    /// Plays the clicks as AppKit delivers them: each earlier click ends with the viewer's own single-click handling, the last one reaches the text view.
    private func click(atOffset offset: Int, count: Int) throws {
        let rect = try XCTUnwrap(viewer.textView.layoutManager.rectForOffset(offset))
        let point = NSPoint(x: rect.midX + 1, y: rect.midY)
        for clickCount in 1...count {
            if clickCount == 1 { viewer.placeCaret(at: point) }
            let location = viewer.textView.convert(point, to: nil)
            viewer.textView.mouseDown(with: try event(.leftMouseDown, at: location, clickCount: clickCount))
        }
    }
}
