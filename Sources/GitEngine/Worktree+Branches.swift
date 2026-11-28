import Foundation

extension Worktree {
    /// Creates local branch `branch` at `revision`, and switches to it with `checkout`. Fails when the branch exists.
    public func createBranch(_ branch: RefName, at revision: Revision, checkout: Bool) async throws {
        _ = try await runner.runWrite(checkout ? ["switch", "-c", branch.shortName, revision.rawValue] : ["branch", branch.shortName, revision.rawValue])
    }

    /// Moves the current branch to `commit`. `hard` discards uncommitted changes to tracked files.
    public func resetCurrentBranch(to commit: ObjectName, mode: ResetMode) async throws {
        _ = try await runner.runWrite(["reset", "--\(mode.rawValue)", commit.rawValue])
    }

    /// Replays the current branch's own commits onto `commit`; commits that become empty are dropped. A conflict stops git mid-rebase and is thrown; the rebase stays in progress.
    /// Local changes always come along (`--autostash`), as with `rebase(onto:from:branch:)`.
    @discardableResult
    public func rebaseCurrentBranch(onto commit: ObjectName) async throws -> OperationReport {
        let result = try await runner.runWrite(["rebase", "--empty=drop", "--autostash", commit.rawValue])
        return OperationReport(output: result.stderr + result.stdoutString)
    }

    /// How many of the commits that a reset to or a rebase onto `commit` rewrites or drops are already in the current branch's upstream.
    /// Those are `commit..HEAD` reachable from `@{upstream}`; without an upstream nothing is published.
    public func publishedCommitCount(rewrittenBy commit: ObjectName) async -> Int {
        guard let base = try? await runner.run(["merge-base", "HEAD", "@{upstream}"]) else { return 0 }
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
