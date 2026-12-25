import Foundation
import Synchronization
import System

/// A repository with what all its worktrees share: refs, tags, remotes, the stash list, configuration and the worktree list. Every git call and parse of the engine goes through it or through one of its `Worktree`s.
/// Its commands never read `HEAD`, which names no particular worktree's checkout here; commands about HEAD, the index or the files belong to a `Worktree`.
public final class Repository: Sendable {
    /// The directory git keeps the repository in, shared by all its worktrees.
    public let commonDirectory: FilePath
    /// Only the engine runs git; the app reaches it through the repository's operations.
    let runner: GitRunner
    private let runners: Mutex<[FilePath: GitRunner]>
    private let objectReaders = Mutex<[FilePath: ObjectReader]>([:])

    public init(commonDirectory: FilePath, gitPath: FilePath = GitRunner.defaultGitPath()) {
        self.commonDirectory = commonDirectory
        let place = Self.place(of: commonDirectory)
        let runner = GitRunner(repositoryPath: place, gitPath: gitPath)
        self.runner = runner
        runners = Mutex(place == commonDirectory ? [:] : [place: runner])
    }

    /// Where repository-wide commands run: the main worktree's folder, as from a terminal, so relative remote URLs and hooks behave as they do there; the common directory of a bare repository.
    /// The commands never read `HEAD`, which in either place is the main worktree's and no other's.
    private static func place(of commonDirectory: FilePath) -> FilePath {
        commonDirectory.lastComponent?.string == ".git" ? commonDirectory.removingLastComponent() : commonDirectory
    }

    /// The main worktree, where repository-wide commands run; the common directory of a bare repository.
    public var mainWorktreePath: FilePath { Self.place(of: commonDirectory) }

    /// The git binary this repository runs.
    public var gitPath: FilePath { runner.gitPath }

    /// The git calls run on the repository itself, newest last.
    public var commandLog: [GitCommandLogEntry] {
        get async { await runner.commandLog }
    }

    /// The one runner of the working tree at `path`, so its command log and write queue are shared by every `Worktree` value of it.
    func runner(for path: FilePath) -> GitRunner {
        runners.withLock { runners in
            if let runner = runners[path] { return runner }
            let runner = GitRunner(repositoryPath: path, gitPath: gitPath)
            runners[path] = runner
            return runner
        }
    }

    /// The one object reader of the working tree at `path`: `HEAD:<path>` and `:<path>` name another worktree's objects elsewhere.
    func objectReader(for path: FilePath) -> ObjectReader {
        let runner = runner(for: path)
        return objectReaders.withLock { readers in
            if let reader = readers[path] { return reader }
            let reader = ObjectReader(runner: runner)
            readers[path] = reader
            return reader
        }
    }

    /// Ends the processes that stay ready to read objects, for a repository no longer shown; a later read starts one again.
    public func endObjectReaders() {
        let readers = objectReaders.withLock { Array($0.values) }
        for reader in readers { Task { await reader.stop() } }
    }

    /// The folder of the main worktree, whichever worktree is shown. A submodule keeps its repository under the superproject's `.git/modules` and is named by that directory.
    public var name: String {
        Self.place(of: commonDirectory).lastComponent?.string ?? commonDirectory.string
    }

    /// Branches, remote-tracking branches and tags of commits, in one read. Tools keep snapshots under their own namespaces (`refs/codex/…`, `refs/jj/…`); those are no labels.
    public func refListing() async throws -> RefListing {
        async let configured = remotes()
        let result = try await runner.run(["for-each-ref", RefsParser.formatArgument, "refs/heads", "refs/remotes", "refs/tags"])
        return RefsParser.parse(result.stdout, remotes: try await configured)
    }

    public func worktrees() async throws -> [Worktree] {
        let result = try await runner.run(["worktree", "list", "--porcelain", "-z"])
        return try WorktreeParser.parse(result.stdout, repository: self)
    }
}
