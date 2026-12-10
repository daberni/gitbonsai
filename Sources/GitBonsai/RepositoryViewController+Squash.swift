import Foundation
import GitBonsaiCore
import GitEngine

/// What squashing asks and tells in this tab: the texts, shown through the tab's prompter.
extension RepositoryViewController: SquashDelegate {
    func squashMessage(for count: Int, proposed: String, hint: PublishedRewrite?) async -> String? {
        let form = FormSheet(title: LocalizedStringResource("rebase.squash.sheet.title", defaultValue: "Squash \(count) Commits", bundle: .module), info: hint.map { .verbatim($0.text.plain) }, confirm: LocalizedStringResource("rebase.squash.sheet.confirm", defaultValue: "Squash", bundle: .module))
        form.addMessage(label: LocalizedStringResource("rebase.squash.sheet.message", defaultValue: "Message", bundle: .module), value: proposed)
        return await prompter.ask(form)?.text[FormSheet.messageKey]
    }

    func squashDidFail(_ failure: ActionRunner.Failure) {
        report(failure, title: LocalizedStringResource("failure.squash.notPossible", defaultValue: "Squash not possible", bundle: .module))
    }
}
