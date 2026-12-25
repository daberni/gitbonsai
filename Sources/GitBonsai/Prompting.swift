import Foundation

/// A way forward that a failure offers, such as "Stash changes and try again". The first one is the sheet's default button.
typealias FailureAction = Confirmation<@MainActor () -> Void>.Button

/// How a repository tab asks and tells the user: forms, confirmations, save locations, reports of failed git commands, toasts and the way to the conflicts.
/// One implementation per tab, shared by all its controllers.
@MainActor
protocol Prompting: AnyObject, Sendable {
    func ask(_ form: FormSheet) async -> FormSheet.Values?
    /// The button pressed, or no choice when the question was dismissed or the tab closed first.
    func confirm<Choice>(_ confirmation: Confirmation<Choice>) async -> Confirmation<Choice>.Answer
    func saveLocation(title: LocalizedStringResource, suggestedName: String) async -> URL?
    /// Shows what went wrong in a sheet; `report` leaves out the actions.
    func reportFailure(_ error: Error, title: LocalizedStringResource, actions: [FailureAction])
    func chooseFailureAction<Choice>(title: LocalizedStringResource, summary: LocalizedStringResource, details: String?, buttons: [Confirmation<Choice>.Button]) async -> Choice?
    func toast(_ text: RefString, action: ToastAction?)
}

extension Prompting {
    func showSheet(title: LocalizedStringResource, summary: LocalizedStringResource, details: String?, actions: [FailureAction] = []) {
        Task {
            if let run = await chooseFailureAction(title: title, summary: summary, details: details, buttons: actions) { run() }
        }
    }

    /// A question with a confirm button and Cancel; `destructive` marks the confirm button red. `names` are the refs it acts on, shown as full pills between the short title and `info`.
    func confirm(_ title: LocalizedStringResource, names: RefString? = nil, info: LocalizedStringResource? = nil, button: LocalizedStringResource, destructive: Bool = true) async -> Bool {
        await confirm(.question(title, names: names, info: info.map(RefString.init), confirm: button, destructive: destructive)).isConfirmed
    }

    func report(_ error: Error, title: LocalizedStringResource, actions: [FailureAction] = []) {
        reportFailure(error, title: title, actions: actions)
    }

    func toast(_ text: RefString) {
        toast(text, action: nil)
    }
}
