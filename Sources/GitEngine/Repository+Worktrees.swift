import Foundation

extension Repository {
    /// The worktree that has `branch` checked out, nil when none has. git moves a checked-out branch only together with its working tree, so the caller pulls or integrates there instead of moving the ref.
    public func worktree(checkingOut branch: Ref) async throws -> Worktree? {
        try await worktrees().first { $0.branch == branch && !$0.isPrunable }
    }

    /// Adds a worktree at `path` with `commit` checked out: on a new branch when `newBranch` is given, detached otherwise.
    public func addWorktree(at path: String, revision: Revision, newBranch: Ref?) async throws {
        let branchArguments = newBranch.map { ["-b", $0.shortName] } ?? ["--detach"]
        _ = try await runner.runWrite(["worktree", "add"] + branchArguments + [path, revision.rawValue])
    }
}

extension Repository {
    /// Adds a worktree at `path` with the existing local `branch` checked out. Fails when the branch is checked out in another worktree.
    public func addWorktree(at path: String, branch: Ref) async throws {
        _ = try await runner.runWrite(["worktree", "add", path, branch.shortName])
    }

    /// Removes the worktree at `path` and its folder. Without `force` git refuses a worktree with modified or untracked files (`isDirtyWorktree`); a locked worktree is refused either way.
    /// `overridingLock` passes `-f` twice, which git needs to remove a locked worktree.
    public func removeWorktree(at path: String, force: Bool, overridingLock: Bool = false) async throws {
        let flags = overridingLock ? ["-f", "-f"] : force ? ["--force"] : []
        _ = try await runner.runWrite(["worktree", "remove"] + flags + [path])
    }

    /// Protects the worktree at `path` from being pruned, moved or removed.
    public func lockWorktree(at path: String, reason: String?) async throws {
        _ = try await runner.runWrite(["worktree", "lock"] + (reason.map { ["--reason", $0] } ?? []) + [path])
    }

    public func unlockWorktree(at path: String) async throws {
        _ = try await runner.runWrite(["worktree", "unlock", path])
    }
}
extension Repository {
    /// The worktree to show instead of `path` once its folder is gone, for instance after `git worktree remove` in a terminal: the main worktree, or else the first linked one whose folder still exists. Nil while `path` exists or when no worktree is left.
    /// git still runs in `commonDirectory`, which every worktree of the repository shares.
    public static func replacementWorktree(for path: String, commonDirectory: String, gitPath: String = GitRunner.defaultGitPath()) async -> String? {
        let fileManager = FileManager.default
        guard !fileManager.fileExists(atPath: path) else { return nil }
        guard let worktrees = try? await Repository(commonDirectory: commonDirectory, gitPath: gitPath).worktrees() else { return nil }
        return worktrees.first { !$0.isBare && !$0.isPrunable && fileManager.fileExists(atPath: $0.path) }?.path
    }
}
