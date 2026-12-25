import GitEngine

@MainActor
package protocol ResetDelegate: UseCaseDelegate {
    /// A hard reset would lose something; true goes ahead.
    func resetShouldProceed(losing loss: ResetUseCase.Loss, on branch: Ref, to commit: Commit, hint: PublishedRewrite?) async -> Bool
    func resetDidFail(_ failure: ActionRunner.Failure)
}

@MainActor
package final class ResetUseCase {
    /// What a hard reset cannot bring back.
    package enum Loss {
        /// Commits that nothing else reaches once the branch has moved. Local changes go too, and matter less.
        case commits
        /// Uncommitted changes, or untracked files the target overwrites; every commit stays reachable.
        case localChanges
    }

    package weak var delegate: (any ResetDelegate)?
    private let context: RepositoryContext

    package init(context: RepositoryContext) {
        self.context = context
    }

    package func reset(_ branch: Ref, to commit: Commit, mode: ResetMode) {
        let worktree = context.worktree
        Task { [self] in
            let hint = await context.state.publishedRewrite(by: commit.id)
            guard context.worktree.path == worktree.path else { return end(.declined) }
            if mode == .hard {
                guard let head = await worktree.currentHead(), head.branch == branch else { return end(.declined) }
                if let loss = await loss(in: worktree, head: head, target: commit.id) {
                    guard await delegate?.resetShouldProceed(losing: loss, on: branch, to: commit, hint: hint) == true else { return end(.declined) }
                }
            }
            // Known limitation: a commit that lands between the question and the reset is dropped too, because `git reset` on the checked-out branch takes no expected old commit; Undo brings that commit back.
            context.runner.runHistoryWrite(note: "git reset --\(mode.rawValue)", published: hint, undo: .reset(mode), failed: { failure in self.delegate?.resetDidFail(failure) }, finished: { self.end($0) }) { active in
                guard active.path == worktree.path else { throw CancellationError() }
                try await active.reset(to: commit.id.revision, mode: mode)
            }
        }
    }

    private func end(_ outcome: UseCaseOutcome) {
        delegate?.useCaseDidFinish(outcome)
    }

    /// A read that fails counts as the loss it would have ruled out.
    private func loss(in worktree: Worktree, head: Worktree.Head, target: ObjectName) async -> Loss? {
        guard let commit = head.commit, let branch = head.branch else { return .commits }
        guard (try? await worktree.resetKeeps(commit, moving: branch, to: target)) == true else { return .commits }
        guard let status = try? await worktree.status(includeUntracked: false), status.entries.isEmpty else { return .localChanges }
        let overwritesUntracked = (try? await worktree.hardResetOverwritesUntrackedFiles(from: commit, to: target)) != false
        return overwritesUntracked ? .localChanges : nil
    }
}
