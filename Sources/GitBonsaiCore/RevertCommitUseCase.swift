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
        runner.runHistoryOperation(note: note, failed: { failure in self.delegate?.revertDidFail(failure) }, skipped: { report in self.delegate?.historyOperationDidSkip(report) }, finished: { self.delegate?.useCaseDidFinish($0) }) { worktree in
            try await worktree.revert(commit)
            return nil
        }
    }
}
