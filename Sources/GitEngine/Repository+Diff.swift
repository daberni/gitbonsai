import Foundation

/// What a diff compares.
public enum DiffSource: Sendable, Hashable {
    /// A commit against its first parent, or against nothing for a root commit.
    case commit(Commit)
    /// Two revisions, such as two selected commits or a merge base and a commit: `git diff <base> <target>`.
    case revisions(base: ObjectID, target: ObjectID)
    /// Working tree against the index.
    case unstaged
    /// Index against HEAD.
    case staged
    /// A file git does not track yet, shown as entirely added.
    case untracked
    /// A commit without parents read as entirely added, such as the commit that holds a stash's untracked files: `git diff-tree --root <commit>`.
    case added(commit: ObjectID)
    /// A commit against the working tree, staged and unstaged changes together: `git diff <base>`. An untracked file reads as entirely added.
    case workingTree(base: ObjectID)
}

extension Repository {
    /// The diff of one file, or nil when the file has no changes in that source.
    /// For a renamed or copied file pass `originalPath` too; limited to the new path alone git would show it as entirely new.
    /// With `fullFile` the context reaches over the whole file, so its one hunk holds every line of both sides with the changes in place.
    /// `whitespace` leaves out whitespace differences; a file whose only changes are left out has no diff then. With `words` changed words are marked within their line (`--word-diff=porcelain`); such hunks cannot be applied.
    public func diff(of path: String, originalPath: String? = nil, in source: DiffSource, fullFile: Bool = false, whitespace: DiffWhitespace = DiffWhitespace(), words: Bool = false) async throws -> FileDiff? {
        let paths = [originalPath, path].compactMap { $0 }
        // git takes the context length as a C int.
        var machineDiff = MachineDiff(.patch)
        machineDiff.textconv = true
        if fullFile { machineDiff.context = Int32.max }
        machineDiff.whitespace = whitespace
        machineDiff.words = words
        let diffOptions = machineDiff.arguments
        let result: GitCommandResult
        switch source {
        case .commit(let commit):
            if let parent = commit.parents.first {
                result = try await runner.run(["diff"] + diffOptions + [parent.rawValue, commit.id.rawValue, "--"] + paths)
            } else {
                result = try await runner.run(["diff-tree", "-r", "--root", "--no-commit-id"] + diffOptions + [commit.id.rawValue, "--"] + paths)
            }
        case .revisions(let base, let target):
            result = try await runner.run(["diff"] + diffOptions + [base.rawValue, target.rawValue, "--"] + paths)
        case .added(let commit):
            result = try await runner.run(["diff-tree", "-r", "--root", "--no-commit-id"] + diffOptions + [commit.rawValue, "--"] + paths)
        case .unstaged:
            result = try await runner.runRefreshingIndex(["diff"] + diffOptions + ["--"] + paths)
        case .staged:
            result = try await runner.run(["diff", "--cached"] + diffOptions + ["--"] + paths)
        case .workingTree(let base):
            result = try await runner.runRefreshingIndex(["diff"] + diffOptions + [base.rawValue, "--"] + paths)
            // `git diff <base>` leaves untracked files out.
            if result.stdout.isEmpty { return try await diff(of: path, in: .untracked, fullFile: fullFile, whitespace: whitespace, words: words) }
        case .untracked:
            // Once the file is in the index it is no longer untracked, even though it still differs from nothing.
            let tracked = try await runner.run(["ls-files", "--cached", "-z", "--", path])
            guard tracked.stdout.isEmpty else { return nil }
            // Exits with 1 because the files differ.
            result = try await runner.run(["diff", "--no-index"] + diffOptions + ["--", "/dev/null", path], accepting: [0, 1])
        }
        return DiffParser.parse(result.stdout, words: words).first
    }

    /// For a file git shows as binary: the UTF-16 or UTF-32 encoding of its newer side (the older one when it was deleted), or nil when it is no such text.
    public func wideTextEncoding(of diff: FileDiff, in source: DiffSource) async -> WideTextEncoding? {
        let sides = blobSides(of: diff, in: source)
        switch sides.new ?? sides.old {
        case .workingTree(let relativePath):
            let handle = FileHandle(forReadingAtPath: URL(fileURLWithPath: path).appendingPathComponent(relativePath).path)
            defer { try? handle?.close() }
            return (try? handle?.read(upToCount: Self.encodingSample)).flatMap { $0.flatMap(WideTextEncoding.detect) }
        case .object(let name):
            // Large binaries are not read whole just to look at their first bytes; text files that size are rare.
            guard let bytes = await blobSize(at: .object(name)), bytes <= Self.encodingBlobLimit else { return nil }
            guard let content = try? await blobData(at: .object(name)) else { return nil }
            return WideTextEncoding.detect(content)
        case nil:
            return nil
        }
    }

    /// The line counts of the file lists, through the same textconv drivers as the diffs they summarize.
    static var countOptions: MachineDiff {
        var options = MachineDiff(.numstat)
        options.textconv = true
        options.nulTerminated = true
        return options
    }

    private static let encodingSample = 4096
    private static let encodingBlobLimit = 16 << 20

    /// Lines added and removed per path for the working tree (`staged: false`) or the index (`staged: true`).
    public func workingStats(staged: Bool) async throws -> [String: DiffStat] {
        let options = Self.countOptions.arguments
        let result = staged ? try await runner.run(["diff", "--cached"] + options) : try await runner.runRefreshingIndex(["diff"] + options)
        return DiffParser.parseNumstat(result.stdout)
    }

    // MARK: Staging

    public func stage(_ paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        _ = try await runner.runWrite(["add", "--"] + paths)
    }

    /// Takes the paths out of the index again; in a repository without commits they become untracked.
    public func unstage(_ paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        let hasHead = await revisionExists("HEAD")
        _ = try await runner.runWrite(hasHead ? ["restore", "--staged", "--"] + paths : ["rm", "--cached", "-q", "--"] + paths)
    }

    /// Stages one hunk of an unstaged or untracked file.
    public func stage(_ hunk: DiffHunk, of file: FileDiff) async throws {
        _ = try await runner.runWrite(["apply", "--cached", "--whitespace=nowarn", "-"], stdin: file.patch(for: hunk))
    }

    /// Takes one hunk of a staged file out of the index.
    public func unstage(_ hunk: DiffHunk, of file: FileDiff) async throws {
        _ = try await runner.runWrite(["apply", "--cached", "--reverse", "--whitespace=nowarn", "-"], stdin: file.patch(for: hunk))
    }

    // MARK: Discarding

    /// Reverts one hunk of an unstaged file in the working tree; the index stays as it is. The one hunk of an untracked file deletes it.
    public func discard(_ hunk: DiffHunk, of file: FileDiff) async throws {
        _ = try await runner.runWrite(["apply", "--reverse", "--whitespace=nowarn", "-"], stdin: file.patch(for: hunk))
    }

    /// Resets tracked files in the working tree to their staged content, so staged changes survive.
    public func discardUnstagedChanges(_ paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        _ = try await runner.runWrite(["restore", "--worktree", "--"] + paths)
    }

    /// Puts every tracked file back to HEAD in the index and the working tree: staged and unstaged changes go, files only added to the index are deleted, untracked files stay.
    /// Unlike `git reset --hard` it leaves a merge, cherry-pick or revert in progress where it is.
    public func discardAllChanges() async throws {
        _ = try await runner.runWrite(["restore", "--source=HEAD", "--staged", "--worktree", "--", ":/"])
    }
}
