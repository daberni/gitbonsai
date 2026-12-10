import GitEngine

extension RepositoryViewController: OperationBannerDelegate {
    func operationBannerDidRequestAmend() {
        amendAtEditStop()
    }

    func operationBannerDidRequestPlan() {
        interactiveRebase.resumePlan()
    }

    func operationBannerDidStopOnConflicts(_ kind: OperationProgress.Kind, count: Int) {
        reportConflicts(kind.conflictTitle(count: count))
    }
}
