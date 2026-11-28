import Foundation

/// One branch that checking out a commit can land on, decided from the refs alone.
public struct BranchCheckout: Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        /// Switch to the existing local branch.
        case local
        /// The local branch follows `from` and is behind it only; check it out and fast-forward it there.
        case fastForward(from: Ref)
        /// The local branch and `from`, the remote branch it follows, both have commits of their own; `localCommits` are those only the local branch has.
        /// It is checked out and then brought up to `from` the way a pull joins them; it is never reset there.
        case diverged(from: Ref, localCommits: Int)
        /// The local branch follows `from` and has `localCommits` on top of it; `from` has nothing new. It is checked out, and the commits can be kept or dropped by resetting to `from`.
        case ahead(from: Ref, localCommits: Int)
        /// No local branch follows the remote one yet; create one that tracks it.
        case createTracking(remote: RemoteName)
    }

    /// The local branch that ends up checked out.
    public let branch: Ref
    public let kind: Kind

    public init(branch: Ref, kind: Kind) {
        self.branch = branch
        self.kind = kind
    }

    public var target: CheckoutTarget {
        switch kind {
        case .local, .diverged, .ahead: .localBranch(branch)
        case .fastForward(let upstream): .fastForward(branch: branch, to: upstream)
        case .createTracking(let remote): .remoteBranch(remote: remote, branch: branch)
        }
    }

    /// The branches a history row at `commit` offers, each local branch once: the branches at the commit first, then for each remote-tracking branch at it the branch that tracks it (or has its name), or a new tracking branch.
    /// `refs` lists all refs of the repository, so that counterparts elsewhere in the history are found; `checkedOut` is the branch of the shown worktree, which offers nothing to switch to.
    public static func choices(at commit: ObjectName, refs: RefListing, checkedOut: Ref?) -> [BranchCheckout] {
        var choices: [BranchCheckout] = []
        func add(_ choice: BranchCheckout?) {
            guard let choice, !choices.contains(where: { $0.branch == choice.branch }) else { return }
            choices.append(choice)
        }
        for branch in refs.branches where branch.commit == commit && branch.ref != checkedOut {
            add(BranchCheckout(branch: branch.ref, kind: .local))
        }
        let remotes = refs.remoteTrackingBranches.filter { $0.commit == commit && !$0.name.hasSuffix("/HEAD") }
        // With the same branch on several remotes, a new tracking branch follows origin.
        let origin = RemoteName("origin")
        let ordered = remotes.filter { $0.remote == origin } + remotes.filter { $0.remote != origin }
        for remote in ordered {
            let name = remote.branchOnRemote
            if let local = refs.branches.first(where: { $0.upstream == remote.ref }) ?? refs.branch(name) {
                add(counterpartChoice(local, of: remote, isCheckedOut: local.ref == checkedOut))
            } else {
                add(BranchCheckout(branch: name, kind: .createTracking(remote: remote.remote)))
            }
        }
        return choices
    }

    /// How `local` is checked out from the row of `remote`. The checked-out branch gets only a fast-forward, an update or the choice to drop its own commits; there is nothing to switch to.
    /// The relation is known only when `local` tracks `remote`; a branch that merely shares the name is checked out as it is.
    private static func counterpartChoice(_ local: Branch, of remote: RemoteTrackingBranch, isCheckedOut: Bool) -> BranchCheckout? {
        let plain = isCheckedOut ? nil : BranchCheckout(branch: local.ref, kind: .local)
        guard local.commit != remote.commit, local.upstream == remote.ref, let ahead = local.ahead, let behind = local.behind else { return plain }
        if behind == 0 { return ahead > 0 ? BranchCheckout(branch: local.ref, kind: .ahead(from: remote.ref, localCommits: ahead)) : plain }
        if ahead == 0 { return BranchCheckout(branch: local.ref, kind: .fastForward(from: remote.ref)) }
        return BranchCheckout(branch: local.ref, kind: .diverged(from: remote.ref, localCommits: ahead))
    }
}
