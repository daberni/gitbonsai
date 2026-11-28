import Foundation

/// What `git reset` does to the index and the working tree besides moving the branch.
public enum ResetMode: String, Sendable, CaseIterable {
    case soft
    case mixed
    case keep
    case hard
}

extension Worktree {
    /// Moves the current branch, or a detached HEAD, to `revision`. `hard` discards uncommitted changes to tracked files; `keep` carries those that do not touch the files that change and refuses otherwise, so no local change is lost.
    public func reset(to revision: Revision, mode: ResetMode) async throws {
        _ = try await runner.runWrite(["reset", "--\(mode.rawValue)", revision.rawValue])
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
