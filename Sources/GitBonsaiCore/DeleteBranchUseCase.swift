import GitEngine

@MainActor
package protocol DeleteBranchDelegate: ForcedRemovalConfirming {
    func deleteBranchShouldDelete(_ branch: Ref, with worktree: Worktree) async -> Bool
    func deleteBranchShouldDeleteRemote(_ branch: Ref, on remote: Remote) async -> Bool
    func deleteBranchTargets(_ deletion: BranchDeletion) async -> [BranchDeletion.Target]?
    func removalDidFail(_ operation: DeleteBranchUseCase.Operation, _ failure: ActionRunner.Failure)
}

/// Confirms and removes a local branch, a remote branch or selected counterparts.
@MainActor
package final class DeleteBranchUseCase {
    package enum Operation { case localBranch, remoteBranch, branches, worktree }

    package weak var delegate: (any DeleteBranchDelegate)?
    private let repository: Repository
    private let runner: ActionRunner

    package init(context: RepositoryContext) {
        repository = context.repository
        runner = context.runner
    }

    private func failed(_ operation: Operation) -> ActionRunner.FailureHandler {
        { [weak self] failure in self?.delegate?.removalDidFail(operation, failure) }
    }

    /// A branch checked out in another worktree can only go together with that worktree, which is asked for. A merged branch goes without asking and can be undone; an unmerged one asks first.
    package func delete(_ name: Ref, worktree: Worktree?) {
        Task {
            if let worktree {
                guard await delegate?.deleteBranchShouldDelete(name, with: worktree) == true else { return }
                guard await RemoveWorktreeUseCase.remove(worktree, with: runner, failed: failed(.worktree), shouldForce: { await delegate?.confirmRemovingWithChanges(worktree) == true }) else { return }
            }
            await Self.delete(name, with: runner, failed: failed(.localBranch), shouldForce: { await delegate?.confirmDeletingUnmerged(name) == true })
        }
    }

    /// Deletes a local branch, undoable from the status line; when git refuses it as unmerged, asks `shouldForce` before deleting it anyway. Removing a worktree with its branch deletes the branch the same way.
    static func delete(_ name: Ref, with runner: ActionRunner, failed: @escaping ActionRunner.FailureHandler, shouldForce: () async -> Bool) async {
        await runner.performOrForce(failed: failed, note: "git branch -d", forcedNote: "git branch -D", undo: .branch(name), refusedBecause: .unmergedBranch, shouldForce: shouldForce) { try await $0.repository.deleteBranch(name, force: $1) }
    }

    /// `branch` as the remote names it, `refs/heads/…`.
    package func deleteRemote(_ branch: Ref, on remote: Remote) {
        Task {
            guard await delegate?.deleteBranchShouldDeleteRemote(branch, on: remote) == true else { return }
            runner.run(failed: failed(.remoteBranch), note: "git push --delete") { try await $0.repository.push(.delete(branch, remote: remote)) }
        }
    }

    /// The local branch and its counterparts on every remote, after the delegate was shown each with its commit and whether it holds commits found nowhere else.
    package func deleteEverywhere(_ name: Ref) {
        Task {
            let deletion: BranchDeletion
            do {
                deletion = try await repository.branchDeletion(of: name)
            } catch {
                delegate?.removalDidFail(.localBranch, .failed(error, retryStashed: nil))
                return
            }
            guard let targets = await delegate?.deleteBranchTargets(deletion), !targets.isEmpty else { return }
            let note = targets.map(\.commandLine).joined(separator: " && ")
            runner.run(failed: failed(.branches), note: note) { try await $0.repository.delete(targets) }
        }
    }
}
