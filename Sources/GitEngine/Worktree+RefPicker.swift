import Foundation

extension Worktree {
    /// The commit `revision` names, `HEAD` being this worktree's, or nil when it names none.
    public func commitSummary(_ revision: Revision) async -> CommitSummary? { await summary(of: revision) }
}
