import Foundation
import System

/// One working tree of a repository with its own HEAD and index, as `git worktree list` names it. Commands that read or change HEAD, the index or the files run on a worktree; everything all worktrees share runs on its `repository`.
/// The listed state (`head`, the flags) is what the last listing read; operations always ask git afresh. A worktree opened by path before any listing has none of it.
public struct Worktree: Sendable, Identifiable {
    /// What the worktree has checked out.
    public enum Head: Sendable, Hashable {
        /// A branch, at `commit`; nil while the branch has no commit yet.
        case branch(Ref, at: ObjectName?)
        case detached(ObjectName)

        public var branch: Ref? {
            if case .branch(let branch, _) = self { branch } else { nil }
        }

        public var commit: ObjectName? {
            switch self {
            case .branch(_, let commit): commit
            case .detached(let commit): commit
            }
        }

        /// The branch while one is checked out, else the commit.
        public var revision: Revision {
            switch self {
            case .branch(let branch, _): branch.revision
            case .detached(let commit): commit.revision
            }
        }
    }

    public var id: FilePath { path }
    public let path: FilePath
    /// Nil for a bare repository's entry and for a worktree opened by path that was never listed.
    public let head: Head?
    public let isMain: Bool
    public let isBare: Bool
    public let isLocked: Bool
    public let lockReason: String?
    public let isPrunable: Bool
    /// The repository every worktree of it shares.
    public let repository: Repository
    /// Runs git inside this working tree; shared with every other value of the same path.
    let runner: GitRunner

    public init(path: FilePath, head: Head?, isMain: Bool, isBare: Bool = false, isLocked: Bool = false, lockReason: String? = nil, isPrunable: Bool = false, repository: Repository) {
        self.path = path
        self.head = head
        self.isMain = isMain
        self.isBare = isBare
        self.isLocked = isLocked
        self.lockReason = lockReason
        self.isPrunable = isPrunable
        self.repository = repository
        runner = repository.runner(for: path)
    }

    /// The worktree that contains `path`, which may be any folder inside it, with the repository it belongs to: `git rev-parse --show-toplevel --git-common-dir`. Throws `GitError` when the folder is not inside a repository.
    /// It knows nothing of the worktree list yet: `head` is nil and `isMain` false until a listing reads them.
    public static func open(containing path: FilePath, gitPath: FilePath = GitRunner.defaultGitPath()) async throws -> Worktree {
        let arguments = ["rev-parse", "--path-format=absolute", "--show-toplevel", "--git-common-dir"]
        let result = try await GitRunner(repositoryPath: path, gitPath: gitPath).run(arguments)
        guard let (root, commonDirectory) = parseLocation(result.stdout) else { throw GitError(arguments: arguments, exitCode: 0, stderr: "unexpected output: \(result.stdoutString)") }
        return Worktree(path: root, head: nil, isMain: false, repository: Repository(commonDirectory: commonDirectory, gitPath: gitPath))
    }

    static func parseLocation(_ data: Data) -> (root: FilePath, commonDirectory: FilePath)? {
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count >= 2, !lines[0].isEmpty, !lines[1].isEmpty else { return nil }
        return (FilePath(String(lines[0])), FilePath(String(lines[1])))
    }

    public var headSHA: ObjectName? { head?.commit }
    public var branch: Ref? { head?.branch }
    public var isDetached: Bool { if case .detached = head { true } else { false } }
    public var branchName: String? { branch?.branchName }

    /// The git binary it runs.
    public var gitPath: FilePath { runner.gitPath }

    /// The git calls run in this worktree, newest last.
    public var commandLog: [GitCommandLogEntry] {
        get async { await runner.commandLog }
    }
}

/// Worktrees compare by what was listed; the repository they belong to is no part of it.
extension Worktree: Hashable {
    public static func == (lhs: Worktree, rhs: Worktree) -> Bool {
        lhs.path == rhs.path && lhs.head == rhs.head && lhs.isMain == rhs.isMain && lhs.isBare == rhs.isBare && lhs.isLocked == rhs.isLocked && lhs.lockReason == rhs.lockReason && lhs.isPrunable == rhs.isPrunable
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(path)
        hasher.combine(head)
    }
}
