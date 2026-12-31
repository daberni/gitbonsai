import GitEngine

/// What an in-place refresh does with the commits already loaded once a write moved refs, HEAD or stashes.
///
/// The history is everything reachable from its tips: branches, remote branches, tags, HEAD, the stash commits and other worktrees' detached HEADs, as `git log` is asked for it.
public enum HistoryRefresh: Equatable, Sendable {
    /// A tip is a commit that was never loaded, such as a new commit: only the log can supply it.
    case reload
    /// Every tip is loaded. The listed commits are reached by no tip anymore and leave the history.
    case keep(dropping: Set<ObjectName>)

    /// The commits the history starts from: the refs `git log --branches --remotes --tags` names, HEAD, the stash commits and other worktrees' detached HEADs.
    public static func tips(refs: RefListing, head: ObjectName?, stashCommits: some Sequence<ObjectName>, worktreeHeads: some Sequence<ObjectName>) -> Set<ObjectName> {
        var tips = Set(stashCommits)
        tips.formUnion(worktreeHeads)
        if let head { tips.insert(head) }
        tips.formUnion(refs.commits.map(\.commit))
        return tips
    }

    /// Where each of `ids` goes in git's `order`, as a permutation: the commit that comes `n`-th is `ids[result[n]]`. IDs git does not list keep their relative order at the end.
    /// Git's topological order depends on the whole set of commits, so commits that leave the history can move the ones that stay; the loaded order is then put in line with a fresh `rev-list`.
    public static func positions(of ids: [ObjectName], as order: [ObjectName]) -> [Int] {
        var rank: [ObjectName: Int] = [:]
        rank.reserveCapacity(order.count)
        for (index, id) in order.enumerated() where rank[id] == nil { rank[id] = index }
        return ids.indices.sorted { (rank[ids[$0]] ?? Int.max, $0) < (rank[ids[$1]] ?? Int.max, $1) }
    }

    /// Walks parents over the loaded commits only, so nothing is read from git. Linear in the history size.
    public static func plan(loaded commits: [Commit], tips: Set<ObjectName>) -> HistoryRefresh {
        var parentsByID: [ObjectName: [ObjectName]] = [:]
        parentsByID.reserveCapacity(commits.count)
        for commit in commits { parentsByID[commit.id] = commit.parents }
        guard tips.allSatisfy({ parentsByID[$0] != nil }) else { return .reload }
        return .keep(dropping: Set(parentsByID.keys).subtracting(reachable(from: tips, parents: parentsByID)))
    }

    /// `tips` and everything they reach over the listed parents.
    public static func reachable(from tips: Set<ObjectName>, parents: [ObjectName: [ObjectName]]) -> Set<ObjectName> {
        var reached = tips
        var stack = Array(tips)
        while let id = stack.popLast() {
            for parent in parents[id] ?? [] where reached.insert(parent).inserted { stack.append(parent) }
        }
        return reached
    }
}
