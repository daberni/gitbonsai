import Foundation

/// What a diff compares.
public enum DiffSource: Sendable, Hashable {
    /// A commit against its first parent, or against nothing for a root commit.
    case commit(Commit)
    /// Two revisions, such as two selected commits or a merge base and a commit: `git diff <base> <target>`.
    case revisions(base: ObjectName, target: ObjectName)
    /// Working tree against the index.
    case unstaged
    /// Index against HEAD.
    case staged
    /// A file git does not track yet, shown as entirely added.
    case untracked
    /// A commit without parents read as entirely added, such as the commit that holds a stash's untracked files: `git diff-tree --root <commit>`.
    case added(commit: ObjectName)
    /// A commit against the working tree, staged and unstaged changes together: `git diff <base>`. An untracked file reads as entirely added.
    case workingTree(base: ObjectName)
}

extension Repository {
    /// The line counts of the file lists, through the same textconv drivers as the diffs they summarize.
    static var countOptions: MachineDiff {
        var options = MachineDiff(.numstat)
        options.textconv = true
        options.nulTerminated = true
        return options
    }
}
