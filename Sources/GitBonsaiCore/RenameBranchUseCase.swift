import GitEngine

@MainActor
package protocol RenameBranchDelegate: UseCaseDelegate {
    func renameBranchNewName(for branch: Ref) async -> String?
    func renameBranchDidFail(_ failure: ActionRunner.Failure)
}

@MainActor
package final class RenameBranchUseCase {
    package weak var delegate: (any RenameBranchDelegate)?
    private let runner: ActionRunner

    package init(context: RepositoryContext) {
        runner = context.runner
    }

    package func rename(_ branch: Ref) {
        Task { [self] in
            guard let name = await delegate?.renameBranchNewName(for: branch).map(Ref.localBranch), name != branch else {
                delegate?.useCaseDidFinish(.declined)
                return
            }
            runner.run(failed: { failure in self.delegate?.renameBranchDidFail(failure) }, note: "git branch -m", finished: { self.delegate?.useCaseDidFinish($0) }) { try await $0.repository.renameBranch(branch, to: name) }
        }
    }
}
