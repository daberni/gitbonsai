import Foundation
import GitEngine

/// One branch that checking out a commit can land on, decided from the refs alone.
struct BranchCheckout: Sendable, Hashable {
    enum Kind: Sendable, Hashable {
        /// Switch to the existing local branch.
        case local
        /// The local branch follows `from` and is behind it only; it is fast-forwarded there, as a ref before the checkout when it is not checked out.
        case fastForward(from: Ref)
        /// The local branch and `from`, the remote branch it follows, both have commits of their own; `localCommits` are those only the local branch has.
        /// It is checked out and then brought up to `from` the way a pull joins them; it is never reset there.
        case diverged(from: Ref, localCommits: Int)
        /// The local branch follows `from` and has `localCommits` on top of it; `from` has nothing new. It is checked out, and the commits can be kept or dropped by resetting to `from`.
        case ahead(from: Ref, localCommits: Int)
        /// The local branch of the same name follows another remote branch or none, and points elsewhere. It is checked out and then brought to `from` the way Pull would: fast-forwarded when it can be, otherwise the user chooses between joining, resetting and keeping it.
        case otherRemote(from: Ref)
        /// No local branch follows the remote one yet; create one that tracks it.
        case createTracking(remote: Remote)
    }

    /// The local branch that ends up checked out.
    let branch: Ref
    let kind: Kind

    var target: CheckoutTarget {
        switch kind {
        case .local, .diverged, .ahead, .fastForward, .otherRemote: .localBranch(branch)
        case .createTracking(let remote): .remoteBranch(remote: remote, branch: branch)
        }
    }

    /// The branches a history row at `commit` offers, each local branch once: the branches at the commit first, then for each remote-tracking branch at it the branch that tracks it (or has its name), or a new tracking branch.
    /// `refs` lists all refs of the repository, so that counterparts elsewhere in the history are found; `checkedOut` is the branch of the shown worktree, which offers nothing to switch to.
    static func choices(at commit: ObjectName, refs: RefListing, checkedOut: Ref?, named name: String? = nil) -> [BranchCheckout] {
        var choices: [BranchCheckout] = []
        func add(_ choice: BranchCheckout?) {
            guard let choice, !choices.contains(where: { $0.branch == choice.branch }) else { return }
            choices.append(choice)
        }
        if let name {
            if let local = refs.branch(.localBranch(name)), local.commit == commit {
                return local.ref == checkedOut ? [] : [BranchCheckout(branch: local.ref, kind: .local)]
            }
        } else {
            for branch in refs.branches where branch.commit == commit && branch.ref != checkedOut {
                add(BranchCheckout(branch: branch.ref, kind: .local))
            }
        }
        let remotes = refs.remoteTrackingBranches.filter { $0.commit == commit }
        // With the same branch on several remotes, a new tracking branch follows origin.
        let origin = Remote("origin")
        let ordered = remotes.filter { $0.remote == origin } + remotes.filter { $0.remote != origin }
        for remote in ordered where name == nil || name == remote.branchOnRemote.shortName {
            add(choice(for: remote, refs: refs, checkedOut: checkedOut))
        }
        return choices
    }

    static func choice(for remote: RemoteTrackingBranch, refs: RefListing, checkedOut: Ref?) -> BranchCheckout? {
        let name = remote.branchOnRemote
        guard let local = refs.branches.first(where: { $0.upstream?.trackingBranch == remote.ref }) ?? refs.branch(name) else {
            return BranchCheckout(branch: name, kind: .createTracking(remote: remote.remote))
        }
        return counterpartChoice(local, of: remote, isCheckedOut: local.ref == checkedOut)
    }

    /// How `local` is checked out from the row of `remote`. The checked-out branch gets only a fast-forward, an update or the choice to drop its own commits; there is nothing to switch to.
    /// The counts are known only when `local` tracks `remote`; a branch that merely shares the name is still taken to `remote`, since that is where the double click points.
    private static func counterpartChoice(_ local: Branch, of remote: RemoteTrackingBranch, isCheckedOut: Bool) -> BranchCheckout? {
        let plain = isCheckedOut ? nil : BranchCheckout(branch: local.ref, kind: .local)
        guard local.commit != remote.commit else { return plain }
        guard local.upstream?.trackingBranch == remote.ref else { return BranchCheckout(branch: local.ref, kind: .otherRemote(from: remote.ref)) }
        guard let ahead = local.ahead, let behind = local.behind else { return plain }
        if behind == 0 { return ahead > 0 ? BranchCheckout(branch: local.ref, kind: .ahead(from: remote.ref, localCommits: ahead)) : plain }
        if ahead == 0 { return BranchCheckout(branch: local.ref, kind: .fastForward(from: remote.ref)) }
        return BranchCheckout(branch: local.ref, kind: .diverged(from: remote.ref, localCommits: ahead))
    }
}
