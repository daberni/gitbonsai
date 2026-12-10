import GitBonsaiCore
import AppKit
import GitEngine

/// Editing a commit message in place, and amending at an edit stop.
extension RepositoryViewController {
    // MARK: Message editing

    /// The focus goes back to the history. After a reword the panel shows the selected commit afresh, so no editor of a commit that is gone stays open.
    func messageEditingClosed() {
        if detail.messageEditor != nil {
            shownSelection = nil
            selectionChanged(to: history.selectedRows)
        }
        view.window?.makeFirstResponder(history.tableView)
    }

    /// At an edit stop the commit form amends the stopped commit: shown under the working directory, or under HEAD while nothing changed.
    func amendAtEditStop() {
        guard let row = viewModel.currentRow else { return }
        history.select(row: row, scroll: true)
        rightColumn.showsBar = true
        commitFormController.select(.amend)
    }
}
