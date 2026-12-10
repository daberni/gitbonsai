import Foundation
import GitEngine

extension StagingUseCase {
    /// What "Discard all" takes back: every change, or the unstaged ones alone.
    package enum DiscardScope {
        case everything, unstaged
    }

    /// The answer to "Discard all": the tracked changes alone, or the untracked files to the Trash as well.
    package enum DiscardAllChoice {
        case tracked, includingUntracked
    }

    /// Asks first, and whether the untracked files go too; those go to the Trash, not away for good, since git cannot bring them back.
    /// Conflicted files are left out of the unstaged scope; the whole scope puts them back to HEAD too, while the operation stays in progress.
    package func discardAll(_ scope: DiscardScope) {
        guard let status = context.state.status else { return finish(.declined) }
        let tracked = status.entries.filter { !$0.isUntracked && !$0.isIgnored }
        let unstaged = tracked.filter { $0.conflict == nil && $0.worktreeState != .unmodified }.map(\.path)
        let count = scope == .everything ? tracked.count : unstaged.count
        let untracked = status.entries.filter(\.isUntracked).map(\.path)
        guard count > 0 || !untracked.isEmpty else { return finish(.declined) }
        let root = URL(fileURLWithPath: context.worktree.path.string)
        Task {
            guard let choice = await delegate?.stagingDiscardAllChoice(scope, files: count, untracked: untracked.count) else { return finish(.declined) }
            let trash = choice == .includingUntracked ? untracked.map { root.appendingPathComponent($0) } : []
            let note = scope == .everything ? "git restore --source=HEAD --staged --worktree -- :/" : "git restore --worktree -- …"
            context.runner.run(failed: failed(.discard), note: note, then: { self.onChange?() }, finished: { self.finish($0) }) { worktree in
                if scope == .everything, count > 0 {
                    try await worktree.discardAllChanges()
                } else {
                    try await worktree.discardUnstagedChanges(unstaged)
                }
                for file in trash { try FileManager.default.trashItem(at: file, resultingItemURL: nil) }
            }
        }
    }
}
