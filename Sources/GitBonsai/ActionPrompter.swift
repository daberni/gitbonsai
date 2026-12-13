import AppKit
import GitBonsaiCore
import GitEngine

/// Asks on the tab's window; a question or report of a tab in the background waits for the user to come back to it instead of being dropped.
@MainActor
final class ActionPrompter: Prompting {
    private let lifecycle: TabLifecycle
    private let toastView: Toast
    private let pasteboard: Pasteboard

    init(lifecycle: TabLifecycle, toast: Toast, pasteboard: Pasteboard) {
        self.lifecycle = lifecycle
        toastView = toast
        self.pasteboard = pasteboard
    }

    /// The form's values, or nil when it was cancelled.
    func ask(_ form: FormSheet) async -> FormSheet.Values? {
        guard let window = await lifecycle.windowWhenShown() else { return nil }
        return await form.run(on: window)
    }

    func confirm<Choice>(_ confirmation: Confirmation<Choice>) async -> Confirmation<Choice>.Answer {
        let alert = NSAlert(confirmation)
        let response: NSApplication.ModalResponse
        if let window = await lifecycle.windowWhenShown() {
            response = await alert.beginSheet(on: window)
        } else {
            response = .cancel
        }
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        let choice = confirmation.buttons.indices.contains(index) ? confirmation.buttons[index].choice : nil
        return Confirmation.Answer(choice: choice, isOptionChecked: alert.suppressionButton?.state == .on)
    }

    func saveLocation(title: LocalizedStringResource, suggestedName: String) async -> URL? {
        guard let window = await lifecycle.windowWhenShown() else { return nil }
        return await SheetSupport.chooseFile(title: title.text, name: suggestedName, on: window)
    }

    func toast(_ text: RefString, action: ToastAction?) {
        Log.failure.notice("toast: \(text.plain, privacy: .private)")
        toastView.show(text, action: action)
    }

    /// Says what went wrong: a sheet with one sentence, the ways forward as buttons and git's output collapsed below.
    func reportFailure(_ error: Error, title: LocalizedStringResource, actions: [FailureAction]) {
        // A cancelled write, or one already waiting in the queue, changed nothing and needs no word.
        if error is CancellationError { return }
        let gitError = error as? GitError
        let sentence = gitError?.summary ?? RefString(verbatim: error.localizedDescription)
        showSheet(title: title, summary: .verbatim(sentence), details: gitError?.details, actions: actions)
    }

    func chooseFailureAction<Choice>(title: LocalizedStringResource, summary: LocalizedStringResource, details: String?, buttons: [Confirmation<Choice>.Button]) async -> Choice? {
        Log.failure.error("sheet: \(title.text, privacy: .private): \(summary.text, privacy: .private)")
        guard let window = await lifecycle.windowWhenShown() else { return nil }
        let sheet = FailureSheet(title: RefString(title), summary: RefString(summary), details: details, actions: buttons, pasteboard: pasteboard)
        return await sheet.run(on: window)
    }
}

extension NSAlert {
    /// The alert that shows `confirmation`, including pills in its accessory.
    convenience init<Choice>(_ confirmation: Confirmation<Choice>) {
        self.init()
        alertStyle = confirmation.style == .informational ? .informational : .warning
        setConfirmation(confirmation.title, names: confirmation.names, info: confirmation.info)
        if let option = confirmation.option {
            showsSuppressionButton = true
            suppressionButton?.title = option.title
            suppressionButton?.state = option.isChecked ? .on : .off
        }
        for button in confirmation.buttons {
            addButton(withTitle: button.title).hasDestructiveAction = button.isDestructive
        }
        if confirmation.returnKey == .cancel, let first = buttons.first, let cancel = buttons.last, first !== cancel {
            first.keyEquivalent = ""
            cancel.keyEquivalent = "\r"
        }
    }

    /// The button Esc presses: Cancel, otherwise the last button, which is where an alert puts the choice that changes nothing.
    var cancelButton: NSButton? {
        buttons.first { $0.title == String(localized: "common.cancel", defaultValue: "Cancel", bundle: .module) } ?? buttons.last
    }

    /// Shows the alert as a sheet on which Esc presses `cancelButton`, as macOS dialogs do.
    /// NSAlert gives Esc only to a button titled "Cancel". A key equivalent is one key per button, so a cancel button that already holds ⏎, as in destructive confirmations and one-button reports, gets Esc from a key monitor for as long as the sheet is up.
    func beginSheet(on window: NSWindow) async -> NSApplication.ModalResponse {
        // An alert without buttons gets its "OK" only when it is shown; added here, it takes part in the Esc handling.
        if buttons.isEmpty { addButton(withTitle: "OK") }
        var monitor: Any?
        if let cancel = cancelButton, !buttons.contains(where: { $0.keyEquivalent == Self.escape }) {
            if cancel.keyEquivalent.isEmpty {
                cancel.keyEquivalent = Self.escape
            } else {
                let sheet = self.window
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    guard event.window === sheet, event.charactersIgnoringModifiers == Self.escape, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty else { return event }
                    cancel.performClick(nil)
                    return nil
                }
            }
        }
        let response = await beginSheetModal(for: window)
        if let monitor { NSEvent.removeMonitor(monitor) }
        return response
    }

    private static let escape = "\u{1b}"
}
