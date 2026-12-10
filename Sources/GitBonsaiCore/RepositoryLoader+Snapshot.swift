import Foundation
import GitEngine

/// The parts of a read that follow the snapshot: the time of the last fetch and the worktrees' counters.
extension RepositoryLoader {
    func loadLastFetch() async {
        lastFetch = RefLoader.lastFetch(of: repository)
        seedRemoteFetchTimes()
    }

    /// The remotes FETCH_HEAD names were fetched at its time; the snapshot has to know the remotes' URLs for that.
    func seedRemoteFetchTimes() {
        guard let lastFetch, !snapshot.remotes.isEmpty else { return }
        let fetched = RefLoader.remotesInFetchHead(of: repository, among: snapshot.remotes)
        state.remoteFetch.seed(Dictionary(uniqueKeysWithValues: fetched.map { ($0, lastFetch) }))
    }

    /// Gathers the worktrees' change counters, which are slow and nothing waits for, into the current snapshot.
    func loadWorktreeStatuses() async {
        guard state.hasSnapshot else { return }
        let listed = snapshot.worktrees.map(\.worktree)
        let infos = await WorktreeLoader.statuses(of: listed)
        guard !Task.isCancelled else { return }
        // A read that happened meanwhile brought its own list; these counters belong to the old one.
        let current = snapshot
        guard current.worktrees.map(\.worktree) == listed else { return }
        apply(current.with(worktrees: infos), status: status, operationProgress: operationProgress)
    }

    /// Starts gathering the counters for the current snapshot; a newer gathering replaces a running one, so older counters never land after newer ones.
    func gatherWorktreeStatuses() {
        guard !Task.isCancelled else { return }
        worktreeStatusTask?.cancel()
        worktreeStatusTask = Task { [weak self] in await self?.loadWorktreeStatuses() }
    }
}
