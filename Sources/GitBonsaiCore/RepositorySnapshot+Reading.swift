import Foundation
import GitEngine

/// Reading what a tab shows besides the history into one snapshot: refs, stashes, status and the worktrees with their counters.
extension RepositorySnapshot {
    /// What one read of the repository found; `refsError` is set when the refs could not be read and the snapshot kept the last ones.
    struct Read: Sendable {
        let snapshot: RepositorySnapshot
        let status: RepositoryStatus?
        let refsError: Error?
    }

    /// Reads refs, stashes, the worktree list and the status of `worktree` side by side into a new snapshot. A part that could not be read keeps its value from `known`, so a failed status never drops the working directory row; the worktrees keep their counters until fresh ones arrive.
    static func read(of worktree: Worktree, keeping known: RepositorySnapshot, status knownStatus: RepositoryStatus?) async -> Read {
        let repository = worktree.repository
        async let remoteRead = try? repository.remotes()
        async let pullMode = repository.defaultPullMode()
        async let statusRead = try? worktree.status()
        async let stashesRead = RefLoader.stashes(of: repository)
        async let refsRead = Result { try await repository.refListing() }
        async let worktreesRead = WorktreeLoader.list(of: repository, keeping: known.worktrees)
        let (status, stashes, refs, worktrees) = await (statusRead, stashesRead, refsRead, worktreesRead)
        let refsError: Error? = if case .failure(let error) = refs { error } else { nil }
        let snapshot = await RepositorySnapshot(refs: (try? refs.get()) ?? known.refs, stashes: stashes ?? known.stashes, worktrees: worktrees ?? known.worktrees, remotes: remoteRead ?? known.remotes, defaultPullMode: pullMode)
        return Read(snapshot: snapshot, status: status ?? knownStatus, refsError: refsError)
    }

    /// What the first load reads off the main actor before the log starts: what it starts from. The status and the refs are read beside the log, without holding it up.
    struct Prelude: Sendable {
        /// HEAD's commit, nil on a branch without commits; its line takes the leftmost lane.
        let head: ObjectName?
        let stashes: [StashEntry]?
        let worktrees: [Worktree]
        var worktreeHeads: [ObjectName] { LogOptions.detachedHeads(of: worktrees) }
        var stashesByCommit: [ObjectName: StashEntry] { RefLoader.byCommit(stashes ?? []) }

        static func read(_ worktree: Worktree) async -> Prelude {
            async let head = try? worktree.commit(of: .head)
            async let stashes = RefLoader.stashes(of: worktree.repository)
            async let worktrees = try? worktree.repository.worktrees()
            return await Prelude(head: head, stashes: stashes, worktrees: worktrees ?? [])
        }

        /// The first snapshot: the prelude with the refs, the worktrees without their counters.
        func snapshot(refs: RefListing, remotes: [Remote], defaultPullMode: PullMode) -> RepositorySnapshot {
            RepositorySnapshot(refs: refs, stashes: stashes ?? [], worktrees: worktrees.map { WorktreeInfo(worktree: $0, status: nil) }, remotes: remotes, defaultPullMode: defaultPullMode)
        }
    }
}
