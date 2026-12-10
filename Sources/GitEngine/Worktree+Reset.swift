import Foundation

/// What `git reset` does to the index and the working tree besides moving the branch.
public enum ResetMode: String, Sendable, CaseIterable {
    case soft
    case mixed
    case keep
    case hard
}

extension Worktree {
    /// Moves the current branch, or a detached HEAD, to `revision`. `hard` discards uncommitted changes to tracked files and can overwrite untracked files; `keep` carries those that do not touch the files that change and refuses otherwise, so no local change is lost.
    public func reset(to revision: Revision, mode: ResetMode) async throws {
        _ = try await runner.runWrite(["reset", "--\(mode.rawValue)", revision.rawValue])
    }

    // MARK: What a hard reset loses

    /// Whether a hard reset from `head` to `target` would overwrite an untracked file.
    /// `git reset --hard` writes every file of `target` without looking at what lies there: an untracked file at such a path is replaced and cannot be brought back, where a checkout would refuse. The dry run of the same move reports exactly these files.
    /// Ignored files do not count, as in a checkout. The index has to match `head`, so tracked changes are checked first.
    package func hardResetOverwritesUntrackedFiles(from head: ObjectName, to target: ObjectName) async throws -> Bool {
        // read-tree takes a file with stale stat data for a changed one and has no option to look at the content instead.
        _ = try await runner.runRefreshingIndex(["update-index", "-q", "--refresh"], accepting: [0, 1])
        do {
            _ = try await runner.runRefreshingIndex(["read-tree", "-n", "-m", "-u", head.rawValue, target.rawValue])
            return false
        } catch let error as GitError where error.stderr.localizedCaseInsensitiveContains("untracked") {
            return true
        }
    }

    /// Whether a reset leaves the previous tip reachable through the target, a visible ref or another worktree's detached HEAD.
    package func resetKeeps(_ head: ObjectName, moving branch: Ref, to target: ObjectName) async throws -> Bool {
        if try await isAncestor(head.revision, of: target.revision) { return true }
        let refs = try await repository.runner.run(["for-each-ref", "--contains", head.rawValue, "--format=%(refname)%09%(symref)", "refs/heads", "refs/remotes", "refs/tags"]).stdoutString
        // A symbolic ref may follow the branch being reset. Its concrete target is listed in its own row.
        let keptByRef = refs.split(separator: "\n").contains { line in
            line.hasSuffix("\t") && line.dropLast() != branch.rawValue
        }
        if keptByRef { return true }

        let detachedHeads = LogOptions.detachedHeads(of: try await repository.worktrees().filter { $0.path != path })
        guard !detachedHeads.isEmpty else { return false }
        let commitsOnlyInHead = ["rev-list", "--max-count=1", head.rawValue, "--not"] + detachedHeads.map(\.rawValue) + ["--"]
        return try await runner.run(commitsOnlyInHead).stdout.isEmpty
    }
}
