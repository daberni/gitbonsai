import Foundation
import GitBonsaiCore
import GitEngine

/// Presents the interactive rebase sheet and reports its outcome in this tab.
extension RepositoryViewController: InteractiveRebaseDelegate {
    func interactiveRebasePlan(for question: InteractiveRebaseUseCase.Question) async -> RebasePlan? {
        guard let window = await context.lifecycle.windowWhenShown() else { return nil }
        let picker = RebaseBasePicker(base: question.base, catalog: question.catalog, worktree: question.worktree, initialNote: question.initialNote, model: question.model)
        let sheet = InteractiveRebaseSheet(model: question.model, basePicker: picker, columnStore: ColumnStore(persistence: context.app.persistence))
        return await sheet.run(on: window)
    }

    func interactiveRebaseDidStop(onFailedCommand command: String, output: String) {
        let title = LocalizedStringResource("failure.rebase.execStopped", defaultValue: "“\(command)” failed, rebase stopped", bundle: .module)
        let info = LocalizedStringResource("rebase.execStopped.info", defaultValue: "The rebase waits at this step. Fix the problem, then continue, or abort the rebase.", bundle: .module, comment: "Failure sheet after a command of the rebase todo list failed; the command's output follows as details.")
        prompter.showSheet(title: title, summary: info, details: output.isEmpty ? nil : output)
    }

    func interactiveRebaseDidFail(_ operation: InteractiveRebaseUseCase.Operation, _ failure: ActionRunner.Failure) {
        let title: LocalizedStringResource = switch operation {
        case .plan: LocalizedStringResource("failure.rebase.interactiveNotPossible", defaultValue: "Interactive rebase not possible", bundle: .module)
        case .singleStep: LocalizedStringResource("failure.rebase.notPossible", defaultValue: "Rebase not possible", bundle: .module)
        case .rebase: LocalizedStringResource("failure.rebase.failed", defaultValue: "Rebase failed", bundle: .module)
        }
        report(failure, title: title)
    }
}
