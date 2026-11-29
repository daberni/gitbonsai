import Foundation
import GitEngine

/// Reading what the sidebar lists besides the history: refs, stashes, the last fetch and the worktrees with their counters.
extension GraphViewModel {
    func loadRefs() async {
        do {
            (refs, refsByCommit) = try await RefLoader.refs(of: repository)
            onChange?(.refsRead)
        } catch {
            setSummary(String(localized: "history.status.refsFailed", defaultValue: "Reading refs failed: \(String(describing: error))", bundle: .module))
        }
    }

    func loadStashes() async {
        guard let loaded = await RefLoader.stashes(of: repository) else { return }
        (stashes, stashesByCommit) = loaded
    }

    func loadLastFetch() async {
        lastFetch = RefLoader.lastFetch(of: repository)
    }

    /// Refs, the worktree list and the worktrees' counters side by side, without waiting for the log.
    func loadSidebarContent() async {
        async let refsTask: Void = loadRefs()
        async let worktreesTask: Void = loadWorktrees()
        _ = await (refsTask, worktreesTask)
        if Task.isCancelled { return }
        hasSidebarContent = true
        onChange?(.sidebarReady)
    }

    func loadWorktrees() async {
        await loadWorktreeList()
        worktreeStatusTask?.cancel()
        await loadWorktreeStatuses()
    }

    func loadWorktreeList() async {
        guard let list = await WorktreeLoader.list(of: repository, keeping: worktrees) else { return }
        worktrees = list
        onChange?(.worktreesRead)
    }

    func loadWorktreeStatuses() async {
        let infos = await WorktreeLoader.statuses(of: worktrees.map(\.worktree))
        guard !Task.isCancelled else { return }
        // A switch that happened meanwhile brought its own list; these counters belong to the old one.
        guard infos.map(\.worktree) == worktrees.map(\.worktree) else { return }
        worktrees = infos
        onChange?(.worktreesRead)
    }
}
