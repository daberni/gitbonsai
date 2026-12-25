import Foundation

/// Running the diff tool the user set up for `git difftool` on files of a worktree. Each call returns once the tool has closed; git removes its temporary copies then.
public enum DiffTools {
    /// Whether the user set up a tool for `git difftool` in `worktree`; without one git would guess from a built-in list.
    public static func isConfigured(in worktree: Worktree) async -> Bool {
        for key in ["diff.tool", "diff.guitool", "merge.tool"] {
            if await worktree.configValue(key) != nil { return true }
        }
        return false
    }

    /// One file of `source`. A renamed file names its old path too, so both sides are found.
    public static func run(for path: String, originalPath: String? = nil, of source: DiffSource, in worktree: Worktree) async throws {
        let paths = [originalPath, path].compactMap { $0 }
        let arguments: [String]
        switch source {
        case .commit(let commit, let base):
            precondition(base == .firstParent, "git difftool cannot compare with git's automatic merge")
            let parent = try await worktree.repository.base(before: commit)
            arguments = ["difftool", "--no-prompt", "-M", parent.rawValue, commit.id.rawValue, "--"] + paths
        case .revisions(let base, let target):
            arguments = ["difftool", "--no-prompt", "-M", base.rawValue, target.rawValue, "--"] + paths
        case .unstaged:
            arguments = ["difftool", "--no-prompt", "--"] + paths
        case .workingTree(let base):
            arguments = ["difftool", "--no-prompt", "-M", base.rawValue, "--"] + paths
        case .staged:
            arguments = ["difftool", "--no-prompt", "--cached", "-M", "--"] + paths
        case .untracked:
            arguments = ["difftool", "--no-prompt", "--no-index", "--", "/dev/null", path]
        case .added(let commit):
            arguments = ["difftool", "--no-prompt", try await worktree.emptyTree().rawValue, commit.rawValue, "--"] + paths
        }
        // `--no-index` exits with 1 when the files differ, like `git diff`.
        _ = try await worktree.runner.run(arguments, accepting: source == .untracked ? [0, 1] : [0])
    }

    /// The working tree file of an unmerged path against one stage.
    public static func run(forConflict path: String, against stage: ConflictStage, in worktree: Worktree) async throws {
        _ = try await worktree.runner.run(["difftool", "--no-prompt", "--\(stage.rawValue)", "--", path])
    }
}
