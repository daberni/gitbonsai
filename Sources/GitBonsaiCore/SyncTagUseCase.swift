import GitEngine

@MainActor
package protocol SyncTagDelegate: UseCaseDelegate {
    func tagShouldReplace(_ tag: Ref, on remote: Remote) async -> Bool
    func tagFetchDidFail(_ failure: ActionRunner.Failure)
    func tagPushDidFail(_ failure: ActionRunner.Failure)
}

@MainActor
package final class SyncTagUseCase {
    package weak var delegate: (any SyncTagDelegate)?
    private let runner: ActionRunner

    package init(context: RepositoryContext) {
        runner = context.runner
    }

    package func fetch(_ name: Ref, from remote: Remote) {
        runner.run(failed: { failure in self.delegate?.tagFetchDidFail(failure) }, note: "git fetch --no-tags \(remote) \(name):\(name)", finished: { self.delegate?.useCaseDidFinish($0) }) { try await $0.repository.fetch(.tag(name, remote: remote)) }
    }

    package func push(_ name: Ref, to remote: Remote) {
        Task { [self] in
            let outcome = await runner.performOrForce(failed: { failure in self.delegate?.tagPushDidFail(failure) }, note: "git push \(remote) \(name)", forcedNote: "git push --force \(remote) \(name)", refusedBecause: .tagAlreadyExists, shouldForce: { await self.delegate?.tagShouldReplace(name, on: remote) == true }) { worktree, force in
                try await worktree.repository.push(.tag(name, remote: remote, force: force))
            }
            delegate?.useCaseDidFinish(outcome)
        }
    }
}
