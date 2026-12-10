import Foundation
import GitEngine

/// How a fast-forward ended.
@MainActor
package protocol FastForwardDelegate: ChangesLeftInStashReporting, UseCaseDelegate {
    func fastForwardDidSucceed(_ branch: Ref, by commits: Int, to target: FastForwardUseCase.Target)
    /// Nothing moved, and git had nothing to do: `reason` says why.
    func fastForwardDidNotMove(_ branch: Ref, to target: FastForwardUseCase.Target, because reason: FastForwardUseCase.Refusal)
    /// The move went through; the local changes set aside for it stay in a stash.
    /// Git refused the move, possibly with an option to stash local changes and retry.
    func fastForwardDidFail(_ branch: Ref, _ failure: ActionRunner.Failure)
}

/// Runs a fast-forward to a ref or commit and reports what Git did.
@MainActor
package final class FastForwardUseCase {
    package enum Target {
        case ref(Ref, at: ObjectName)
        case commit(ObjectName)

        package var commitID: ObjectName {
            switch self {
            case .ref(_, let id), .commit(let id): id
            }
        }
    }

    package enum Refusal {
        /// The branch already contains the target.
        case upToDate
        /// The branch has commits that the target does not have.
        case diverged
    }

    package weak var delegate: (any FastForwardDelegate)?
    private let context: RepositoryContext
    package var state: RepositoryState { context.state }

    package init(context: RepositoryContext) {
        self.context = context
    }

    // MARK: Running

    /// Local changes always come along (`--autostash`). An untracked file in the way, which the autostash leaves alone, gets git's refusal with the offer to stash it and try again.
    /// The status line can undo the move; the carried changes stay in the working tree then.
    package func fastForward(to target: Target) {
        guard let branch = state.currentBranch else { return end(.declined) }
        fastForward(branch, to: target, in: state.worktree, stashingChanges: false)
    }

    private func fastForward(_ branch: Ref, to target: Target, in worktree: Worktree, stashingChanges: Bool) {
        let revision = Self.revision(of: target)
        let command = "git merge --ff-only \(revision)"
        let stash = "GitBonsai: before \(command)"
        Task { [self] in
            do {
                guard state.isCurrent(worktree) else { return end(.declined) }
                let (result, left) = try await context.write(undo: .head, operation: command) {
                    guard await worktree.currentHead()?.branch == branch else { throw CancellationError() }
                    if stashingChanges {
                        return try await ActionRunner.withStashedChanges(in: worktree, message: stash) { try await worktree.integrate(revision, mode: .fastForwardOnly) }
                    }
                    return (try await worktree.integrate(revision, mode: .fastForwardOnly), nil)
                }
                end(await finish(result, branch: branch, target: target, in: worktree, focus: .followHead, leftInStash: left))
            } catch {
                await context.refresh(focus: .followHead)
                var error = error
                if let both = error as? StashedOperationFailure {
                    delegate?.changesLeftInStash(both.left)
                    error = both.operationError
                }
                let retry: ActionRunner.StashedRetry?
                if !stashingChanges, let gitError = error as? GitError, gitError.isBlockedByLocalChanges {
                    // The fast-forward tells its delegate itself when the changes stay in the stash, and how the retry ended.
                    retry = { _ in self.fastForward(branch, to: target, in: worktree, stashingChanges: true) }
                } else {
                    retry = nil
                }
                delegate?.fastForwardDidFail(branch, .failed(error, retryStashed: retry))
                end(.failed)
            }
        }
    }

    /// Moves `branch` forward to HEAD without checking it out: as a ref when no worktree has it checked out, otherwise in its worktree, so its files move with it.
    /// A branch checked out nowhere can be put back from the status line; one checked out in another worktree is not, because Undo would move its ref without its files.
    package func fastForwardToHead(_ branch: Ref, current: Ref) {
        guard let head = state.headSHA else { return end(.declined) }
        let repository = state.repository
        Task { [self] in
            do {
                let owner = try await repository.worktree(checkingOut: branch)
                let result = if let owner {
                    try await context.write(operation: "git -C \(owner.path) merge --ff-only \(head.short)") { try await owner.integrate(head.revision, mode: .fastForwardOnly) }
                } else {
                    try await context.write(undo: .branch(branch), operation: "git fetch . HEAD:\(branch)") { try await repository.fastForward(branch, to: head.revision) }
                }
                end(await finish(result, branch: branch, target: .ref(current, at: head), in: owner, focus: .keepSelection, leftInStash: nil))
            } catch {
                await context.refresh(focus: .keepSelection)
                delegate?.fastForwardDidFail(branch, .failed(error, retryStashed: nil))
                end(.failed)
            }
        }
    }

    /// Tells what the fast-forward did; the status line shows its command when the branch moved. `left` is set when the changes stashed for a retry stay in their stash; git's own autostash is read from the result.
    /// A branch that did not move ends as declined.
    private func finish(_ result: BranchUpdate, branch: Ref, target: Target, in worktree: Worktree?, focus: HistoryFocusBehavior, leftInStash left: ChangesLeftInStash?) async -> UseCaseOutcome {
        let moved = switch result.outcome {
        case .fastForwarded, .integrated: true
        case .upToDate, .diverged: false
        }
        let command = moved ? result.commandLine : nil
        await context.refresh(notes: command.map { [.command($0)] } ?? [], focus: focus)

        var left = left
        if left == nil, result.localChangesConflicted, let worktree {
            left = await .autostash(in: worktree)
        }
        if let left {
            delegate?.changesLeftInStash(left)
            return moved ? .succeeded : .declined
        }
        switch result.outcome {
        case .fastForwarded(let commits):
            delegate?.fastForwardDidSucceed(branch, by: commits, to: target)
        case .integrated:
            break
        case .upToDate:
            delegate?.fastForwardDidNotMove(branch, to: target, because: .upToDate)
        case .diverged:
            delegate?.fastForwardDidNotMove(branch, to: target, because: .diverged)
        }
        return moved ? .succeeded : .declined
    }

    private func end(_ outcome: UseCaseOutcome) {
        delegate?.useCaseDidFinish(outcome)
    }

    // MARK: Targets

    private static func revision(of target: Target) -> Revision {
        switch target {
        case .ref(let ref, _): ref.revision
        case .commit(let id): id.revision
        }
    }
}
