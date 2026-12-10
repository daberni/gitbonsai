import GitEngine

@MainActor
package protocol DropStashDelegate: AnyObject {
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
            guard await delegate?.stashShouldDrop(stash) == true else { return }
            runner.run(failed: { [weak self] failure in self?.delegate?.stashDropDidFail(failure) }, note: "git stash drop \(stash.selector)") { try await $0.repository.dropStash(stash) }
        }
    }
}
