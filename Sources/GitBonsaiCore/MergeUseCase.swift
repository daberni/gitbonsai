import GitEngine

@MainActor
package protocol MergeDelegate: AnyObject {
    func mergeDidFail(_ failure: ActionRunner.Failure)
}

/// Merges a branch into the checked-out branch and records the previous HEAD for undo.
@MainActor
package final class MergeUseCase {
    package weak var delegate: (any MergeDelegate)?
    private let runner: ActionRunner

    package init(context: RepositoryContext) {
        runner = context.runner
    }

    package func merge(_ branch: Ref) {
        // Git uses the provided branch name in the merge commit message.
        runner.run(failed: { [weak self] failure in self?.delegate?.mergeDidFail(failure) }, note: "git merge", focus: .followHead, undo: .head) { try await $0.merge(Revision(branch.shortName)) }
    }
}
