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

extension Worktree {
    /// The diff of one file, or nil when the file has no changes in that source.
    /// For a renamed or copied file pass `originalPath` too; limited to the new path alone git would show it as entirely new.
    /// With `fullFile` the context reaches over the whole file, so its one hunk holds every line of both sides with the changes in place.
    /// `whitespace` leaves out whitespace differences; a file whose only changes are left out has no diff then. With `words` changed words are marked within their line (`--word-diff=porcelain`); such hunks cannot be applied.
    public func diff(of path: String, originalPath: String? = nil, in source: DiffSource, fullFile: Bool = false, whitespace: DiffWhitespace = DiffWhitespace(), words: Bool = false) async throws -> FileDiff? {
        let paths = [originalPath, path].compactMap { $0 }
        let arguments = Self.diffArguments(fullFile: fullFile, whitespace: whitespace, words: words)
        let result: GitCommandResult
        switch source {
        case .workingTree(let base):
            result = try await runner.runRefreshingIndex(["diff"] + arguments + [base.rawValue, "--"] + paths)
            // `git diff <base>` leaves untracked files out.
            if result.stdout.isEmpty { return try await diff(of: path, in: .untracked, fullFile: fullFile, whitespace: whitespace, words: words) }
        case .untracked:
            // Once the file is in the index it is no longer untracked, even though it still differs from nothing.
            let tracked = try await runner.run(["ls-files", "--cached", "-z", "--", path])
            guard tracked.stdout.isEmpty else { return nil }
            // Exits with 1 because the files differ.
            result = try await runner.run(["diff", "--no-index"] + arguments + ["--", "/dev/null", path], accepting: [0, 1])
        default:
            result = try await pathLimitedDiff(paths, in: source, arguments: arguments)
        }
        return DiffParser.parse(result.stdout, words: words).first
    }

    /// The diffs of several files of one source, keyed by their path; a file without changes has no entry. For a renamed or copied file pass its `originalPath` too.
    /// Most sources read all files with one git call, which matters for many files; untracked files and a comparison with the working tree read file by file.
    public func diffs(of files: [(path: String, originalPath: String?)], in source: DiffSource, whitespace: DiffWhitespace = DiffWhitespace()) async throws -> [String: FileDiff] {
        var found: [String: FileDiff] = [:]
        switch source {
        case .untracked, .workingTree:
            for file in files {
                if let diff = try await diff(of: file.path, originalPath: file.originalPath, in: source, whitespace: whitespace) { found[file.path] = diff }
            }
        default:
            guard !files.isEmpty else { return [:] }
            let paths = files.flatMap { [$0.originalPath, $0.path].compactMap { $0 } }
            let result = try await pathLimitedDiff(paths, in: source, arguments: Self.diffArguments(fullFile: false, whitespace: whitespace, words: false))
            let wanted = Set(files.map(\.path))
            for diff in DiffParser.parse(result.stdout) where wanted.contains(diff.path) { found[diff.path] = diff }
        }
        return found
    }

    /// What one side of a conflict changed against the merge base, over the whole file: `git diff :1:<path> :2:<path>` (or `:3:` for theirs). Nil when the stages are equal.
    public func diff(ofConflict path: String, side: ConflictStage) async throws -> FileDiff? {
        let number = side == .theirs ? 3 : side == .ours ? 2 : 1
        let arguments = Self.diffArguments(fullFile: true, whitespace: DiffWhitespace(), words: false)
        let result = try await runner.run(["diff"] + arguments + [":1:\(path)", ":\(number):\(path)"])
        return DiffParser.parse(result.stdout).first
    }

    /// The working tree file of an unmerged path against ours, over the whole file. Nil when they are equal.
    public func diffAgainstOurs(ofConflict path: String) async throws -> FileDiff? {
        let arguments = Self.diffArguments(fullFile: true, whitespace: DiffWhitespace(), words: false)
        let result = try await runner.run(["diff"] + arguments + [":2:\(path)", "--", path])
        return DiffParser.parse(result.stdout).first
    }

    private static func diffArguments(fullFile: Bool, whitespace: DiffWhitespace, words: Bool) -> [String] {
        var machineDiff = MachineDiff(.patch)
        machineDiff.textconv = true
        // git takes the context length as a C int.
        if fullFile { machineDiff.context = Int32.max }
        machineDiff.whitespace = whitespace
        machineDiff.words = words
        return machineDiff.arguments
    }

    /// The diff of the sources that one git call reads for any number of paths.
    private func pathLimitedDiff(_ paths: [String], in source: DiffSource, arguments: [String]) async throws -> GitCommandResult {
        switch source {
        case .commit(let commit):
            if let parent = commit.parents.first {
                return try await runner.run(["diff"] + arguments + [parent.rawValue, commit.id.rawValue, "--"] + paths)
            }
            return try await runner.run(["diff-tree", "-r", "--root", "--no-commit-id"] + arguments + [commit.id.rawValue, "--"] + paths)
        case .revisions(let base, let target):
            return try await runner.run(["diff"] + arguments + [base.rawValue, target.rawValue, "--"] + paths)
        case .added(let commit):
            return try await runner.run(["diff-tree", "-r", "--root", "--no-commit-id"] + arguments + [commit.rawValue, "--"] + paths)
        case .unstaged:
            return try await runner.runRefreshingIndex(["diff"] + arguments + ["--"] + paths)
        case .staged:
            return try await runner.run(["diff", "--cached"] + arguments + ["--"] + paths)
        case .untracked, .workingTree:
            preconditionFailure("\(source) is read file by file")
        }
    }

    /// For a file git shows as binary: the UTF-16 or UTF-32 encoding of its newer side (the older one when it was deleted), or nil when it is no such text.
    public func wideTextEncoding(of diff: FileDiff, in source: DiffSource) async -> WideTextEncoding? {
        let sides = blobSides(of: diff, in: source)
        switch sides.new ?? sides.old {
        case .workingTree(let relativePath):
            let handle = FileHandle(forReadingAtPath: URL(fileURLWithPath: path.string).appendingPathComponent(relativePath).path)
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

    private static let encodingSample = 4096
    private static let encodingBlobLimit = 16 << 20

    /// Lines added and removed per path for the working tree (`staged: false`) or the index (`staged: true`).
    public func workingStats(staged: Bool) async throws -> [String: DiffStat] {
        let options = Repository.countOptions.arguments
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

    /// Stages one hunk of an unstaged or untracked file, takes one of a staged file out of the index, or reverts one of an unstaged file in the working tree (the one hunk of an untracked file deletes it).
    public func apply(_ hunk: DiffHunk, of file: FileDiff, _ direction: PatchDirection) async throws {
        _ = try await runner.runWrite(direction.applyArguments, stdin: file.patch(for: hunk))
    }

    // MARK: Discarding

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
