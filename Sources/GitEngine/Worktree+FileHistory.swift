import Foundation

extension Worktree {
    /// Streams the commits up to `revision` that changed the file at `path`, newest first, following it through renames. `path` is the file's name in `revision`, or the last one it had there when it was deleted.
    /// A merge is listed when it left the file different from every parent, as after a conflict. git follows one name at a time, so of a file renamed on one of two parallel branches the other branch's commits may be missing.
    /// The list ends where another file with this name was moved away, as git itself runs on into that file's commits; a file that was deleted and came back keeps its older ones.
    /// A repository without commits yields an empty stream.
    public func fileHistory(of path: String, upTo revision: Revision = .head) -> AsyncThrowingStream<FileRevision, Error> {
        let worktree = self
        return AsyncThrowingStream { continuation in
            let task = Task {
                var parser = FileHistoryParser()
                var isNewest = true
                do {
                    if revision == .head, try await worktree.existingCommit(.head) == nil { return continuation.finish() }
                    // `-c` lists merges, which `--follow` leaves out by itself; literal, since `--follow` takes a path with pathspec characters for a pattern.
                    let arguments = ["--literal-pathspecs", "log", "--follow", "-c", "-M", "--name-status", "-z", LogFormat.formatArgument, revision.rawValue, "--", path]
                    for try await chunk in worktree.runner.stream(arguments) {
                        for fileRevision in parser.feed(chunk) {
                            if fileRevision.file.state == .deleted, !isNewest, try await worktree.moves(fileRevision.file.path, in: fileRevision.id) { return continuation.finish() }
                            isNewest = false
                            continuation.yield(fileRevision)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Whether `commit` renamed the file at `path` to something else.
    private func moves(_ path: String, in commit: ObjectName) async throws -> Bool {
        let result = try await runner.run(["diff-tree", "-r", "--no-commit-id", "--diff-filter=R", "-M", "--name-status", "-z", commit.rawValue])
        let tokens = result.stdout.split(separator: 0)
        return stride(from: 1, to: tokens.count, by: 3).contains { String(decoding: tokens[$0], as: UTF8.self) == path }
    }

    /// What the file at `path` in `commit` is called in `HEAD`, or was called last when it is deleted; nil when `commit` is not part of `HEAD`'s history.
    /// Every rename since is followed: that `path` exists today says nothing, since another file may have taken the name after a rename. git finds no rename in a commit that puts another file in the old place at once.
    public func currentPath(of path: String, at commit: ObjectName) async throws -> String? {
        guard try await isAncestor(commit.revision, of: .head) else { return nil }
        let result = try await runner.run(["log", "--reverse", "--topo-order", "--ancestry-path", "--diff-filter=R", "-M", "--format=", "--name-status", "-z", "\(commit.rawValue)..HEAD"])
        // `status NUL old NUL new NUL`, with further NULs between commits.
        let tokens = result.stdout.split(separator: 0)
        return stride(from: 0, to: tokens.count - 2, by: 3).reduce(path) { name, index in
            String(decoding: tokens[index + 1], as: UTF8.self) == name ? String(decoding: tokens[index + 2], as: UTF8.self) : name
        }
    }

    /// The commit that last changed each line of the file at `path`, following it through renames; an empty file has no lines. `blame.ignoreRevsFile` and the other blame settings of the user count.
    public func blame(_ path: String, at target: BlameTarget) async throws -> Blame {
        let arguments = ["blame", "--porcelain"]
        let result = switch target {
        case .commit(let commit): try await runner.run(arguments + [commit.rawValue, "--", path])
        case .workingTree: try await runner.run(arguments + ["--", path])
        }
        return BlameParser.parse(result.stdout)
    }
}
