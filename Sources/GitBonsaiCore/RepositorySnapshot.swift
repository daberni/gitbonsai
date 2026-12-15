import System
import Foundation
import GitEngine

/// One read of what all worktrees of a repository share: its refs, its stashes and the list of its worktrees.
/// Every read builds a new snapshot that replaces the last one as a whole, so refs and worktrees never come from different reads. The lookups every history row asks for while it draws are derived once per snapshot.
package struct RepositorySnapshot: Equatable, Sendable {
    package let remotes: [Remote]
    /// The mode `git pull` without flags uses, from `pull.rebase` and `pull.ff`.
    package let defaultPullMode: PullMode
    package let refs: RefListing
    package let stashes: [StashEntry]
    /// Every listed worktree with its counters, in git's order.
    package let worktrees: [WorktreeInfo]

    /// The refs by the commit they point to, excluding remote HEAD aliases.
    package let refsByCommit: [ObjectName: [Ref]]
    /// The first stash on each commit.
    package let stashesByCommit: [ObjectName: StashEntry]
    /// The worktree each branch is checked out in.
    package let worktreesByBranch: [Ref: Worktree]
    /// The worktrees whose HEAD is detached at each commit; a worktree whose folder is gone is left out.
    package let detachedWorktrees: [ObjectName: [Worktree]]

    /// What a tab knows before its first read: an empty repository.
    static let empty = RepositorySnapshot(refs: RefListing(), stashes: [], worktrees: [])

    init(refs: RefListing, stashes: [StashEntry], worktrees: [WorktreeInfo], remotes: [Remote] = [], defaultPullMode: PullMode = .fastForwardOnly) {
        self.remotes = remotes
        self.defaultPullMode = defaultPullMode
        self.refs = refs
        self.stashes = stashes
        self.worktrees = worktrees
        refsByCommit = refs.commits.reduce(into: [:]) { $0[$1.commit, default: []].append($1.ref) }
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

    /// A local branch checked out nowhere can get a worktree of its own.
    package func canCreateWorktree(for branch: Ref, currentBranch: Ref?) -> Bool {
        branch.kind == .branch && branch != currentBranch && worktreesByBranch[branch] == nil
    }

    /// Whether the branch has an existing upstream ref or a same-named remote-tracking ref.
    package func hasRemoteCounterpart(of branch: Ref) -> Bool {
        let upstream = refs.branch(branch)?.upstream?.trackingBranch
        return refs.remoteTrackingBranches.contains { candidate in
            candidate.ref == upstream || candidate.ref == .remoteBranch(branch.shortName, on: candidate.remote)
        }
    }

    /// Whether a remote-tracking branch sits on the same commit as its local counterpart.
    package func hasLocalCounterpart(of remote: RemoteTrackingBranch) -> Bool {
        refsByCommit[remote.commit]?.contains(remote.branchOnRemote) ?? false
    }

    /// A ref that names this commit for display.
    package func preferredRef(at commit: ObjectName) -> Ref? {
        let candidates = refsByCommit[commit] ?? []
        if let branch = candidates.filter({ $0.kind == .branch }).min() { return branch }
        return candidates.filter { $0.kind == .remoteTrackingBranch }.min() ?? candidates.filter { $0.kind == .tag }.min()
    }

    /// The same read with the worktrees' counters gathered later, by path; a worktree listed since keeps its counters.
    func with(worktreeStatuses statuses: [FilePath: RepositoryStatus?]) -> RepositorySnapshot {
        let worktrees = worktrees.map { info in
            guard let status = statuses[info.worktree.path] else { return info }
            var info = info
            info.status = status
            return info
        }
        return RepositorySnapshot(refs: refs, stashes: stashes, worktrees: worktrees, remotes: remotes, defaultPullMode: defaultPullMode)
    }

    /// The listed worktree at `path`; a folder reached through a symlink counts as the folder git lists.
    package func worktree(at path: FilePath) -> WorktreeInfo? {
        if let listed = worktrees.first(where: { $0.worktree.path == path }) { return listed }
        let resolved = RealPath.of(path)
        return worktrees.first { RealPath.of($0.worktree.path) == resolved }
    }

    /// The worktrees' detached HEADs the history starts from besides refs, HEAD and stashes.
    var detachedHeads: [ObjectName] { LogOptions.detachedHeads(of: worktrees.map(\.worktree)) }

    /// The derived members follow from the read, so only what was read counts.
    package static func == (lhs: RepositorySnapshot, rhs: RepositorySnapshot) -> Bool {
        // Remote equality identifies a remote by name. A changed fetch URL also invalidates this snapshot.
        lhs.refs == rhs.refs && lhs.stashes == rhs.stashes && lhs.worktrees == rhs.worktrees && lhs.defaultPullMode == rhs.defaultPullMode && lhs.remotes.elementsEqual(rhs.remotes) { $0 == $1 && $0.url == $1.url }
    }
}
