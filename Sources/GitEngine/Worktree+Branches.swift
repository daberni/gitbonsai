import Foundation

extension Worktree {
    /// How many of the commits that a reset to or a rebase onto `commit` rewrites or drops are already in the current branch's upstream.
    /// Those are `commit..HEAD` reachable from `@{upstream}`; without an upstream nothing is published.
    /// While a planned rebase waits, HEAD is detached: `planned` names the branch and the tip it started from instead.
    public func publishedCommitCount(rewrittenBy commit: ObjectName, planned: PlannedRebase? = nil) async -> Int {
        let head = planned?.originalHead.rawValue ?? "HEAD"
        let upstream = planned.map { $0.branch.map { "\($0.shortName)@{upstream}" } ?? "" } ?? "@{upstream}"
        guard !upstream.isEmpty, let base = try? await runner.run(["merge-base", head, upstream]) else { return 0 }
        let mergeBase = base.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let count = try? await runner.run(["rev-list", "--count", mergeBase, "^\(commit)"]) else { return 0 }
        return Int(count.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    /// Merges `ref` into the current branch, fast-forwarding when possible.
    /// git reports a conflict on stdout, which the thrown error does not carry; a stopped merge is therefore thrown with the conflicted paths so that `stoppedOnConflict` holds.
    public func merge(_ revision: Revision) async throws {
        do {
            _ = try await runner.runWrite(["merge", "--no-edit", revision.rawValue])
        } catch let error as GitError {
            throw await mergeConflictError(from: error) ?? error
        }
    }
}
