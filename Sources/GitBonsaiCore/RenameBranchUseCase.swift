import GitEngine

@MainActor
package protocol RenameBranchDelegate: AnyObject {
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
            guard let name = await delegate?.renameBranchNewName(for: branch).map(Ref.localBranch), name != branch else { return }
            runner.run(failed: { [weak self] failure in self?.delegate?.renameBranchDidFail(failure) }, note: "git branch -m") { try await $0.repository.renameBranch(branch, to: name) }
        }
    }
}
