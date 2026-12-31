import Foundation

extension Worktree {
    /// How many of the commits that a reset to or a rebase onto `commit` rewrites or drops are already in the current branch's upstream.
    /// Those are `commit..HEAD` reachable from `@{upstream}`; without an upstream nothing is published.
    /// While a planned rebase waits, HEAD is detached: `planned` names the branch and the tip it started from instead.
    public func publishedCommitCount(rewrittenBy commit: ObjectName, planned: PlannedRebase? = nil) async -> Int {
        let head = planned?.originalHead.rawValue ?? "HEAD"
        let upstream = planned.map { $0.branch.map { "\($0.shortName)@{upstream}" } ?? "" } ?? "@{upstream}"
        guard !upstream.isEmpty, let mergeBase = await mergeBaseOf(Revision(head), Revision(upstream)) else { return 0 }
        guard let count = try? await runner.run(["rev-list", "--count", mergeBase.rawValue, "^\(commit)"]) else { return 0 }
        return (try? Self.count(in: count)) ?? 0
    }

    /// Merges `ref` into the current branch, fast-forwarding when possible.
    public func merge(_ revision: Revision) async throws {
        _ = try await runIntegration(["merge", "--no-edit", revision.rawValue])
    }

    /// Runs a pull, merge or rebase that may stop on conflicts.
    /// git reports a conflict on stdout, which the thrown error does not carry; a stopped merge is therefore thrown with the conflicted paths so that `stoppedOnConflict` holds.
    func runIntegration(_ arguments: [String], environment: [String: String] = [:]) async throws -> GitCommandResult {
        do {
            return try await runner.runWrite(arguments, environment: environment)
        } catch let error as GitError {
            throw await mergeConflictError(from: error) ?? error
        }
    }
}
