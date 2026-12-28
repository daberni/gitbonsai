import Foundation

extension Repository {
    /// All stashes, newest first. Stash commits are not reachable from any branch, so callers that
    /// want them in the graph pass their ids as extra revisions to `log`.
    public func stashEntries() async throws -> [StashEntry] {
        // `git stash list` needs a working tree; its reflog walk does not.
        guard try await existingCommit("refs/stash") != nil else { return [] }
        let result = try await runner.run(["log", "-g", "--first-parent", "-m", FieldRecords.formatArgument(["%gd", "%H", "%gs", "%ct"]), "refs/stash", "--"])
        return Self.parseStashes(result.stdout)
    }
    private static func parseStashes(_ data: Data) -> [StashEntry] {
        FieldRecords.parse(data, fieldCount: 4).map { fields in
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
        // The old value keeps a stash pushed since the list was read.
        if try await stashEntries().isEmpty { _ = try await runner.runWrite(["update-ref", "-d", "refs/stash", stash.commitID.rawValue]) }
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
