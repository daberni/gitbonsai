import GitBonsaiCore
import AppKit
import GitEngine

/// A conflicted file of the working directory opens the conflict view in the history pane instead of a diff; resolving it moves on to the next one.
extension RepositoryViewController {
    // MARK: Conflicts

    /// Whether a file chosen in the detail panel is one of the working directory's unresolved conflicts.
    func isConflict(_ selection: FileSelection) -> Bool {
        selection.source == .unstaged && viewModel.state.status?.conflicted.contains { $0.path == selection.path } == true
    }

    func showConflict(_ path: String) {
        diff.clear()
        // The file stays selected, so it keeps its settings for a diff of several files.
        diff.model.select([FileSelection(path: path, originalPath: nil, source: .unstaged)])
        conflicts.show(path: path) { [weak self] in
            guard let self else { return }
            historyPane.show(conflicts.view)
            conflicts.scrollToTop()
        }
    }

    /// The next unmerged file opens, open conflicts first; with none left the graph comes back, where the banner offers Continue. A file being edited stays: its conflict was resolved in another window.
    private func conflictResolved(_ path: String) {
        guard diff.editor == nil else { return }
        let remaining = (conflictStatus.openConflicts + conflictStatus.resolvedConflicts).filter { $0 != path }
        guard let next = remaining.first else {
            diff.close()
            conflicts.close()
            historyPane.show(history.view)
            detail.files.selectedFiles = []
            view.window?.makeFirstResponder(history.tableView)
            return
        }
        let selection = FileSelection(path: next, originalPath: nil, source: .unstaged)
        detail.files.selectedFiles = [selection]
        showConflict(next)
    }

    func wireConflicts() {
        conflicts.onFilesDidChange = { [weak self] in self?.filesDidChange() }
        conflicts.onQuestion = { [weak self] in self?.onQuestion?() }
        conflicts.onClose = { [weak self] in self?.showGraph() }
        conflicts.onResolved = { [weak self] path in self?.conflictResolved(path) }
        detail.files.resolveAllMenu = { [weak self] in MenuAdapter.menu(self?.resolveAllConflictsMenu() ?? []) }
    }
}
