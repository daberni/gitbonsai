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

extension Repository {
    /// All stashes, newest first. Stash commits are not reachable from any branch, so callers that
    /// want them in the graph pass their ids as extra revisions to `log`.
    public func stashEntries() async throws -> [StashEntry] {
        // `git stash list` needs a working tree; its reflog walk does not.
        guard await revisionExists("refs/stash") else { return [] }
        let result = try await runner.run(["log", "-g", "--first-parent", "-m", "--format=%gd%x1f%H%x1f%gs%x1f%ct%x1e", "refs/stash", "--"])
        return Self.parseStashes(result.stdout)
    }
    static func parseStashes(_ data: Data) -> [StashEntry] {
        FieldRecords.parse(data).compactMap { fields in
            guard fields.count >= 4 else { return nil }
            let selector = fields[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let seconds = TimeInterval(fields[3].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
            return StashEntry(selector: selector, commitID: ObjectName(fields[1]), message: fields[2].trimmingCharacters(in: .newlines), date: Date(timeIntervalSince1970: seconds))
        }
    }
    /// The entry a push just added. All worktrees share one stash list, so another push may land right after ours: an entry counts only when it is new and carries our message.
    /// Without a message git writes its own subject, and the push is ours only when it is the single new entry.
    static func newStash(in after: [StashEntry], before: [StashEntry], message: String?) -> StashEntry? {
        let known = Set(before.map(\.commitID))
        let added = after.filter { !known.contains($0.commitID) }
        guard let message else { return added.count == 1 ? added[0] : nil }
        return added.first { $0.text == message }
    }
    public func dropStash(_ stash: StashEntry) async throws {
        // What `git stash drop` does, without the working tree it asks for: drop the reflog entry, and the ref with the last one.
        _ = try await runner.runWrite(["reflog", "delete", "--updateref", "--rewrite", try await currentSelector(of: stash)])
        if await !revisionExists("refs/stash@{0}") { _ = try await runner.runWrite(["update-ref", "-d", "refs/stash"]) }
    }
    /// The selector that names this stash now. Every worktree of a repository shares one stash list, and a stash pushed or dropped elsewhere shifts the numbers;
    /// the commit id stays, so the list is read again and the stash found by it.
    func currentSelector(of stash: StashEntry) async throws -> String {
        let current = try await stashEntries()
        guard let match = current.first(where: { $0.commitID == stash.commitID }) else {
            throw GitError(arguments: ["stash", "list"], exitCode: 1, stderr: "\(stash.selector) (\(stash.commitID.short)) is no longer in the stash list.")
        }
        return match.selector
    }
}
