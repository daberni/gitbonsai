import Foundation

extension Repository {
    /// The line counts of the file lists, through the same textconv drivers as the diffs they summarize.
    static var countOptions: MachineDiff {
        var options = MachineDiff(.numstat)
        options.textconv = true
        options.nulTerminated = true
        return options
    }

    /// The names that go with the counts.
    static var nameOptions: MachineDiff {
        var options = countOptions
        options.output = .nameStatus
        return options
    }

    /// The files of `--name-status -z` output with the line counts of `--numstat -z` output of the same diff; missing counts leave `stat` nil.
    static func changedFiles(names: Data, stats: Data) -> [ChangedFile] {
        let counted = DiffParser.parseNumstat(stats)
        return parseNameStatus(names).map { file in
            var file = file
            file.stat = counted[file.path]
            return file
        }
    }
}

/// What a selection of several commits compares, decided from the commits alone except for the merge base of a pair.
public enum CommitComparison: Sendable, Hashable {
    /// Two commits: `git diff <older> <newer>`. `mergeBase` is set when the older one is not an ancestor of the newer one, that is when they sit on different branches; `git diff <older>...<newer>` then compares from there.
    case pair(older: Commit, newer: Commit, mergeBase: ObjectName?)
    /// More than two commits that follow one another on one first-parent line, oldest last: one combined diff `git diff <oldest>^ <newest>`, like a squash.
    case run([Commit])
    /// More than two commits with others between them: each one on its own, newest first, as `git show` lists them.
    case separate([Commit])
}

extension Repository {
    /// Decides what `commits` compare. They come newest first, as the history lists them; of a pair, an ancestor is always `older`, whichever order they come in.
    public func comparison(of commits: [Commit]) async -> CommitComparison {
        precondition(commits.count >= 2, "A comparison needs at least two commits")
        if commits.count == 2 {
            let base = await mergeBaseOf(commits[0].id.revision, commits[1].id.revision)
            // An ancestor is the older side, so the diff never runs backwards; commits on different branches go by committer date, then by the history's order.
            let firstIsOlder = base == commits[0].id || (base != commits[1].id && commits[0].committerDate < commits[1].committerDate)
            let (older, newer) = firstIsOlder ? (commits[0], commits[1]) : (commits[1], commits[0])
            return .pair(older: older, newer: newer, mergeBase: base == older.id ? nil : base)
        }
        if let run = Self.firstParentRun(commits) { return .run(run) }
        return .separate(commits)
    }

    /// The commits ordered newest to oldest when each one's first parent is the next one, so that nothing else lies between them; nil otherwise.
    /// The order they come in does not matter: the history may list a run interleaved with other branches.
    private static func firstParentRun(_ commits: [Commit]) -> [Commit]? {
        guard !commits.isEmpty else { return nil }
        let byID = Dictionary(commits.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let firstParents = Set(commits.compactMap(\.parents.first))
        // The newest commit is the only one that is no other's first parent.
        let tips = commits.filter { !firstParents.contains($0.id) }
        guard tips.count == 1, var current = tips.first else { return nil }
        var run = [current]
        while let parent = current.parents.first, let next = byID[parent] {
            run.append(next)
            current = next
        }
        return run.count == byID.count ? run : nil
    }

    /// Where the combined diff of a run starts: the oldest commit's first parent, or the empty tree for a root commit.
    public func base(before commit: Commit) async throws -> ObjectName {
        if let parent = commit.parents.first { return parent }
        return try await emptyTree()
    }
}

/// What a commit's changes are measured against.
public enum CommitBase: Sendable, Hashable {
    /// The first parent, or nothing for a root commit.
    case firstParent
    /// The merge git makes of the two parents on its own, conflict markers included: what differs was changed by hand. git skips octopus merges.
    case automaticMerge
}

extension Commit {
    /// The git command that compares the commit with `base`, and the revisions that follow its options.
    func diffCommand(against base: CommitBase) -> (command: [String], revisions: [ObjectName]) {
        if base == .automaticMerge { return (["diff-tree", "-r", "--remerge-diff", "--no-commit-id"], [id]) }
        guard let parent = parents.first else { return (["diff-tree", "-r", "--root", "--no-commit-id"], [id]) }
        return (["diff"], [parent, id])
    }
}

extension Repository {
    /// Files in which a commit differs from `base`.
    public func changedFiles(of commit: Commit, against base: CommitBase = .firstParent) async throws -> [ChangedFile] {
        let (command, revisions) = commit.diffCommand(against: base)
        return try await changedFiles(command: command, revisions: revisions)
    }

    /// What a stash holds, split like the working directory it was taken from: the index against its base, the working tree against the index, and the untracked files of `git stash -u` (its third parent).
    /// `stash` is the stash commit with all of its parents, as `log` reads it.
    public func stashChanges(of stash: Commit) async throws -> StashChanges {
        guard stash.parents.count >= 2 else { return StashChanges(staged: [], unstaged: try await changedFiles(of: stash), untracked: [], untrackedCommit: nil) }
        let base = stash.parents[0]
        let index = stash.parents[1]
        let untrackedCommit = stash.parents.count > 2 ? stash.parents[2] : nil
        async let staged = changedFiles(from: base, to: index)
        async let unstaged = changedFiles(from: index, to: stash.id)
        let untracked = if let untrackedCommit { try await changedFiles(command: ["diff-tree", "-r", "--root", "--no-commit-id"], revisions: [untrackedCommit]) } else { [ChangedFile]() }
        return StashChanges(staged: try await staged, unstaged: try await unstaged, untracked: untracked, untrackedCommit: untrackedCommit)
    }

    /// Files that differ between two revisions, with their line counts.
    public func changedFiles(from base: ObjectName, to target: ObjectName) async throws -> [ChangedFile] {
        try await changedFiles(command: ["diff"], revisions: [base, target])
    }

    private func changedFiles(command: [String], revisions: [ObjectName]) async throws -> [ChangedFile] {
        async let names = runner.run(command + Self.nameOptions.arguments + revisions.map(\.rawValue))
        async let stats = runner.run(command + Self.countOptions.arguments + revisions.map(\.rawValue))
        return Self.changedFiles(names: try await names.stdout, stats: try await stats.stdout)
    }

    /// `--name-status -z`: `status NUL path NUL`, and for renames and copies `status NUL old NUL new NUL`.
    static func parseNameStatus(_ data: Data) -> [ChangedFile] {
        var tokens = data.split(separator: 0, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF8.self) }[...]
        var files: [ChangedFile] = []
        while let status = tokens.popFirst(), let first = tokens.popFirst() {
            let letter = status.first ?? "M"
            let state = FileState(rawValue: letter) ?? .modified
            if letter == "R" || letter == "C", let renamed = tokens.popFirst() {
                files.append(ChangedFile(path: renamed, originalPath: first, state: state))
            } else {
                files.append(ChangedFile(path: first, originalPath: nil, state: state))
            }
        }
        return files
    }
}
