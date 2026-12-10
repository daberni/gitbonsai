import GitEngine

extension ActionRunner {
    /// Runs the operation again with the local changes set aside. If they do not come back cleanly, `leftInStash` hears that they stay in the stash; if the operation stops on conflicts itself, they wait in the stash.
    func retryStashed(failed: @escaping FailureHandler, note: String, status: StatusLine.Command?, undo: UndoScope?, then: (() -> Void)?, _ operation: @escaping @Sendable (Worktree) async throws -> Void) -> StashedRetry {
        let message = "GitBonsai: before \(note)"
        var retried = status ?? StatusLine.Command(line: note)
        retried.stashed = true
        return { leftInStash in
            run(failed: failed, note: note, status: retried, undo: undo, then: then) { worktree in
                do {
                    let left = try await Self.withStashedChanges(in: worktree, message: message) { try await operation(worktree) }.left
                    if let left { await leftInStash(left) }
                } catch let both as StashedOperationFailure {
                    await leftInStash(both.left)
                    throw both.operationError
                }
            }
        }
    }

    /// Runs `body` with the local changes stashed under `message` and brings them back afterwards, also when `body` failed; `left` is set when they stay in the stash instead.
    /// An operation that stopped keeps the stash until it ends.
    nonisolated static func withStashedChanges<Value: Sendable>(in worktree: Worktree, message: String, _ body: @Sendable () async throws -> Value) async throws -> (result: Value, left: ChangesLeftInStash?) {
        guard let stash = try await worktree.stashLocalChanges(message: message) else {
            return (try await body(), nil)
        }

        let outcome: Result<Value, Error>
        do {
            outcome = .success(try await body())
        } catch {
            guard await worktree.operationInProgress() == nil else { throw error }
            outcome = .failure(error)
        }

        var left: ChangesLeftInStash?
        do {
            let conflicts = try await worktree.restoreStash(stash)
            if !conflicts.isEmpty { left = ChangesLeftInStash(stash: message, worktree: worktree, conflictedPaths: conflicts, restoreError: nil) }
        } catch {
            left = ChangesLeftInStash(stash: message, worktree: worktree, conflictedPaths: [], restoreError: error)
        }
        if case .failure(let error) = outcome, let left { throw StashedOperationFailure(operationError: error, left: left) }
        return (try outcome.get(), left)
    }
}
