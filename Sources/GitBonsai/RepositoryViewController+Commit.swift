import Foundation
import GitBonsaiCore
import GitEngine

extension RepositoryViewController: CommitDelegate {
    func commitDidSucceed() {
        commitFormController.clear()
    }

    func commitDidFail(_ operation: CommitUseCase.Operation, _ failure: ActionRunner.Failure) {
        let title: LocalizedStringResource = switch operation {
        case .commit, .commitAll: LocalizedStringResource("failure.commit.failed", defaultValue: "Commit failed", bundle: .module)
        case .amend: LocalizedStringResource("failure.commit.amendFailed", defaultValue: "Amend failed", bundle: .module)
        }
        report(failure, title: title)
    }

    /// Selects the working directory so the commit form shows, and puts the cursor into its subject; amend ticks the box and loads the last message.
    func showCommitForm(_ operation: CommitUseCase.Operation) {
        if let row = viewModel.currentRow { history.select(row: row, scroll: true) }
        commitFormController.select(operation)
        rightColumn.showsBar = showsCommitForm(at: history.singleSelection?.row)
        commitFormController.view.focusSubject()
    }
}
