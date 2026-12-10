import System
import GitEngine

@MainActor
package protocol WorktreeLockDelegate: UseCaseDelegate {
    func worktreeLock(for worktree: Worktree) async -> WorktreeLockUseCase.Lock?
    func worktreeLockDidFail(_ failure: ActionRunner.Failure, unlocking: Bool)
}

@MainActor
package final class WorktreeLockUseCase {
    package weak var delegate: (any WorktreeLockDelegate)?
    private let runner: ActionRunner

    package init(context: RepositoryContext) {
        runner = context.runner
    }

    package struct Lock {
        package let reason: String?

        package init(reason: String?) {
            self.reason = reason
        }
    }

    package func lock(_ worktree: Worktree) {
        Task { [self] in
            guard let lock = await delegate?.worktreeLock(for: worktree) else {
                delegate?.useCaseDidFinish(.declined)
                return
            }
            runner.run(failed: { failure in self.delegate?.worktreeLockDidFail(failure, unlocking: false) }, note: "git worktree lock", finished: { self.delegate?.useCaseDidFinish($0) }) {
                try await $0.repository.lockWorktree(at: worktree.path, reason: lock.reason)
            }
        }
    }

    package func unlock(_ path: FilePath) {
        runner.run(failed: { failure in self.delegate?.worktreeLockDidFail(failure, unlocking: true) }, note: "git worktree unlock", finished: { self.delegate?.useCaseDidFinish($0) }) { try await $0.repository.unlockWorktree(at: path) }
    }
}
