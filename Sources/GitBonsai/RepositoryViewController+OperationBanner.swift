import GitBonsaiCore
import GitEngine

extension RepositoryViewController: OperationBannerDelegate {
    func operationBannerDidRequestResolve() {
        guard let path = viewModel.state.status?.conflicted.first?.path else { return }
        showWorkingDirectory()
        detail.files.selectedFiles = [FileSelection(path: path, originalPath: nil, source: .unstaged)]
        showConflict(path)
    }

    func operationBannerDidRequestMarkAllResolved() {
        markResolved(conflictStatus.openConflicts)
    }

    func operationBannerDidRequestPlan() {
        interactiveRebase.resumePlan()
    }

    func operationBannerDidStopOnConflicts(_ kind: OperationProgress.Kind, count: Int) {
        reportConflicts(kind.conflictTitle(count: count))
    }
}
