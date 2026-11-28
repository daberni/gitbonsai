import Foundation

extension Worktree: GitScope {}

extension Worktree {
    /// The object name of the commit `revision` names here, `HEAD` being this worktree's; throws git's error when it names none.
    public func commit(of revision: Revision) async throws -> ObjectName { try await peeledCommit(revision) }
    /// The best common ancestor of two commits, `HEAD` being this worktree's.
    public func mergeBase(_ first: Revision, _ second: Revision) async -> ObjectName? { await mergeBaseOf(first, second) }
    /// The number of commits in `base..tip`, `HEAD` being this worktree's.
    public func commitCount(from base: Revision, to tip: Revision) async throws -> Int { try await countCommits(from: base, to: tip) }
}

extension Worktree {
    /// The commit `revision` names, `HEAD` being this worktree's, or nil when it names none.
    public func commitSummary(_ revision: Revision) async -> CommitSummary? { await summary(of: revision) }
}

extension Worktree {
    /// What this worktree has checked out now, read afresh: the branch `HEAD` names (with its commit, nil while it has none) or the detached commit; nil when git cannot tell.
    public func currentHead() async -> Head? {
        let commit = try? await self.commit(of: .head)
        if let name = (try? await runner.run(["symbolic-ref", "-q", "HEAD"]))?.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines), let branch = Ref(name) {
            return .branch(branch, at: commit)
        }
        return commit.map { .detached($0) }
    }
}
