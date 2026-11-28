import Foundation

extension Worktree: GitScope {}

extension Worktree {
    /// The full SHA of the commit `revision` names here, `HEAD` being this worktree's, or nil when it names none.
    public func resolveCommit(_ revision: Revision) async -> ObjectName? { await resolvedCommit(revision) }
    /// The best common ancestor of two commits, `HEAD` being this worktree's.
    public func mergeBase(_ first: Revision, _ second: Revision) async -> ObjectName? { await mergeBaseOf(first, second) }
    /// The number of commits in `base..tip`, `HEAD` being this worktree's.
    public func commitCount(from base: Revision, to tip: Revision) async throws -> Int { try await countCommits(from: base, to: tip) }
}
