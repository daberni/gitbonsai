import GitEngine

@MainActor
package protocol BranchFromStashDelegate: AnyObject {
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
            guard let name = await delegate?.stashBranchName(for: stash) else { return }
            runner.run(failed: { [weak self] failure in self?.delegate?.stashBranchDidFail(failure) }, note: "git stash branch \(name)") { try await $0.createBranch(.localBranch(name), from: stash) }
        }
    }
}
