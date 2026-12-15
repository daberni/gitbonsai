import System
import Foundation
import GitEngine

package struct WorktreeInfo: Sendable, Hashable, Identifiable {
    package var id: FilePath { worktree.path }
    package let worktree: Worktree
    /// Nil when the worktree folder is missing or its status could not be read.
    package internal(set) var status: RepositoryStatus?
    /// Its checked-out branch from the ref listing, with upstream and counts; set where the listing is at hand.
    package var branch: Branch? = nil
}

/// Reads the repository's worktrees and, separately, their working directory statuses.
enum WorktreeLoader {
    /// The list alone is cheap. Counters that are already known are kept until the fresh ones arrive.
    static func list(of repository: Repository, keeping known: [WorktreeInfo]) async -> [WorktreeInfo]? {
        guard let list = try? await repository.worktrees() else { return nil }
        let knownStatuses = Dictionary(known.map { ($0.worktree.path, $0.status) }, uniquingKeysWith: { first, _ in first })
        return list.map { WorktreeInfo(worktree: $0, status: knownStatuses[$0.path] ?? nil) }
    }

    /// Reads the statuses of `worktrees` in parallel, by path; a bare or prunable worktree, or one whose status fails, has none.
    static func statuses(of worktrees: [Worktree]) async -> [FilePath: RepositoryStatus?] {
        await withTaskGroup { group in
            for worktree in worktrees {
                group.addTask { (worktree.path, worktree.isBare || worktree.isPrunable ? nil : try? await worktree.status()) }
            }
            return await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
        }
    }
}
