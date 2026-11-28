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
        try await runner.run(["status", "--porcelain=v2", "-z", "--untracked-files=all"]).stdout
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

    /// Runs `body` with the working tree's changes, untracked files included, set aside in a stash, and puts them back afterwards. Returns whether putting them back conflicted; the stash then stays.
    /// When `body` fails without leaving an operation in progress, the changes are put back before the error is thrown. When it stopped on conflicts, they stay in the stash, named by `message`, for after the operation.
    public func withLocalChangesStashed(message: String, _ body: () async throws -> Void) async throws -> Bool {
        guard let created = try await stash(message: message, scope: .includingUntracked) else {
            try await body()
            return false
        }
        do {
            try await body()
        } catch {
            if await operationInProgress() == nil { throw await putBack(created.stash, after: error) }
            throw error
        }
        return try await popBack(created.stash)
    }

    /// Puts a stash back after the operation it was made for failed, and returns the error to throw: `error` itself once the changes are back,
    /// otherwise a `GitError` that leads with the stash keeping them and ends with the operation's own message.
    func putBack(_ stash: StashEntry, after error: Error) async -> Error {
        let reason: String
        var popOutput = ""
        do {
            guard try await popBack(stash) else { return error }
            reason = "putting the local changes back conflicted"
        } catch {
            reason = "the local changes could not be put back"
            popOutput = (error as? GitError)?.stderr ?? String(describing: error)
        }
        let original = error as? GitError
        let note = "error: \(reason); they stay in the stash \"\(stash.text)\" (\(stash.commitID.short))."
        let details = [note, original?.stderr ?? String(describing: error), popOutput].filter { !$0.isEmpty }.joined(separator: "\n")
        return GitError(arguments: original?.arguments ?? ["stash", "pop"], exitCode: original?.exitCode ?? 1, stderr: details)
    }

    /// Pops a stash, with its index unless `index` is false; true when that conflicted, which git answers by keeping the stash.
    func popBack(_ stash: StashEntry, index: Bool = true) async throws -> Bool {
        do {
            _ = try await runner.runWrite(["stash", "pop"] + (index ? ["--index"] : []) + [try await repository.currentSelector(of: stash)])
            return false
        } catch let error as GitError {
            // `--index` gives up when the staged part no longer applies; the plain pop still brings the changes back, unstaged.
            if index, error.kind == .indexNotRestorable { return try await popBack(stash, index: false) }
            // A conflicting pop names the conflicts on stdout only ("Index was not unstashed." on stderr), so the working tree tells.
            let unmerged = await conflictedPaths()
            guard error.stoppedOnConflict || !unmerged.isEmpty else { throw error }
            return true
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
