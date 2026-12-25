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

    /// A write with everything needed to run it again.
    struct Action {
        /// Tells the user; without it that is left to the caller of `perform`.
        var failed: FailureHandler?
        let note: String
        var status: StatusLine.Command?
        /// The history's selection after a successful run.
        var focus = HistoryFocusBehavior.keepSelection
        /// The selection after a failed run: an operation that moved HEAD before it failed follows it.
        var failureFocus = HistoryFocusBehavior.keepSelection
        /// What a local operation may move, so the status line can offer to undo it.
        var undo: UndoScope?
        /// Runs after the refresh, also after that of a retry with the changes stashed.
        var then: (() -> Void)?
        var operation: @Sendable (Worktree) async throws -> Void
    }

    /// The tab is refreshed after a failure too: a conflicting apply or pop has changed the working tree.
    /// The parameters are those of `Action`; `finished` hears how the run ended, after the refresh and `then`.
    func run(failed: @escaping FailureHandler, note: String, status: StatusLine.Command? = nil, focus: HistoryFocusBehavior = .keepSelection, failureFocus: HistoryFocusBehavior = .keepSelection, undo: UndoScope? = nil, then: (() -> Void)? = nil, finished: ((UseCaseOutcome) -> Void)? = nil, _ operation: @escaping @Sendable (Worktree) async throws -> Void) {
        run(Action(failed: failed, note: note, status: status, focus: focus, failureFocus: failureFocus, undo: undo, then: then, operation: operation), finished: finished)
    }

    func run(_ action: Action, finished: ((UseCaseOutcome) -> Void)? = nil) {
        Task {
            let error = await perform(action)
            action.then?()
            finished?(error == nil ? .succeeded : .failed)
        }
    }

    /// `run` for a caller that waits for the outcome: returns the error so it can offer a way out, such as force.
    @discardableResult
    func perform(failed: FailureHandler?, note: String, undo: UndoScope? = nil, _ operation: @escaping @Sendable (Worktree) async throws -> Void) async -> Error? {
        await perform(Action(failed: failed, note: note, undo: undo, operation: operation))
    }

    private func perform(_ action: Action) async -> Error? {
        let worktree = context.worktree
        do {
            try await context.write(undo: action.undo, operation: action.note) { try await action.operation(worktree) }
            await context.refresh(notes: action.status?.notes ?? [.command(action.note)], focus: action.focus)
            return nil
        } catch {
            await context.refresh(notes: [], focus: action.failureFocus)
            if let failed = action.failed { failed(await failure(error, of: action, in: worktree)) }
            return error
        }
    }

    private func failure(_ error: Error, of action: Action, in worktree: Worktree) async -> Failure {
        guard let gitError = error as? GitError else { return .failed(error, retryStashed: nil) }
        if gitError.stoppedOnConflict {
            let operationInProgress = await worktree.operationInProgress()
            return .stoppedOnConflicts(operationInProgress?.kind, files: await Self.conflictedFiles(in: worktree))
        }
        return .failed(gitError, retryStashed: gitError.isBlockedByLocalChanges ? retryStashed(action) : nil)
    }

    static func conflictedFiles(in worktree: Worktree) async -> [String] {
        (try? await worktree.status())?.conflicted.map(\.path) ?? []
    }

    /// Runs a write that git may refuse for a reason the user can override, such as an unmerged branch or a worktree with changes: on that refusal it asks `shouldForce`, then runs the forced variant.
    /// Any other failure goes to `failed`. A refusal the user does not override ends `.declined`.
    @discardableResult
    func performOrForce(failed: @escaping FailureHandler, note: String, forcedNote: String, undo: UndoScope? = nil, refusedBecause refusal: GitError.Kind, shouldForce: () async -> Bool, _ operation: @escaping @Sendable (Worktree, _ force: Bool) async throws -> Void) async -> UseCaseOutcome {
        let worktree = context.worktree
        var unforced = Action(note: note, undo: undo) { try await operation($0, false) }
        guard let error = await perform(unforced) else { return .succeeded }
        guard (error as? GitError)?.kind == refusal else {
            unforced.failed = failed
            failed(await failure(error, of: unforced, in: worktree))
            return .failed
        }
        guard await shouldForce() else {
            Log.useCase.info("declined forcing \(forcedNote, privacy: .private)")
            return .declined
        }
        return await perform(failed: failed, note: forcedNote, undo: undo) { try await operation($0, true) } == nil ? .succeeded : .failed
    }
}
