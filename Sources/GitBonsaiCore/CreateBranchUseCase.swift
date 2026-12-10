import GitEngine

package enum CreationStart {
    case ref(Ref)
    case commit(Commit)
}

@MainActor
package protocol CreateBranchDelegate: UseCaseDelegate {
    func showBranchCreation(from start: CreationStart?)
}

@MainActor
package final class CreateBranchUseCase {
    package weak var delegate: (any CreateBranchDelegate)?
    private let checkout: CheckoutUseCase
    private let runner: ActionRunner

    package init(context: RepositoryContext, checkout: CheckoutUseCase) {
        self.checkout = checkout
        runner = context.runner
    }

    package func run(name: String, start: Revision, checkout: Bool) async throws {
        let branch = Ref.localBranch(name)
        if checkout {
            try await self.checkout.run(.newBranch(branch, at: start))
            delegate?.useCaseDidFinish(.succeeded)
            return
        }
        let error = await runner.perform(failed: nil, note: "git branch") { worktree in
            try await worktree.repository.createBranch(branch, at: start)
        }
        if let error { throw error }
        delegate?.useCaseDidFinish(.succeeded)
    }
}
