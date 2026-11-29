import Foundation
import GitEngine

/// Reading what the tab shows besides the history into one snapshot: refs, stashes, status and the worktrees with their counters.
extension RepositoryViewModel {
    /// What one read of the repository found; `refsError` is set when the refs could not be read and the snapshot kept the last ones.
    struct SnapshotRead: Sendable {
        let snapshot: RepositorySnapshot
        let status: RepositoryStatus?
        let refsError: String?
    }

    /// Reads refs, stashes, the worktree list and the status of `worktree` side by side into a new snapshot. A part that could not be read keeps its value from `known`, so a failed status never drops the working directory row; the worktrees keep their counters until fresh ones arrive.
    nonisolated static func readSnapshot(of worktree: Worktree, keeping known: RepositorySnapshot?, status knownStatus: RepositoryStatus?) async -> SnapshotRead {
        let repository = worktree.repository
        async let statusRead = try? worktree.status()
        async let stashesRead = RefLoader.stashes(of: repository)
        async let refsRead = Result { try await repository.refListing() }
        async let worktreesRead = WorktreeLoader.list(of: repository, keeping: known?.worktrees ?? [])
        let (status, stashes, refs, worktrees) = await (statusRead, stashesRead, refsRead, worktreesRead)
        let refsError: String? = if case .failure(let error) = refs { String(describing: error) } else { nil }
        let snapshot = RepositorySnapshot(refs: (try? refs.get()) ?? known?.refs ?? RefListing(), stashes: stashes ?? known?.stashes ?? [], worktrees: worktrees ?? known?.worktrees ?? [])
        return SnapshotRead(snapshot: snapshot, status: status ?? knownStatus, refsError: refsError)
    }

    func showRefsFailure(_ message: String) {
        setSummary(String(localized: "history.status.refsFailed", defaultValue: "Reading refs failed: \(message)", bundle: .module))
    }

    func loadLastFetch() async {
        lastFetch = RefLoader.lastFetch(of: repository)
    }

    /// Gathers the worktrees' change counters, which are slow and nothing waits for, into the current snapshot.
    func loadWorktreeStatuses() async {
        guard let read = snapshot else { return }
        let listed = read.worktrees.map(\.worktree)
        let infos = await WorktreeLoader.statuses(of: listed)
        guard !Task.isCancelled else { return }
        // A read that happened meanwhile brought its own list; these counters belong to the old one.
        guard let current = snapshot, current.worktrees.map(\.worktree) == listed else { return }
        apply(current.with(worktrees: infos), status: status)
    }

    /// Starts gathering the counters for the current snapshot; a newer gathering replaces a running one, so older counters never land after newer ones.
    func gatherWorktreeStatuses() {
        worktreeStatusTask?.cancel()
        worktreeStatusTask = Task { [weak self] in await self?.loadWorktreeStatuses() }
    }
}
