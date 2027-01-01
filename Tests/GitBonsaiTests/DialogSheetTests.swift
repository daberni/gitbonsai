import AppKit
import GitEngine
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// The app's own sheet answers the keys an alert would: Return presses the default button, Esc leaves everything as it is.
@MainActor
final class DialogSheetTests: XCTestCase {
    private func answer(to key: UInt16, _ character: String, protectsReturn: Bool) async throws -> Int? {
        let parent = Snapshot.window(for: NSView(), size: Theme.Window.defaultSize, appearance: .aqua)
        defer { parent.close() }
        let dialog = DialogSheet(Confirmation.question("Discard Changes?", confirm: "Discard", protectsReturn: protectsReturn))
        let response = Task { await dialog.run(on: parent) }
        let sheet = try await SheetUI.presented(on: parent)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: sheet.windowNumber, context: nil, characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: key))
        sheet.sendEvent(event)
        // A key nothing answered would leave the sheet open and the test waiting.
        if parent.attachedSheet != nil {
            XCTFail("the key left the sheet open")
            SheetUI.dismiss(on: parent)
        }
        return await response.value
    }

    func testReturnConfirms() async throws {
        let response = try await answer(to: KeyCode.return, "\r", protectsReturn: false)
        XCTAssertEqual(response, 0)
    }

    func testReturnCancelsAProtectedConfirmation() async throws {
        let response = try await answer(to: KeyCode.return, "\r", protectsReturn: true)
        XCTAssertEqual(response, 1)
    }

    func testEscapeCancels() async throws {
        let response = try await answer(to: KeyCode.escape, "\u{1b}", protectsReturn: false)
        XCTAssertNil(response)
    }
    /// A notice offers OK and a way to drop commits, but no Cancel: Esc must press neither.
    func testEscapeNeverPressesADestructiveButton() async throws {
        let parent = Snapshot.window(for: NSView(), size: Theme.Window.defaultSize, appearance: .aqua)
        defer { parent.close() }
        let dialog = DialogSheet(Confirmation<Bool>(title: RefString(verbatim: "Branch not updated"), buttons: [.ok, .init(title: "Reset", choice: true, isDestructive: true)]))
        let response = Task { await dialog.run(on: parent) }
        let sheet = try await SheetUI.presented(on: parent)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: sheet.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: KeyCode.escape))
        sheet.sendEvent(event)
        let answer = await response.value
        XCTAssertNil(answer)
    }
}

/// A form's multi-line message takes Return for its own lines, so the other keys must lead out of it.
@MainActor
final class FormSheetMessageKeyTests: XCTestCase {
    private struct Presented {
        let parent: NSWindow
        let sheet: NSWindow
        let name: NSTextField
        let message: NSTextView
        let answer: Task<FormSheet.Values?, Never>
    }

    private func present() async throws -> Presented {
        let parent = Snapshot.window(for: NSView(), size: Theme.Window.defaultSize, appearance: .aqua)
        let form = FormSheet(title: .verbatim("Create Tag"), confirm: .verbatim("Create"))
        form.addField(key: "name", label: .verbatim("Name"), value: "v1")
        form.addMessage(label: .verbatim("Message"), value: "Release")
        let answer = Task { await form.run(on: parent) }
        let sheet = try await SheetUI.presented(on: parent)
        let views = SheetUI.descendants(of: try XCTUnwrap(sheet.contentView))
        let name = try SheetUI.control(NSTextField.self, identifiedBy: "formSheet.name", in: sheet)
        let message = try XCTUnwrap(views.compactMap { $0 as? NSTextView }.first { !$0.isFieldEditor })
        XCTAssertTrue(sheet.makeFirstResponder(message))
        return Presented(parent: parent, sheet: sheet, name: name, message: message, answer: answer)
    }

    private func key(_ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = [], in sheet: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: sheet.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    func testTabLeavesTheMessageAsItIs() async throws {
        for (characters, modifiers) in [("\t", NSEvent.ModifierFlags()), ("\u{19}", .shift)] {
            let form = try await present()
            defer { SheetUI.close(form.parent) }
            form.sheet.sendEvent(try key(48, characters, modifiers, in: form.sheet))
            XCTAssertEqual(form.message.string, "Release")
            XCTAssertFalse(form.sheet.firstResponder === form.message, "the focus moves on")
            XCTAssertNotNil(form.name.currentEditor(), "the name is the only other field")
        }
    }

    func testCommandReturnConfirmsFromTheMessage() async throws {
        let form = try await present()
        defer { SheetUI.close(form.parent) }
        XCTAssertTrue(form.sheet.performKeyEquivalent(with: try key(KeyCode.return, "\r", .command, in: form.sheet)))
        guard form.parent.attachedSheet == nil else { return XCTFail("the key left the form open") }
        let values = await form.answer.value
        XCTAssertEqual(values?.text[FormSheet.messageKey], "Release")
    }

    func testCommandReturnWaitsForACompleteForm() async throws {
        let form = try await present()
        defer { SheetUI.close(form.parent) }
        SheetUI.enter("", in: form.name)
        _ = form.sheet.performKeyEquivalent(with: try key(KeyCode.return, "\r", .command, in: form.sheet))
        XCTAssertNotNil(form.parent.attachedSheet)
    }
}

@MainActor
final class FormSheetRefPickerTests: XCTestCase {
    func testTheRefPickerIsNamedByItsCaption() async throws {
        let parent = Snapshot.window(for: NSView(), size: Theme.Window.defaultSize, appearance: .aqua)
        defer { SheetUI.close(parent) }
        let form = FormSheet(title: .verbatim("Set Upstream"), confirm: .verbatim("Set"))
        form.addRefPicker(key: "upstream", label: .verbatim("Remote branch"), catalog: RefCatalog(refs: RefListing(), current: []), selection: nil)
        let answer = Task { await form.run(on: parent) }
        defer { answer.cancel() }
        let sheet = try await SheetUI.presented(on: parent)
        XCTAssertEqual(try SheetUI.control(RefPickerButton.self, identifiedBy: "formSheet.upstream", in: sheet).accessibilityLabel(), "Remote branch")
    }
}
