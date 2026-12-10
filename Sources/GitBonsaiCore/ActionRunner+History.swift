import GitEngine

@MainActor
package protocol HistoryOperationDelegate: UseCaseDelegate {
    func historyOperationDidSkip(_ report: OperationReport)
}

extension ActionRunner {
    /// A stopped history edit may already have changed HEAD. Report skipped commits after the refresh, including on failure.
    func runHistoryOperation(note: String, published: PublishedRewrite? = nil, failed: @escaping FailureHandler, skipped: @escaping (OperationReport) -> Void, completed: ((OperationReport?) -> Void)? = nil, finished: ((UseCaseOutcome) -> Void)? = nil, _ operation: @escaping @Sendable (Worktree) async throws -> OperationReport?) {
        let run = OperationRun()
        let reportFailure: FailureHandler = { failure in
            if let report = run.failureReport { skipped(report) }
            failed(failure)
        }
        runHistoryWrite(note: note, published: published, failed: reportFailure, then: {
            defer { run.outcome = nil }
            guard case .success(let report)? = run.outcome else { return }
            if let completed { completed(report) } else if let report { skipped(report) }
        }, finished: finished) { worktree in
            do {
                let report = try await operation(worktree)
                await run.end(.success(report))
            } catch {
                await run.end(.failure(error))
                throw error
            }
        }
    }

    func runHistoryWrite(note: String, published: PublishedRewrite? = nil, undo: UndoScope? = .head, failed: @escaping FailureHandler, then: (() -> Void)? = nil, finished: ((UseCaseOutcome) -> Void)? = nil, _ operation: @escaping @Sendable (Worktree) async throws -> Void) {
        run(failed: failed, note: note, status: StatusLine.Command(line: note, published: published), focus: .followHead, failureFocus: .followHead, undo: undo, then: then, finished: finished, operation)
    }
}

/// Keeps the last Git result through the refresh and any retry with local changes stashed.
@MainActor
private final class OperationRun {
    var outcome: Result<OperationReport?, Error>?

    /// What a failed run left out before it failed, read from git's output.
    var failureReport: OperationReport? {
        guard case .failure(let error)? = outcome else { return nil }
        return (error as? GitError).map { OperationReport(output: $0.stderr) }
    }

    func end(_ outcome: Result<OperationReport?, Error>) {
        self.outcome = outcome
    }
}
