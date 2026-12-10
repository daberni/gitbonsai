import GitEngine

@MainActor
package protocol DropStashDelegate: UseCaseDelegate {
    func stashShouldDrop(_ stash: StashEntry) async -> Bool
    func stashDropDidFail(_ failure: ActionRunner.Failure)
}

@MainActor
package final class DropStashUseCase {
    package weak var delegate: (any DropStashDelegate)?
    private let runner: ActionRunner

    package init(context: RepositoryContext) {
        runner = context.runner
    }

    package func drop(_ stash: StashEntry) {
        Task { [self] in
            guard await delegate?.stashShouldDrop(stash) == true else {
                delegate?.useCaseDidFinish(.declined)
                return
            }
            runner.run(failed: { failure in self.delegate?.stashDropDidFail(failure) }, note: "git stash drop \(stash.selector)", finished: { self.delegate?.useCaseDidFinish($0) }) { try await $0.repository.dropStash(stash) }
        }
    }
}
