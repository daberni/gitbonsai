import GitBonsaiCore
import GitEngine

extension RepositoryViewController: OperationBannerDelegate {
    func operationBannerDidRequestResolve() {
        guard let path = conflictStatus.openConflicts.first else { return }
        showWorkingDirectory()
        openFiles([FileSelection(path: path, source: .unstaged)])
    }

    func operationBannerDidRequestMarkAllResolved() {
        markResolved(conflictStatus.files)
    }

    func operationBannerDidRequestPlan() {
        interactiveRebase.resumePlan()
    }

    func operationBannerDidStopOnConflicts(_ kind: OperationProgress.Kind, count: Int) {
        reportConflicts(kind.conflictTitle(count: count))
    }
}
