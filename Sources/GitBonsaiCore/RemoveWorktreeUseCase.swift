import GitEngine

/// The questions before git is forced past its refusal; removing a worktree and deleting a branch ask both.
@MainActor
package protocol ForcedRemovalConfirming: AnyObject {
    func confirmRemovingWithChanges(_ worktree: Worktree) async -> Bool
    /// `unmergedCommits` counts the commits no other branch reaches, which deleting `branch` loses.
    func confirmDeletingUnmerged(_ branch: Ref, unmergedCommits: Int) async -> Bool
}

@MainActor
package protocol RemoveWorktreeDelegate: ForcedRemovalConfirming, UseCaseDelegate {
    /// `unmergedCommits` counts the commits of the worktree's branch that no other branch reaches; deleting the branch with the worktree loses them.
    func worktreeRemoval(of worktree: Worktree, unmergedCommits: Int) async -> RemoveWorktreeUseCase.Removal?
    func worktreeShouldRemoveLocked(_ worktree: Worktree) async -> Bool
    func worktreeRemovalDidFail(_ failure: ActionRunner.Failure, deletingBranch: Bool)
}

@MainActor
package final class RemoveWorktreeUseCase {
    package weak var delegate: (any RemoveWorktreeDelegate)?
    private let repository: Repository
    private let runner: ActionRunner

    package init(context: RepositoryContext) {
        repository = context.repository
        runner = context.runner
    }

    package enum Removal { case worktreeOnly, withBranch }

    private func failed(deletingBranch: Bool = false) -> ActionRunner.FailureHandler {
        { failure in self.delegate?.worktreeRemovalDidFail(failure, deletingBranch: deletingBranch) }
    }

    /// Asks first, with the choice to delete the worktree's branch as well and how many of its commits that loses; the branch goes only once the worktree is gone.
    /// Since that one question already named the unmerged commits, an unmerged branch is deleted without asking again; one that only became unmerged meanwhile still asks.
    package func remove(_ worktree: Worktree) {
        Task { [self] in
            let unmerged = if let branch = worktree.branch { (try? await repository.commitsOnlyIn(branch)) ?? 0 } else { 0 }
            guard let removal = await delegate?.worktreeRemoval(of: worktree, unmergedCommits: unmerged) else { return finish(.declined) }
            let removed = await Self.remove(worktree, with: runner, failed: failed(), shouldForce: { await delegate?.confirmRemovingWithChanges(worktree) == true })
            guard removed == .succeeded, removal == .withBranch, let branch = worktree.branch else { return finish(removed) }
            finish(await DeleteBranchUseCase.delete(branch, with: runner, failed: failed(deletingBranch: true), shouldForce: { unmerged > 0 ? true : await delegate?.confirmDeletingUnmerged(branch, unmergedCommits: (try? await repository.commitsOnlyIn(branch)) ?? 0) == true }))
        }
    }

    /// Removes a worktree; when git refuses it for modified or untracked files, asks `shouldForce` before removing it anyway. Deleting a branch with its worktree removes the worktree the same way.
    static func remove(_ worktree: Worktree, with runner: ActionRunner, failed: @escaping ActionRunner.FailureHandler, shouldForce: () async -> Bool) async -> UseCaseOutcome {
        let path = worktree.path
        return await runner.performOrForce(failed: failed, note: "git worktree remove", forcedNote: "git worktree remove --force", refusedBecause: .dirtyWorktree, shouldForce: shouldForce) { try await $0.repository.removeWorktree(at: path, force: $1) }
    }

    /// Only git's record is left; `--force` removes it without touching other missing worktrees, as a prune would. A locked one asks first, since the lock was meant to keep it, and needs `-f -f`.
    package func removeMissing(_ worktree: Worktree) {
        let path = worktree.path
        let locked = worktree.isLocked
        Task { [self] in
            if locked {
                guard await delegate?.worktreeShouldRemoveLocked(worktree) == true else { return finish(.declined) }
            }
            runner.run(failed: failed(), note: locked ? "git worktree remove -f -f" : "git worktree remove --force", finished: { self.finish($0) }) { try await $0.repository.removeWorktree(at: path, force: true, overridingLock: locked) }
        }
    }

    private func finish(_ outcome: UseCaseOutcome) {
        delegate?.useCaseDidFinish(outcome)
    }
}
