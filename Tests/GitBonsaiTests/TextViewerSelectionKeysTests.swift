import AppKit
import Carbon.HIToolbox
import TextViewerModel
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// Shift with the arrow keys changes the selection, as in a native text view.
@MainActor
final class TextViewerSelectionKeysTests: XCTestCase {
    private var viewer: TextViewer!
    private var window: NSWindow!

    override func setUp() async throws {
        viewer = TextViewer()
        window = Snapshot.window(for: viewer, size: CGSize(width: 500, height: 300), appearance: .aqua)
        viewer.show(.init(document: TextDocument(lines: ["let first = 1", "let second = 2"]), language: nil))
        viewer.layoutSubtreeIfNeeded()
        viewer.textView.updateFrameIfNeeded()
        window.makeFirstResponder(viewer.textView)
        viewer.textView.selectionManager.setSelectedRanges([NSRange(location: 4, length: 5)])
    }

    override func tearDown() async throws {
        window.close()
    }

    func testShiftArrowExtendsAndShrinksTheSelection() throws {
        try press(kVK_RightArrow, "\u{F703}", [.shift])
        XCTAssertEqual(viewer.selectedText, "first ")
        try press(kVK_LeftArrow, "\u{F702}", [.shift])
        try press(kVK_LeftArrow, "\u{F702}", [.shift])
        XCTAssertEqual(viewer.selectedText, "firs")
    }

    func testShiftOptionArrowExtendsByWords() throws {
        viewer.textView.selectionManager.setSelectedRanges([NSRange(location: 0, length: 3)])
        try press(kVK_RightArrow, "\u{F703}", [.shift, .option])
        XCTAssertEqual(viewer.selectedText, "let first")
    }

    func testShiftDownExtendsIntoTheNextLine() throws {
        try press(kVK_DownArrow, "\u{F701}", [.shift])
        XCTAssertTrue(viewer.selectedText.hasPrefix("first = 1\n"), viewer.selectedText)
    }

    func testShiftArrowWorksInEditableText() throws {
        viewer.isEditable = true
        try press(kVK_RightArrow, "\u{F703}", [.shift])
        XCTAssertEqual(viewer.selectedText, "first ")
    }

    /// The selection keys and the search go on from the line gone to, not from where the caret was before.
    func testGoToLinePutsTheCaretThere() throws {
        viewer.goToLine(1)
        try press(kVK_RightArrow, "\u{F703}", [.shift])
        XCTAssertEqual(viewer.selections.map(\.lines), [1...1])
        XCTAssertEqual(viewer.selectedText, "l")
        viewer.goToLine(1)
        viewer.search("let")
        XCTAssertEqual(viewer.currentMatch, 1)
    }

    /// Delivers the key through the window, as AppKit does.
    private func press(_ keyCode: Int, _ characters: String, _ modifiers: NSEvent.ModifierFlags) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers.union(.function), timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(keyCode)))
        window.sendEvent(event)
    }
}
