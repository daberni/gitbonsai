import Foundation

/// A stash just made, with what it left in the working tree: nothing for a full stash, the unstaged rest for `--staged`.
public struct NewStash: Sendable, Equatable {
    public let stash: StashEntry
    public let remaining: Data
}

/// Which changes a new stash takes.
public enum StashScope: Sendable, Hashable {
    /// Tracked and staged changes and untracked files.
    case includingUntracked
    /// Tracked and staged changes only.
    case tracked
    /// Only what is staged; the rest stays in the working tree (`--staged`, git 2.35 and later).
    case staged

    var arguments: [String] {
        switch self {
        case .includingUntracked: ["--include-untracked"]
        case .tracked: []
        case .staged: ["--staged"]
        }
    }

    /// The command as the user would type it, for the status line.
    public var commandLine: String { (["git", "stash", "push"] + arguments).joined(separator: " ") }
}

/// Why a stash just made could not be taken back.
public enum StashUndoError: Error, Sendable, Equatable {
    case notNewest
    case headMoved
    case workingTreeChanged
}

extension Worktree {

    /// Stashes the changes `scope` names and returns the new stash with the working tree it left, or nil when there was nothing to stash. Without a message git writes its `WIP on …` subject.
    @discardableResult
    public func stash(message: String?, scope: StashScope) async throws -> NewStash? {
        let before = try await repository.stashEntries()
        let message = message?.isEmpty == false ? message : nil
        var arguments = ["stash", "push"] + scope.arguments
        if let message { arguments += ["-m", message] }
        _ = try await runner.runWrite(arguments)
        guard let created = Repository.newStash(in: try await repository.stashEntries(), before: before, message: message) else { return nil }
        return NewStash(stash: created, remaining: try await workingTreeState())
    }

    /// Every change and untracked file with the object IDs of HEAD and the index, as `git status --porcelain=v2` lists them.
    private func workingTreeState() async throws -> Data {
        try await runner.runRefreshingIndex(Self.cachedUntrackedAll + ["status", "--porcelain=v2", "-z", "--untracked-files=all"]).stdout
    }

    /// What the toolbar's one-click stash names in its message, git's own default in the app's words: the branch, nil on a detached HEAD, and the subject of HEAD, empty without a commit.
    /// The app words the message, since it follows the interface language.
    public func defaultStashMessageParts() async -> (branch: Ref?, subject: String) {
        let subject = (try? await runner.run(["log", "-1", "--format=%s", "HEAD"]))?.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (await currentHead()?.branch, subject)
    }

    /// Takes back a stash just made: pops it with its index, but only while it is still the newest stash, HEAD is still the commit it was made on and the working tree is as the stash left it.
    /// Anything else could mix the stash into newer work, so it throws `StashUndoError` and leaves everything as it is.
    func undoStash(_ created: NewStash) async throws {
        if let refusal = try await stashUndoRefusal(created) { throw refusal }
        _ = try await runner.runWrite(["stash", "pop", "--index", "stash@{0}"])
    }

    /// Why the stash just made cannot be taken back, or nil when it can.
    func stashUndoRefusal(_ created: NewStash) async throws -> StashUndoError? {
        let stash = created.stash
        guard try await repository.stashEntries().first?.commitID == stash.commitID else { return .notNewest }
        let base = try await commit(of: "\(stash.commitID)^1")
        let head = try await commit(of: "HEAD")
        guard base == head else { return .headMoved }
        guard try await workingTreeState() == created.remaining else { return .workingTreeChanged }
        return nil
    }

    /// Stashes tracked and untracked changes under `message`; nil when there was nothing to stash.
    /// The status ignores submodules: git cannot stash a dirty submodule and would exit successfully without a stash.
    package func stashLocalChanges(message: String) async throws -> StashEntry? {
        let status = try await runner.runRefreshingIndex(["status", "--porcelain", "-z", "--untracked-files=normal", "--ignore-submodules=all"])
        guard !status.stdout.isEmpty else { return nil }
        return try await stash(message: message, scope: .includingUntracked)?.stash
    }

    /// Pops a stash with its index if possible. When the pop leaves conflicts, returns their paths; git keeps the stash.
    package func restoreStash(_ stash: StashEntry) async throws -> [String] {
        let selector = try await repository.currentSelector(of: stash)
        do {
            do {
                _ = try await runner.runWrite(["stash", "pop", "--index", selector])
            } catch let error as GitError where error.kind == .indexNotRestorable {
                // When the saved index no longer applies, a plain pop can still bring the changes back unstaged.
                _ = try await runner.runWrite(["stash", "pop", selector])
            }
            return []
        } catch let error as GitError {
            // A conflicting pop can report its paths on stdout while stderr only says "Index was not unstashed."
            let conflicts = await conflictedPaths()
            guard !conflicts.isEmpty else { throw error }
            return conflicts
        }
    }

    /// Applies a stash and keeps it. On a conflict git leaves the conflicted files in the working tree and the error says so.
    public func applyStash(_ stash: StashEntry) async throws {
        _ = try await runner.runWrite(["stash", "apply", try await repository.currentSelector(of: stash)])
    }

    /// Applies a stash and drops it. On a conflict git keeps the stash and leaves the conflicted files in the working tree.
    public func popStash(_ stash: StashEntry) async throws {
        _ = try await runner.runWrite(["stash", "pop", try await repository.currentSelector(of: stash)])
    }

    /// Creates `branch` at the commit the stash was made on, checks it out, applies the stash there and drops it.
    public func createBranch(_ branch: Ref, from stash: StashEntry) async throws {
        _ = try await runner.runWrite(["stash", "branch", branch.shortName, try await repository.currentSelector(of: stash)])
    }

}
