import Foundation

/// What a diff compares.
public enum DiffSource: Sendable, Hashable {
    /// A commit against its first parent, or a merge against the one git makes on its own.
    case commit(Commit, against: CommitBase = .firstParent)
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
    /// `ignoringWhitespace` leaves out whitespace differences; a file whose only changes are left out has no diff then.
    public func diff(of path: String, originalPath: String? = nil, in source: DiffSource, fullFile: Bool = false, ignoringWhitespace: Bool = false) async throws -> FileDiff? {
        let paths = [originalPath, path].compactMap { $0 }
        let arguments = Self.diffArguments(fullFile: fullFile, ignoringWhitespace: ignoringWhitespace)
        let result: GitCommandResult
        switch source {
        case .workingTree(let base):
            result = try await runner.runRefreshingIndex(["diff"] + arguments + [base.rawValue, "--"] + paths)
            // `git diff <base>` leaves untracked files out.
            if result.stdout.isEmpty { return try await diff(of: path, in: .untracked, fullFile: fullFile, ignoringWhitespace: ignoringWhitespace) }
        case .untracked:
            // Once the file is in the index it is no longer untracked, even though it still differs from nothing.
            let tracked = try await runner.run(["ls-files", "--cached", "-z", "--", path])
            guard tracked.stdout.isEmpty else { return nil }
            result = try await untrackedDiff(path, arguments: arguments)
        default:
            result = try await pathLimitedDiff(paths, in: source, arguments: arguments)
        }
        return DiffParser.parse(result.stdout, ignoringWhitespace: ignoringWhitespace).first
    }

    /// The diffs of several files of one source, keyed by their path; a file without changes has no entry. For a renamed or copied file pass its `originalPath` too.
    /// Most sources read all files with one git call, which matters for many files; untracked files and a comparison with the working tree read file by file.
    public func diffs(of files: [(path: String, originalPath: String?)], in source: DiffSource, ignoringWhitespace: Bool = false) async throws -> [String: FileDiff] {
        var found: [String: FileDiff] = [:]
        switch source {
        case .untracked, .workingTree:
            for file in files {
                if let diff = try await diff(of: file.path, originalPath: file.originalPath, in: source, ignoringWhitespace: ignoringWhitespace) { found[file.path] = diff }
            }
        default:
            guard !files.isEmpty else { return [:] }
            let paths = files.flatMap { [$0.originalPath, $0.path].compactMap { $0 } }
            let result = try await pathLimitedDiff(paths, in: source, arguments: Self.diffArguments(fullFile: false, ignoringWhitespace: ignoringWhitespace))
            let wanted = Set(files.map(\.path))
            for diff in DiffParser.parse(result.stdout, ignoringWhitespace: ignoringWhitespace) where wanted.contains(diff.path) { found[diff.path] = diff }
        }
        return found
    }

    /// What one side of a conflict changed against the merge base, over the whole file: `git diff :1:<path> :2:<path>` (or `:3:` for theirs). Nil when the stages are equal.
    public func diff(ofConflict path: String, side: ConflictSide) async throws -> FileDiff? {
        let number = side == .ours ? 2 : 3
        let arguments = Self.diffArguments(fullFile: true, ignoringWhitespace: false)
        let result = try await runner.run(["diff"] + arguments + [":1:\(path)", ":\(number):\(path)"])
        return DiffParser.parse(result.stdout).first
    }

    /// The working tree file of an unmerged path against ours, over the whole file. Nil when they are equal.
    public func diffAgainstOurs(ofConflict path: String) async throws -> FileDiff? {
        let arguments = Self.diffArguments(fullFile: true, ignoringWhitespace: false)
        let result = try await runner.run(["diff"] + arguments + [":2:\(path)", "--", path])
        return DiffParser.parse(result.stdout).first
    }

    private static func diffArguments(fullFile: Bool, ignoringWhitespace: Bool) -> [String] {
        var machineDiff = MachineDiff(.patch)
        machineDiff.textconv = true
        // git takes the context length as a C int.
        if fullFile { machineDiff.context = Int32.max }
        machineDiff.ignoresWhitespace = ignoringWhitespace
        return machineDiff.arguments
    }

    /// A file against nothing, which shows it as entirely added. git exits with 1 because the two differ.
    func untrackedDiff(_ path: String, arguments: [String]) async throws -> GitCommandResult {
        try await runner.run(["diff", "--no-index"] + arguments + ["--", "/dev/null", path], accepting: [0, 1])
    }

    /// The diff of the sources that one git call reads for any number of paths.
    func pathLimitedDiff(_ paths: [String], in source: DiffSource, arguments: [String]) async throws -> GitCommandResult {
        switch source {
        case .commit(let commit, let base):
            let (command, revisions) = commit.diffCommand(against: base)
            return try await runner.run(command + arguments + revisions.map(\.rawValue) + ["--"] + paths)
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
            let handle = FileHandle(forReadingAtPath: url(of: relativePath).path)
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
        let hasHead = try await existingCommit(.head) != nil
        _ = try await runner.runWrite(hasHead ? ["restore", "--staged", "--"] + paths : ["rm", "--cached", "-q", "--"] + paths)
    }

    /// Stages one hunk of an unstaged or untracked file, takes one of a staged file out of the index, or reverts one of an unstaged file in the working tree (the one hunk of an untracked file deletes it). Whitespace changes the diff left out stay where they are.
    public func apply(_ hunk: DiffHunk, of file: FileDiff, _ direction: PatchDirection) async throws {
        let applicable = try await matchingContext(of: [hunk], in: file, to: direction)
        _ = try await runner.runWrite(direction.applyArguments, stdin: file.rawHeader + applicable[0].rawPatch)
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
