import AppKit
import TextViewerModel
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// Double and triple clicks into read-only text select the word and the line under the pointer, as in a native text view.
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

    /// Plays the clicks as AppKit delivers them: each earlier click ends with the viewer's own single-click handling, the last one reaches the text view.
    private func click(atOffset offset: Int, count: Int) throws {
        let rect = try XCTUnwrap(viewer.textView.layoutManager.rectForOffset(offset))
        let point = NSPoint(x: rect.midX + 1, y: rect.midY)
        for clickCount in 1...count {
            if clickCount == 1 { viewer.placeCaret(at: point) }
            let location = viewer.textView.convert(point, to: nil)
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clickCount, pressure: 1))
            viewer.textView.mouseDown(with: event)
        }
    }
}
