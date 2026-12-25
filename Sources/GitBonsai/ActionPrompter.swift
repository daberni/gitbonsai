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
        guard let window = await lifecycle.windowWhenShown() else { return Confirmation.Answer(choice: nil) }
        let sheet = DialogSheet(confirmation)
        let option = confirmation.option.map { option in
            let box = Checkbox(option.title)
            box.isOn = option.isChecked
            sheet.addContent(box)
            return box
        }
        let pressed = await sheet.run(on: window)
        return Confirmation.Answer(choice: pressed.flatMap { confirmation.buttons[$0].choice }, isOptionChecked: option?.isOn == true)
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
        let question = Confirmation(title: title, info: summary, buttons: buttons.isEmpty ? [.ok] : buttons + [.cancel])
        let sheet = DialogSheet(question, kind: .failure)
        if let details { sheet.addDetails(details, pasteboard: pasteboard) }
        return await sheet.run(on: window).flatMap { question.buttons[$0].choice }
    }
}
