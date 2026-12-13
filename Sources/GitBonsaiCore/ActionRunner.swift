import Foundation
import GitEngine

/// The usual way an action writes: through the tab's write gate, then a refresh; a failure goes to `failed`, which tells the user. A stop on conflicts and local changes in the way arrive there as such, the latter with a way to run again with them stashed.
/// A use case whose write returns more than success or failure calls `RepositoryContext.write` itself.
@MainActor
package struct ActionRunner {
    /// How a write through the runner did not go through, for whoever tells the user.
    package enum Failure {
        /// git refused or failed. `retryStashed` is set when local changes were in the way: it runs the command again with them set aside and brought back afterwards.
        case failed(Error, retryStashed: StashedRetry?)
        /// The command stopped on conflicts in `files`, empty when they could not be read. The operation is nil when git has no operation in progress.
        case stoppedOnConflicts(OperationProgress.Kind?, files: [String])
    }

    /// Runs a refused command again with the local changes stashed; whoever offers it hears through `leftInStash` when they do not come back cleanly.
    package typealias StashedRetry = @MainActor (_ leftInStash: @escaping @MainActor (ChangesLeftInStash) -> Void) -> Void

    typealias FailureHandler = @MainActor (Failure) -> Void

    let context: RepositoryContext
    /// The tab is refreshed after a failure too: a conflicting apply or pop has changed the working tree.
    /// `focus` is the history's selection after a successful run, `failureFocus` after a failed one: an operation that moved HEAD before it failed follows it. `undo` names what a local operation may move, so the status line can offer to undo it. `finished` hears how the run ended, after the refresh and `then`.
    func run(failed: @escaping FailureHandler, note: String, status: StatusLine.Command? = nil, focus: HistoryFocusBehavior = .keepSelection, failureFocus: HistoryFocusBehavior = .keepSelection, undo: UndoScope? = nil, then: (() -> Void)? = nil, finished: ((UseCaseOutcome) -> Void)? = nil, _ operation: @escaping @Sendable (Worktree) async throws -> Void) {
        Task {
            let error = await perform(failed: failed, note: note, status: status, focus: focus, failureFocus: failureFocus, undo: undo, then: then, operation)
            then?()
            finished?(error == nil ? .succeeded : .failed)
        }
    }

    /// `run` for a caller that waits for the outcome: returns the error so it can offer a way out, such as force; without `failed`, telling the user is left to that caller.
    /// `then` runs after a retry with the changes stashed, which ends after this call.
    @discardableResult
    func perform(failed: FailureHandler?, note: String, status: StatusLine.Command? = nil, focus: HistoryFocusBehavior = .keepSelection, failureFocus: HistoryFocusBehavior = .keepSelection, undo: UndoScope? = nil, then: (() -> Void)? = nil, _ operation: @escaping @Sendable (Worktree) async throws -> Void) async -> Error? {
        let worktree = context.worktree
        do {
            try await context.write(undo: undo, operation: note) { try await operation(worktree) }
            await context.refresh(notes: status?.notes ?? [.command(note)], focus: focus)
            return nil
        } catch {
            await context.refresh(notes: [], focus: failureFocus)
            if let failed { failed(await failure(error, failed: failed, note: note, status: status, undo: undo, then: then, in: worktree, operation)) }
            return error
        }
    }

    private func failure(_ error: Error, failed: @escaping FailureHandler, note: String, status: StatusLine.Command?, undo: UndoScope?, then: (() -> Void)?, in worktree: Worktree, _ operation: @escaping @Sendable (Worktree) async throws -> Void) async -> Failure {
        guard let gitError = error as? GitError else { return .failed(error, retryStashed: nil) }
        if gitError.stoppedOnConflict {
            let operationInProgress = await worktree.operationInProgress()
            return .stoppedOnConflicts(operationInProgress?.kind, files: await Self.conflictedFiles(in: worktree))
        }
        let retry = gitError.isBlockedByLocalChanges ? retryStashed(failed: failed, note: note, status: status, undo: undo, then: then, operation) : nil
        return .failed(gitError, retryStashed: retry)
    }

    static func conflictedFiles(in worktree: Worktree) async -> [String] {
        (try? await worktree.status())?.conflicted.map(\.path) ?? []
    }

    /// Runs a write that git may refuse for a reason the user can override, such as an unmerged branch or a worktree with changes: on that refusal it asks `shouldForce`, then runs the forced variant.
    /// Any other failure goes to `failed`. A refusal the user does not override ends `.declined`.
    @discardableResult
    func performOrForce(failed: @escaping FailureHandler, note: String, forcedNote: String, undo: UndoScope? = nil, refusedBecause refusal: GitError.Kind, shouldForce: () async -> Bool, _ operation: @escaping @Sendable (Worktree, _ force: Bool) async throws -> Void) async -> UseCaseOutcome {
        let worktree = context.worktree
        let unforced: @Sendable (Worktree) async throws -> Void = { try await operation($0, false) }
        guard let error = await perform(failed: nil, note: note, undo: undo, unforced) else { return .succeeded }
        guard (error as? GitError)?.kind == refusal else {
            failed(await failure(error, failed: failed, note: note, status: nil, undo: undo, then: nil, in: worktree, unforced))
            return .failed
        }
        guard await shouldForce() else {
            Log.useCase.info("declined forcing \(forcedNote, privacy: .private)")
            return .declined
        }
        return await perform(failed: failed, note: forcedNote, undo: undo) { try await operation($0, true) } == nil ? .succeeded : .failed
    }
}
