import Foundation

/// How far `git reset` takes the current branch back: only the branch, also the index, or also the working tree.
public enum ResetMode: String, Sendable, CaseIterable {
    case soft
    case mixed
    case hard
}

extension Repository {
    /// Creates local branch `branch` at `revision`, and switches to it with `checkout`. Fails when the branch exists.
    public func createBranch(_ branch: RefName, at revision: Revision, checkout: Bool) async throws {
        _ = try await runner.runWrite(checkout ? ["switch", "-c", branch.shortName, revision.rawValue] : ["branch", branch.shortName, revision.rawValue])
    }

    /// Moves the current branch to `commit`. `hard` discards uncommitted changes to tracked files.
    public func resetCurrentBranch(to commit: ObjectID, mode: ResetMode) async throws {
        _ = try await runner.runWrite(["reset", "--\(mode.rawValue)", commit.rawValue])
    }

    /// Replays the current branch's own commits onto `commit`; commits that become empty are dropped. A conflict stops git mid-rebase and is thrown; the rebase stays in progress.
    /// Local changes always come along (`--autostash`), as with `rebase(onto:from:branch:)`.
    @discardableResult
    public func rebaseCurrentBranch(onto commit: ObjectID) async throws -> OperationReport {
        let result = try await runner.runWrite(["rebase", "--empty=drop", "--autostash", commit.rawValue])
        return OperationReport(output: result.stderr + result.stdoutString)
    }

    /// How many of the commits that a reset to or a rebase onto `commit` rewrites or drops are already in the current branch's upstream.
    /// Those are `commit..HEAD` reachable from `@{upstream}`; without an upstream nothing is published.
    public func publishedCommitCount(rewrittenBy commit: ObjectID) async -> Int {
        guard let base = try? await runner.run(["merge-base", "HEAD", "@{upstream}"]) else { return 0 }
        let mergeBase = base.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let count = try? await runner.run(["rev-list", "--count", mergeBase, "^\(commit)"]) else { return 0 }
        return Int(count.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }
}

extension Repository {
    /// Deletes local branch `branch`. Without `force` git refuses a branch whose commits are not merged into its upstream or HEAD; that refusal is thrown with `isUnmergedBranch`.
    /// git also refuses a branch checked out in any worktree, with or without `force`.
    public func deleteBranch(_ branch: RefName, force: Bool) async throws {
        _ = try await runner.runWrite(["branch", force ? "-D" : "-d", branch.shortName])
    }

    /// Renames local branch `branch` to `newBranch`; its reflog, upstream and any worktree that has it checked out follow. Fails when `newBranch` exists.
    public func renameBranch(_ branch: RefName, to newBranch: RefName) async throws {
        _ = try await runner.runWrite(["branch", "-m", branch.shortName, newBranch.shortName])
    }

    /// Makes `upstream` (a remote branch such as `origin/main`) the branch that `branch` pulls from and compares with; nil removes the upstream.
    public func setUpstream(of branch: RefName, to upstream: RefName?) async throws {
        let arguments = upstream.map { ["branch", "--set-upstream-to=\($0.shortName)", branch.shortName] } ?? ["branch", "--unset-upstream", branch.shortName]
        _ = try await runner.runWrite(arguments)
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

    /// Deletes `branch`, as the remote names it (`refs/heads/…`), on `remote` and the matching remote-tracking ref. The full ref name keeps a tag of the same name on the remote out of it.
    public func deleteRemoteBranch(_ branch: RefName, on remote: RemoteName) async throws {
        _ = try await runner.runWithoutIndex(["push", remote.rawValue, "--delete", branch.rawValue])
    }
}
