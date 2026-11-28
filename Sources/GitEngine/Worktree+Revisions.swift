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
