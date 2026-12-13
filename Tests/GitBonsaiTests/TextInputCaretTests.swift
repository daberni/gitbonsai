import AppKit
import XCTest
@testable import GitBonsai

/// Typing at the end of a text longer than its field must keep the caret inside the field, left of an accessory such as the subject's counter.
@MainActor
final class TextInputCaretTests: XCTestCase {
    func testCaretAtTheEndOfALongTextStaysInsideTheField() throws {
        OffscreenTesting.prepared
        let input = TextInput(accessory: NSTextField(labelWithString: "49"), accessoryWidth: Theme.MessageEditor.counterWidth)
        input.font = Theme.title
        input.stringValue = "Keep long names in confirmation pills on one line, far beyond the field"
        let window = NSWindow(contentRect: CGRect(origin: OffscreenTesting.origin, size: CGSize(width: 300, height: 60)), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = NSView()
        window.contentView!.addSubview(input)
        input.frame = CGRect(x: 0, y: 10, width: 300, height: Theme.TextField.height)
        window.layoutIfNeeded()
        window.makeFirstResponder(input.field)
        let editor = try XCTUnwrap(input.field.currentEditor() as? NSTextView)
        editor.selectedRange = NSRange(location: (editor.string as NSString).length, length: 0)
        editor.insertText("x", replacementRange: editor.selectedRange())
        window.layoutIfNeeded()

        let layout = try XCTUnwrap(editor.layoutManager)
        let lastGlyph = layout.glyphIndexForCharacter(at: (editor.string as NSString).length - 1)
        let container = try XCTUnwrap(editor.textContainer)
        let lastGlyphRect = layout.boundingRect(forGlyphRange: NSRange(location: lastGlyph, length: 1), in: container)
        let caret = input.field.convert(CGPoint(x: lastGlyphRect.maxX, y: 0), from: editor).x
        XCTAssertLessThanOrEqual(caret, input.field.bounds.maxX)
    }
}
