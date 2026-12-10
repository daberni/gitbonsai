import GitEngine

/// How many published commits a history edit rewrites and the upstream that contains them.
package struct PublishedRewrite: Equatable {
    package let count: Int
    package let upstream: String?

    package init?(_ count: Int, upstream: String?) {
        guard count > 0 else { return nil }
        self.count = count
        self.upstream = upstream
    }
}

extension RepositoryState {
    /// The published commits that a reset to or a rebase onto `commit` rewrites in the shown worktree; nil when there are none.
    func publishedRewrite(by commit: ObjectName) async -> PublishedRewrite? {
        PublishedRewrite(await worktree.publishedCommitCount(rewrittenBy: commit), upstream: currentUpstream?.shortName)
    }
}
