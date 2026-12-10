import GitEngine

@MainActor
package protocol RevertCommitDelegate: HistoryOperationDelegate {
    func revertDidFail(_ failure: ActionRunner.Failure)
}

@MainActor
package final class RevertCommitUseCase {
    package weak var delegate: (any RevertCommitDelegate)?
    private let runner: ActionRunner

    package init(context: RepositoryContext) {
        runner = context.runner
    }

    package func revert(_ commit: Commit) {
        let note = commit.parents.count > 1 ? "git revert -m 1" : "git revert"
        runner.runHistoryOperation(note: note, failed: { [weak self] failure in self?.delegate?.revertDidFail(failure) }, skipped: { [weak self] report in self?.delegate?.historyOperationDidSkip(report) }) { worktree in
            try await worktree.revert(commit)
            return nil
        }
    }
}
