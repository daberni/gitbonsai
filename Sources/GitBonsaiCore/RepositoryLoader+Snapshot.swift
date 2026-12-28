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
    private func loadWorktreeStatuses() async {
        guard state.hasSnapshot else { return }
        // The tab's own worktree has its status in the state already; a second read would cost as much again on a large working tree.
        var statuses = await WorktreeLoader.statuses(of: snapshot.worktrees.map(\.worktree).filter { $0.path != worktree.path })
        guard !Task.isCancelled else { return }
        statuses[worktree.path] = .some(status)
        apply(snapshot.with(worktreeStatuses: statuses), status: status, operationProgress: operationProgress)
    }

    /// Starts gathering the counters for the current snapshot; a newer gathering replaces a running one, so older counters never land after newer ones.
    func gatherWorktreeStatuses() {
        guard !Task.isCancelled else { return }
        worktreeStatusTask?.cancel()
        worktreeStatusTask = Task { [weak self] in await self?.loadWorktreeStatuses() }
    }
}
