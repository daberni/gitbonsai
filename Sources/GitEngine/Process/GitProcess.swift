import Foundation
import Synchronization
import os

/// A git command that `GitRunner.start` started and that runs until `result()` sees it exit.
public final class GitProcess: Sendable {
    /// The process group of git and everything it starts.
    public let processGroup: pid_t
    private let execution: ProcessExecution
    private let runner: GitRunner
    private let arguments: [String]
    private let acceptedExitCodes: Set<Int32>
    private let collector: DataCollector
    private let startedAt: Date
    private let awaited = Mutex(false)

    init(processGroup: pid_t, execution: ProcessExecution, runner: GitRunner, arguments: [String], accepting exitCodes: Set<Int32>, collector: DataCollector, startedAt: Date) {
        self.processGroup = processGroup
        self.execution = execution
        self.runner = runner
        self.arguments = arguments
        self.acceptedExitCodes = exitCodes
        self.collector = collector
        self.startedAt = startedAt
    }

    /// Waits for git to exit; throws `GitError` on an exit code outside the accepted ones. Cancelling the waiting task terminates git.
    public func result() async throws -> GitCommandResult {
        awaited.withLock { $0 = true }
        let outcome = try await execution.outcome()
        let result = GitCommandResult(arguments: arguments, stdout: collector.data, stderr: outcome.stderr, exitCode: outcome.exitCode, duration: outcome.duration)
        await runner.record(result, startedAt: startedAt)
        guard acceptedExitCodes.contains(result.exitCode) else { throw GitError(arguments: arguments, exitCode: result.exitCode, stderr: result.stderr) }
        return result
    }

    /// A process nobody waits for would run on unseen; it is stopped instead.
    deinit {
        if !awaited.withLock({ $0 }) { execution.terminate() }
    }
}
