import GitEngine

@MainActor
package protocol CherryPickDelegate: HistoryOperationDelegate {
    func cherryPickDidFail(_ failure: ActionRunner.Failure)
}

@MainActor
package final class CherryPickUseCase {
    package weak var delegate: (any CherryPickDelegate)?
    private let runner: ActionRunner

    package init(context: RepositoryContext) {
        runner = context.runner
    }

    package func cherryPick(_ commit: Commit) {
        let note = "git cherry-pick"
        runner.runHistoryOperation(note: note, failed: { [weak self] failure in self?.delegate?.cherryPickDidFail(failure) }, skipped: { [weak self] report in self?.delegate?.historyOperationDidSkip(report) }) { worktree in
            try await worktree.cherryPick(commit)
            return nil
        }
    }
}
