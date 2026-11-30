import Foundation
import GitEngine

/// The parts of a read that follow the snapshot: the time of the last fetch and the worktrees' counters.
extension RepositoryViewModel {
    func showRefsFailure(_ message: String) {
        setSummary(String(localized: "history.status.refsFailed", defaultValue: "Reading refs failed: \(message)", bundle: .module))
    }

    func loadLastFetch() async {
        lastFetch = RefLoader.lastFetch(of: repository)
    }

    /// Gathers the worktrees' change counters, which are slow and nothing waits for, into the current snapshot.
    func loadWorktreeStatuses() async {
        guard hasSnapshot else { return }
        let listed = snapshot.worktrees.map(\.worktree)
        let infos = await WorktreeLoader.statuses(of: listed)
        guard !Task.isCancelled else { return }
        // A read that happened meanwhile brought its own list; these counters belong to the old one.
        let current = snapshot
        guard current.worktrees.map(\.worktree) == listed else { return }
        apply(current.with(worktrees: infos), status: status)
    }

    /// Starts gathering the counters for the current snapshot; a newer gathering replaces a running one, so older counters never land after newer ones.
    func gatherWorktreeStatuses() {
        worktreeStatusTask?.cancel()
        worktreeStatusTask = Task { [weak self] in await self?.loadWorktreeStatuses() }
    }
}
