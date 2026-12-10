import GitEngine

@MainActor
package protocol BranchFromStashDelegate: UseCaseDelegate {
    func stashBranchName(for stash: StashEntry) async -> String?
    func stashBranchDidFail(_ failure: ActionRunner.Failure)
}

@MainActor
package final class BranchFromStashUseCase {
    package weak var delegate: (any BranchFromStashDelegate)?
    private let runner: ActionRunner

    package init(context: RepositoryContext) {
        runner = context.runner
    }

    package func createBranch(_ stash: StashEntry) {
        Task { [self] in
            guard let name = await delegate?.stashBranchName(for: stash) else {
                delegate?.useCaseDidFinish(.declined)
                return
            }
            runner.run(failed: { failure in self.delegate?.stashBranchDidFail(failure) }, note: "git stash branch \(name)", finished: { self.delegate?.useCaseDidFinish($0) }) { try await $0.createBranch(.localBranch(name), from: stash) }
        }
    }
}
