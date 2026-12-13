import GitEngine
import Hosting

/// The current worktree and the queue shared by actions in one tab. Its loader reads the repository again after writes.
@MainActor
package final class RepositoryContext {
    package let state: RepositoryState
    let writes = WriteQueue()
    var undoOffer: UndoHistory.Offer?
    weak var loader: RepositoryLoader?

    var runner: ActionRunner { ActionRunner(context: self) }
    package var repository: Repository { state.repository }
    package var worktree: Worktree { state.worktree }

    package init(worktree: Worktree, historyOrder: HistoryOrder, pullRequests: (any PullRequestSource)? = nil) {
        state = RepositoryState(worktree: worktree, order: historyOrder, pullRequests: pullRequests)
    }

    package func write<T>(undo scope: UndoScope? = nil, operation: String, _ body: () async throws -> T) async throws -> T {
        let start = ContinuousClock.now
        Log.useCase.info("start \(Log.subcommand(of: operation), privacy: .public) \(operation, privacy: .private) in \(self.worktree.path.string, privacy: .private)")
        do {
            let value = try await writes.run(undo: scope, in: worktree, operation: operation, offer: { undoOffer = $0 }, body)
            Log.useCase.info("succeeded \(Log.subcommand(of: operation), privacy: .public) \(operation, privacy: .private) in \(start.duration(to: .now), privacy: .public)")
            return value
        } catch is CancellationError {
            Log.useCase.info("cancelled \(Log.subcommand(of: operation), privacy: .public) \(operation, privacy: .private) after \(start.duration(to: .now), privacy: .public)")
            throw CancellationError()
        } catch {
            Log.useCase.error("failed \(Log.subcommand(of: operation), privacy: .public) \(operation, privacy: .private) after \(start.duration(to: .now), privacy: .public): \(Log.kind(of: error), privacy: .public) \(String(describing: error), privacy: .private)")
            throw error
        }
    }

    func setNotes(_ notes: [StatusLine.Note]) {
        loader?.setNotes(notes)
    }

    func refresh(notes: [StatusLine.Note] = [], focus: HistoryFocusBehavior = .keepSelection) async {
        await loader?.refresh(notes: notes, focus: focus)
    }

    /// The refresh runs outside the cancelled task so its Git reads can finish.
    func refreshAfterCancel(_ commandLine: String, focus: HistoryFocusBehavior = .keepSelection) async {
        await Task { await refresh(notes: [.cancelled(commandLine)], focus: focus) }.value
    }
}
