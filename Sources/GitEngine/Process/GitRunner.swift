import Foundation
import System
import os
import Synchronization

/// Runs the native `git` binary for one repository.
///
/// Reads may run concurrently. Writes, and reads that git may turn into an index write, are serialized per working tree through `IndexLockQueue`. Every invocation gets
/// `GIT_TERMINAL_PROMPT=0` and neutralizing `-c` options so user configuration cannot change the
/// machine-readable output formats the parsers rely on.
public actor GitRunner {
    public nonisolated let gitPath: FilePath
    public nonisolated let repositoryPath: FilePath

    /// Commands that are not allowed to prompt and must not take optional locks.
    public static let readEnvironment: [String: String] = [
        "GIT_TERMINAL_PROMPT": "0",
        "GIT_OPTIONAL_LOCKS": "0",
        "LC_ALL": "C",
    ]
    public static let writeEnvironment: [String: String] = [
        "GIT_TERMINAL_PROMPT": "0",
        "LC_ALL": "C",
    ]
    /// Prepended to every argument list. They neutralize user settings that change output the parsers read and have no command-line option of their own;
    /// diff reads spell out the rest through `MachineDiff`. Settings that shape what git does (hooks, credentials, merge and rebase behaviour) stay the user's.
    public static let baseArguments: [String] = [
        "-c", "core.quotepath=off",
        // `color.<command>=always` overrides `color.ui`.
        "-c", "color.ui=never",
        "-c", "color.diff=never",
        "-c", "color.status=never",
        "-c", "color.branch=never",
        "-c", "color.showBranch=never",
        "-c", "color.grep=never",
        // Push, fetch and remote messages are read for rejections and failures.
        "-c", "color.push=never",
        "-c", "color.transport=never",
        "-c", "color.remote=never",
        "-c", "color.advice=never",
        "-c", "log.showSignature=false",
        // With exactly one path `log` would follow renames and list other commits.
        "-c", "log.follow=false",
        // Parsers read commit messages as UTF-8, whatever encoding the user reads them in.
        "-c", "i18n.logOutputEncoding=UTF-8",
        // Would print empty context lines without their leading space.
        "-c", "diff.suppressBlankEmpty=false",
    ]

    public static let commandLogCapacity = 500

    private var log: [GitCommandLogEntry] = []
    /// Shared with every other runner of the same working tree, so that a second tab or a view model that just moved to another worktree cannot write next to this one.
    private nonisolated let indexQueue: IndexLockQueue

    public init(repositoryPath: FilePath, gitPath: FilePath = GitRunner.defaultGitPath()) {
        self.repositoryPath = repositoryPath
        self.gitPath = gitPath
        self.indexQueue = IndexLockQueue.shared(for: repositoryPath)
    }

    /// Resolves `git` from `GIT_BONSAI_GIT`, then `preferred`, the binary the app's user chose, then `automaticGitPath()`; an empty `preferred` counts as none.
    public static func defaultGitPath(preferring preferred: FilePath? = nil) -> FilePath {
        if let override = ProcessInfo.processInfo.environment["GIT_BONSAI_GIT"], !override.isEmpty {
            return FilePath(override)
        }
        if let preferred, !preferred.isEmpty {
            return preferred
        }
        return FilePath(automaticGitPath())
    }

    /// The first git in the common Homebrew and Xcode locations, which is what an empty preference means.
    public static func automaticGitPath() -> String {
        let candidates = ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/usr/bin/git"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/git"
    }

    /// The version of the git binary at `gitPath`, from `git --version`.
    public static func version(ofGitAt gitPath: FilePath) async throws -> GitVersion {
        let result = try await GitRunner(repositoryPath: FilePath(NSTemporaryDirectory()), gitPath: gitPath).run(["--version"])
        guard let version = GitVersion(versionOutput: result.stdoutString) else {
            throw GitError(arguments: result.arguments, exitCode: result.exitCode, stderr: result.stderr.isEmpty ? result.stdoutString : result.stderr)
        }
        // The Git settings ask again, so what they show and what the engine decides by stay the same after an update of git.
        versions.withLock { $0[gitPath] = version }
        return version
    }

    /// The version of the git binary at `gitPath`, read once per binary; nil when git cannot tell.
    static func cachedVersion(ofGitAt gitPath: FilePath) async -> GitVersion? {
        if let known = versions.withLock({ $0[gitPath] }) { return known }
        return try? await version(ofGitAt: gitPath)
    }

    private static let versions = Mutex<[FilePath: GitVersion]>([:])

    /// Runs a read-only command to completion. Throws `GitError` on an exit code outside `accepting`;
    /// `git diff --no-index` for instance exits with 1 when the files differ. `stdin` feeds filters such as `git patch-id`.
    public func run(_ arguments: [String], environment: [String: String] = [:], accepting exitCodes: Set<Int32> = [0], stdin: Data? = nil) async throws -> GitCommandResult {
        let startedAt = Date()
        let result = try await execute(arguments, environment: Self.readEnvironment.merging(environment) { $1 }, stdin: stdin)
        record(result, startedAt: startedAt)
        guard exitCodes.contains(result.exitCode) else {
            throw GitError(arguments: arguments, exitCode: result.exitCode, stderr: result.stderr)
        }
        return result
    }

    /// Runs a read-only command that compares the working tree with the index, such as `git diff` without `--cached` or `git status`.
    /// git rewrites the index under `index.lock` when it finds stale stat information, so these reads wait for writes and writes wait for them.
    /// They take the optional lock: `status` then keeps the refreshed stat information and the untracked cache, without which every status on a large working tree hashes files and scans every folder again.
    public func runRefreshingIndex(_ arguments: [String], accepting exitCodes: Set<Int32> = [0]) async throws -> GitCommandResult {
        let environment = Self.writeEnvironment
        let startedAt = Date()
        let path = repositoryPath
        let result = try await indexQueue.enqueue {
            // Refreshing stale stat information rewrites the index, which the file watcher must not take for an outside change; other files changing meanwhile still count.
            WriteActivity.began(path, .indexRefresh)
            defer { WriteActivity.ended(path, .indexRefresh) }
            return try await self.execute(arguments, environment: environment, stdin: nil)
        }
        record(result, startedAt: startedAt)
        guard exitCodes.contains(result.exitCode) else {
            throw GitError(arguments: arguments, exitCode: result.exitCode, stderr: result.stderr)
        }
        return result
    }

    /// Runs a mutating command. Write commands on one working tree never overlap each other, whichever runner starts them.
    public func runWrite(_ arguments: [String], environment: [String: String] = [:], stdin: Data? = nil) async throws -> GitCommandResult {
        let mergedEnvironment = Self.writeEnvironment.merging(environment) { $1 }
        let startedAt = Date()
        let path = repositoryPath
        let result = try await indexQueue.enqueue {
            WriteActivity.began(path)
            defer { WriteActivity.ended(path) }
            return try await self.execute(arguments, environment: mergedEnvironment, stdin: stdin)
        }
        record(result, startedAt: startedAt)
        guard result.exitCode == 0 else {
            // Some commands, `git stash pop` with a conflict among them, explain the failure only on stdout.
            let message = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? result.stdoutString : result.stderr
            throw GitError(arguments: arguments, exitCode: result.exitCode, stderr: message)
        }
        return result
    }

    /// Runs a mutating command that changes refs or the remote but never the index or the working tree, such as `git fetch`, `git push` or `git tag`.
    /// It does not wait in the working tree's write queue, so a slow remote cannot hold up staging; the file watcher still takes its ref changes for the app's own.
    public func runWithoutIndex(_ arguments: [String], environment: [String: String] = [:], onStderr: (@Sendable (Data) -> Void)? = nil) async throws -> GitCommandResult {
        let startedAt = Date()
        let path = repositoryPath
        WriteActivity.began(path)
        defer { WriteActivity.ended(path) }
        let result = try await execute(arguments, environment: Self.writeEnvironment.merging(environment) { $1 }, stdin: nil, onStderr: onStderr)
        record(result, startedAt: startedAt)
        guard result.exitCode == 0 else { throw GitError(arguments: arguments, exitCode: result.exitCode, stderr: result.stderr) }
        return result
    }

    /// Runs a command that creates its own repository, such as `git clone`, outside of any write queue; `onStderr` sees git's progress as it arrives.
    public func runCreating(_ arguments: [String], onStderr: @escaping @Sendable (Data) -> Void) async throws -> GitCommandResult {
        let startedAt = Date()
        let result = try await execute(arguments, environment: Self.writeEnvironment, stdin: nil, onStderr: onStderr)
        record(result, startedAt: startedAt)
        guard result.exitCode == 0 else { throw GitError(arguments: arguments, exitCode: result.exitCode, stderr: result.stderr) }
        return result
    }

    /// Streams stdout chunks of a read-only command as they arrive. The stream finishes with
    /// `GitError` when git exits non-zero, and cancelling the consuming task terminates git.
    public nonisolated func stream(_ arguments: [String], environment: [String: String] = [:]) -> AsyncThrowingStream<Data, Error> {
        let execution = ProcessExecution(
            gitPath: gitPath,
            arguments: Self.baseArguments + arguments,
            environment: Self.readEnvironment.merging(environment) { $1 },
            directory: repositoryPath,
            stdin: nil
        )
        let startedAt = Date()
        return AsyncThrowingStream { continuation in
            continuation.onTermination = { _ in execution.terminate() }
            Task {
                do {
                    let outcome = try await execution.run { chunk in continuation.yield(chunk) }
                    let result = GitCommandResult(arguments: arguments, stdout: Data(), stderr: outcome.stderr, exitCode: outcome.exitCode, duration: outcome.duration)
                    await self.record(result, startedAt: startedAt)
                    if outcome.exitCode == 0 {
                        continuation.finish()
                    } else {
                        continuation.finish(throwing: GitError(arguments: arguments, exitCode: outcome.exitCode, stderr: outcome.stderr))
                    }
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    /// Starts a read-only command, like `run`, for a caller that needs the running process before it waits for it, such as the process group of a merge tool. `result()` waits; the returned process must be awaited.
    func start(_ arguments: [String], environment: [String: String] = [:], accepting exitCodes: Set<Int32> = [0]) throws -> GitProcess {
        let execution = ProcessExecution(
            gitPath: gitPath,
            arguments: Self.baseArguments + arguments,
            environment: Self.readEnvironment.merging(environment) { $1 },
            directory: repositoryPath,
            stdin: nil
        )
        let collector = DataCollector()
        let startedAt = Date()
        let group = try execution.start(onStdout: { chunk in collector.append(chunk) })
        return GitProcess(processGroup: group, execution: execution, runner: self, arguments: arguments, accepting: exitCodes, collector: collector, startedAt: startedAt)
    }

    /// Most recent invocations, newest last. Capped to a few hundred entries, each keeping at most `commandLogOutputLimit` bytes of stdout and of stderr.
    public var commandLog: [GitCommandLogEntry] { log }

    /// A `cat-file blob` or a full-file diff can be many megabytes; the log keeps only their start.
    public static let commandLogOutputLimit = 16 * 1024

    func record(_ result: GitCommandResult, startedAt: Date) {
        GitCommandTrace.write(result, in: repositoryPath)
        log.append(GitCommandLogEntry(startedAt: startedAt, result: result.truncated(to: Self.commandLogOutputLimit)))
        if log.count > Self.commandLogCapacity {
            log.removeFirst(log.count - Self.commandLogCapacity)
        }
    }

    private func execute(_ arguments: [String], environment: [String: String], stdin: Data?, onStderr: (@Sendable (Data) -> Void)? = nil) async throws -> GitCommandResult {
        let execution = ProcessExecution(
            gitPath: gitPath,
            arguments: Self.baseArguments + arguments,
            environment: environment,
            directory: repositoryPath,
            stdin: stdin
        )
        let collector = DataCollector()
        let outcome = try await execution.run(onStdout: { chunk in collector.append(chunk) }, onStderr: onStderr)
        return GitCommandResult(arguments: arguments, stdout: collector.data, stderr: outcome.stderr, exitCode: outcome.exitCode, duration: outcome.duration)
    }
}

/// Runs the commands that take one working tree's index lock one after another.
/// There is one queue per working tree path for the whole process; linked worktrees have their own index and their own queue.
actor IndexLockQueue {
    private static let queues = Mutex<[FilePath: IndexLockQueue]>([:])

    static func shared(for path: FilePath) -> IndexLockQueue {
        let key = RealPath.of(path)
        return queues.withLock { queues in
            if let queue = queues[key] { return queue }
            let queue = IndexLockQueue()
            queues[key] = queue
            return queue
        }
    }

    private var busy = false
    /// Callers waiting for the lock, first come first served.
    private var waiting: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    /// Runs `operation` once every earlier one has finished. A caller cancelled while it waits leaves the queue at once with `CancellationError`; its operation never starts.
    func enqueue<Result: Sendable>(_ operation: @Sendable () async throws -> Result) async throws -> Result {
        try await acquire()
        defer { release() }
        try Task.checkCancellation()
        return try await operation()
    }

    private func acquire() async throws {
        guard busy else {
            busy = true
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiting.append((id, continuation))
                }
            }
        } onCancel: {
            Task { await self.leave(id) }
        }
    }

    private func leave(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    /// Hands the lock straight to the next caller, so `busy` stays set.
    private func release() {
        if waiting.isEmpty {
            busy = false
        } else {
            waiting.removeFirst().continuation.resume()
        }
    }
}
