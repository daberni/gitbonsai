import System
import Foundation
import GitEngine

/// One read of what all worktrees of a repository share: its refs, its stashes and the list of its worktrees.
/// Every read builds a new snapshot and the view model swaps it as a whole, so refs and worktrees never come from different reads. The lookups every history row asks for while it draws are derived once per snapshot.
struct RepositorySnapshot: Equatable, Sendable {
    let refs: RefListing
    let stashes: [StashEntry]
    /// Every listed worktree with its counters, in git's order.
    let worktrees: [WorktreeInfo]

    /// The refs by the commit they point to.
    let refsByCommit: [ObjectName: [Ref]]
    /// The first stash on each commit.
    let stashesByCommit: [ObjectName: StashEntry]
    /// The worktree each branch is checked out in.
    let worktreesByBranch: [Ref: Worktree]
    /// The worktrees whose HEAD is detached at each commit; a worktree whose folder is gone is left out.
    let detachedWorktrees: [ObjectName: [Worktree]]

    /// What a tab knows before its first read: an empty repository.
    static let empty = RepositorySnapshot(refs: RefListing(), stashes: [], worktrees: [])

    init(refs: RefListing, stashes: [StashEntry], worktrees: [WorktreeInfo]) {
        self.refs = refs
        self.stashes = stashes
        self.worktrees = worktrees
        refsByCommit = refs.refsByCommit
        stashesByCommit = RefLoader.byCommit(stashes)
        var byBranch: [Ref: Worktree] = [:]
        var detached: [ObjectName: [Worktree]] = [:]
        for info in worktrees {
            switch info.worktree.head {
            case .branch(let branch, _)?: byBranch[branch] = info.worktree
            case .detached(let commit)? where !info.worktree.isPrunable: detached[commit, default: []].append(info.worktree)
            default: break
            }
        }
        worktreesByBranch = byBranch
        detachedWorktrees = detached
    }

    /// The same read with the worktrees' counters gathered later.
    func with(worktrees: [WorktreeInfo]) -> RepositorySnapshot {
        RepositorySnapshot(refs: refs, stashes: stashes, worktrees: worktrees)
    }

    /// The listed worktree at `path`; a folder reached through a symlink counts as the folder git lists.
    func worktree(at path: FilePath) -> WorktreeInfo? {
        if let listed = worktrees.first(where: { $0.worktree.path == path }) { return listed }
        let resolved = RealPath.of(path)
        return worktrees.first { RealPath.of($0.worktree.path) == resolved }
    }

    /// The worktrees' detached HEADs the history starts from besides refs, HEAD and stashes.
    var detachedHeads: [ObjectName] { LogOptions.detachedHeads(of: worktrees.map(\.worktree)) }

    /// The derived members follow from the read, so only what was read counts.
    static func == (lhs: RepositorySnapshot, rhs: RepositorySnapshot) -> Bool {
        lhs.refs == rhs.refs && lhs.stashes == rhs.stashes && lhs.worktrees == rhs.worktrees
    }
}
