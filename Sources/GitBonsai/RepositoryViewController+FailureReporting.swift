import Foundation
import GitBonsaiCore
import GitEngine

extension RepositoryViewController {
    /// Tells a failed action the usual way: a stop on conflicts is a toast and the working directory shows the conflicted files, anything else a report under `title`, with the way to stash and try again when local changes were in the way.
    func report(_ failure: ActionRunner.Failure, title: LocalizedStringResource) {
        switch failure {
        case .failed(let error, let retryStashed):
            let retry = retryStashed.map { retry in [FailureAction(title: String(localized: "failure.action.stashAndRetry", defaultValue: "Stash changes and try again", bundle: .module), choice: { [weak self] in retry { self?.changesLeftInStash($0) } })] } ?? []
            prompter.report(error, title: title, actions: retry)
        case .stoppedOnConflicts(let operation, let files):
            let message = operation?.conflictTitle(count: files.count) ?? title
            reportConflicts(message)
        }
    }

    func reportConflicts(_ title: LocalizedStringResource, in worktree: Worktree? = nil) {
        let action = ToastAction(title: LocalizedStringResource("failure.toast.showConflicts", defaultValue: "Show conflicts", bundle: .module)) { [weak self] in
            guard let self else { return }
            if let worktree, worktree.path != viewModel.state.worktree.path {
                guard let target = onSwitchWorktree?(worktree) else { return }
                Task { await target.viewModel.loader.refresh(notes: [], focus: .current) }
            } else {
                showWorkingDirectory()
            }
        }
        prompter.toast(RefString(title), action: action)
        if let worktree, worktree.path != viewModel.state.worktree.path { return }
        showWorkingDirectory()
    }
}
