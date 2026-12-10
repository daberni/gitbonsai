import GitEngine

@MainActor
package protocol ApplyStashDelegate: AnyObject {
    func stashApplyDidFail(_ failure: ActionRunner.Failure, isPop: Bool)
}

@MainActor
package final class ApplyStashUseCase {
    package weak var delegate: (any ApplyStashDelegate)?
    private let runner: ActionRunner
    private let state: RepositoryState

    package init(context: RepositoryContext) {
        runner = context.runner
        state = context.state
    }

    private func failed(isPop: Bool) -> ActionRunner.FailureHandler {
        { [weak self] failure in self?.delegate?.stashApplyDidFail(failure, isPop: isPop) }
    }

    package func apply(_ stash: StashEntry) {
        runner.run(failed: failed(isPop: false), note: "git stash apply \(stash.selector)", focus: .current) { try await $0.applyStash(stash) }
    }

    package func popNewest() {
        if let stash = state.snapshot.stashes.first { pop(stash) }
    }

    package func pop(_ stash: StashEntry) {
        runner.run(failed: failed(isPop: true), note: "git stash pop \(stash.selector)", focus: .current) { try await $0.popStash(stash) }
    }
}
