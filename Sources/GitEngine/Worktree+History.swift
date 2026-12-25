import Foundation

extension Worktree {
    /// Applies `commit` on top of HEAD as a new commit. A merge commit is taken relative to its first parent.
    /// A conflict leaves git's cherry-pick in progress and is thrown.
    /// A commit whose changes are already there is dropped where git can (`--empty=drop`, git 2.45 and later) instead of stopping.
    public func cherryPick(_ commit: Commit) async throws {
        let empty = await supports(.cherryPickDropsEmpty) ? ["--empty=drop"] : []
        _ = try await runner.runWrite(["cherry-pick"] + empty + Self.mainlineArguments(for: commit) + [commit.id.rawValue])
    }

    /// Records a new commit that undoes `commit`. A merge commit is undone relative to its first parent.
    /// A conflict leaves git's revert in progress and is thrown.
    public func revert(_ commit: Commit) async throws {
        _ = try await runner.runWrite(["revert", "--no-edit"] + Self.mainlineArguments(for: commit) + [commit.id.rawValue])
    }


    private static func mainlineArguments(for commit: Commit) -> [String] {
        commit.parents.count > 1 ? ["-m", "1"] : []
    }
}
