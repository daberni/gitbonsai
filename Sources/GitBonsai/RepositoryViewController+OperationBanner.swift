import GitBonsaiCore
import GitEngine

extension RepositoryViewController: OperationBannerDelegate {
    func operationBannerDidRequestResolve() {
        guard let path = conflictStatus.openConflicts.first else { return }
        showWorkingDirectory()
        detail.files.selectedFiles = [FileSelection(path: path, originalPath: nil, source: .unstaged)]
        showConflict(path)
    }

    func operationBannerDidRequestMarkAllResolved() {
        markResolved(conflictStatus.openConflicts + conflictStatus.resolvedConflicts)
    }

    func operationBannerDidRequestPlan() {
        interactiveRebase.resumePlan()
    }

    func operationBannerDidStopOnConflicts(_ kind: OperationProgress.Kind, count: Int) {
        reportConflicts(kind.conflictTitle(count: count))
    }
}
