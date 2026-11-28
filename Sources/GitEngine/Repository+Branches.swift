import Foundation

/// How far `git reset` takes the current branch back: only the branch, also the index, or also the working tree.
public enum ResetMode: String, Sendable, CaseIterable {
    case soft
    case mixed
    case hard
}

extension Repository {
    /// Deletes local branch `branch`. Without `force` it refuses, with `GitError.Kind.unmergedBranch`, a branch whose commits no other head (`refs/heads/`) reaches; git's own `-d` only looks at the upstream or the HEAD it runs in.
    /// git refuses a branch checked out in any worktree either way.
    public func deleteBranch(_ branch: RefName, force: Bool) async throws {
        if !force, try await commitsOnlyIn(branch) > 0 {
            throw GitError(arguments: ["branch", "-d", branch.shortName], exitCode: 1, stderr: "error: the branch '\(branch.shortName)' is not fully merged")
        }
        _ = try await runner.runWrite(["branch", "-D", branch.shortName])
    }

    /// Commits reachable from `branch` and from no other head.
    private func commitsOnlyIn(_ branch: RefName) async throws -> Int {
        let others = ["--exclude=\(branch.shortName)", "--branches"]
        let count = try await runner.run(["rev-list", "--count", branch.rawValue, "--not"] + others).stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        return Int(count) ?? 0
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

    /// Deletes `branch`, as the remote names it (`refs/heads/…`), on `remote` and the matching remote-tracking ref. The full ref name keeps a tag of the same name on the remote out of it.
    public func deleteRemoteBranch(_ branch: RefName, on remote: RemoteName) async throws {
        _ = try await runner.runWithoutIndex(["push", remote.rawValue, "--delete", branch.rawValue])
    }
}
