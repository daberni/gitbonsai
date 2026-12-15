import Foundation

/// The files a restore takes from one commit.
public struct RestoreSource: Sendable, Equatable {
    public let revision: ObjectName
    public var paths: [String]
}

extension Worktree {
    // MARK: Restoring a commit's files

    /// Where a restore of `paths` as they are in `commit` reads each file: the commit itself, or its first parent for a file the commit deleted, which comes back in the version before the deletion.
    /// Paths with the same source are grouped, in the order they were given.
    public func restoreSources(for paths: [String], of commit: Commit) async throws -> [RestoreSource] {
        var sources: [RestoreSource] = []
        for path in paths {
            let revision = try await restoreRevision(for: path, of: commit)
            if let index = sources.firstIndex(where: { $0.revision == revision }) {
                sources[index].paths.append(path)
            } else {
                sources.append(RestoreSource(revision: revision, paths: [path]))
            }
        }
        return sources
    }

    /// Writes the files into the working tree, one `git restore` per source; the index stays as it is.
    public func restore(_ sources: [RestoreSource]) async throws {
        for source in sources {
            _ = try await runner.runWrite(["restore", "--source=\(source.revision)", "--worktree", "--"] + source.paths)
        }
    }

    /// True when the working tree or the index holds something at any of `paths` that differs from HEAD, untracked and ignored files included; a restore would overwrite it.
    public func hasLocalChanges(at paths: [String]) async throws -> Bool {
        guard !paths.isEmpty else { return false }
        let result = try await runner.run(["status", "--porcelain=v2", "-z", "--untracked-files=all", "--ignored=matching", "--"] + paths)
        return !result.stdout.isEmpty
    }

    private func restoreRevision(for path: String, of commit: Commit) async throws -> ObjectName {
        if await exists(path, in: commit.id) { return commit.id }
        guard let parent = commit.parents.first, await exists(path, in: parent) else {
            throw GitError(arguments: ["restore", "--source=\(commit.id)", "--", path], exitCode: 1, stderr: "\(path) exists neither in \(commit.shortID) nor in its parent.")
        }
        return parent
    }

    private func exists(_ path: String, in commit: ObjectName) async -> Bool {
        (try? await runner.run(["cat-file", "-e", "\(commit.rawValue):\(path)"])) != nil
    }

    // MARK: Reverting a commit's changes

    /// Undoes what `commit` changed in these files, in the working tree only; the index stays as it is.
    /// Renamed files name their old path too, so the rename itself is undone. Nothing is written when any part of the patch does not apply.
    public func revertChanges(of commit: Commit, paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        let base = try await repository.base(before: commit)
        var options = MachineDiff(.patch)
        options.binary = true
        let patch = try await runner.run(["diff"] + options.arguments + [base.rawValue, commit.id.rawValue, "--"] + paths).stdout
        guard !patch.isEmpty else { return }
        _ = try await runner.runWrite(["apply", "--reverse", "--whitespace=nowarn", "-"], stdin: patch)
    }

    /// Whether git ignores every one of `paths`, relative to the root, by the ignore rules as they are now: `.gitignore` files, `.git/info/exclude` and `core.excludesFile`. A tracked file is never ignored; no paths or a failed check give false.
    public func ignoresAll(_ paths: [String]) async -> Bool {
        let unique = Set(paths)
        guard !unique.isEmpty else { return false }
        let input = Data(unique.map { $0 + "\0" }.joined().utf8)
        guard let result = try? await runner.run(["check-ignore", "--stdin", "-z"], accepting: [0, 1], stdin: input) else { return false }
        return result.stdout.split(separator: 0).count == unique.count
    }
}
