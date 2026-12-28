import GitEngine
import Hosting

/// The current worktree and the queue shared by actions in one tab. Its loader reads the repository again after writes.
@MainActor
package final class RepositoryContext {
    package let state: RepositoryState
    let writes = WriteQueue()
    var undoOffer: UndoHistory.Offer?
    /// The last write that went through, so its note can name the time it took.
    private var finishedWrite: (operation: String, elapsed: Duration)?
    weak var loader: RepositoryLoader?

    var runner: ActionRunner { ActionRunner(context: self) }
    package var repository: Repository { state.repository }
    package var worktree: Worktree { state.worktree }

    /// The git command under way in this tab. Of several it is the one that runs longest, so a quick write does not take the place of a slow fetch.
    package var runningCommand: RunningCommand? {
        let write = writes.running.flatMap { entry in entry.start.map { RunningCommand(line: entry.operation, start: $0) } }
        return (state.remoteActivity.runningCommands + [write].compactMap { $0 }).min { $0.start < $1.start }
    }

    /// Called when a write starts or the last one ended; `RemoteActivity.onChange` tells the same of fetches, pulls and pushes.
    package var onWriteChange: (() -> Void)? {
        get { writes.onChange }
        set { writes.onChange = newValue }
    }

    package init(worktree: Worktree, historyOrder: HistoryOrder, pullRequests: (any PullRequestSource)? = nil) {
        state = RepositoryState(worktree: worktree, order: historyOrder, pullRequests: pullRequests)
    }

    package func write<T>(undo scope: UndoScope? = nil, operation: String, _ body: () async throws -> T) async throws -> T {
        let start = ContinuousClock.now
        Log.useCase.info("start \(Log.subcommand(of: operation), privacy: .public) \(operation, privacy: .private) in \(self.worktree.path.string, privacy: .private)")
        do {
            let value = try await writes.run(undo: scope, in: worktree, operation: operation, offer: { undoOffer = $0 }, body)
            finishedWrite = (operation, start.duration(to: .now))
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
        await loader?.refresh(notes: notes.map(timed), focus: focus)
    }

    /// The note of the write that just went through says how long that took.
    private func timed(_ note: StatusLine.Note) -> StatusLine.Note {
        guard case .command(let line) = note, let finishedWrite, finishedWrite.operation == line else { return note }
        return .completed(line, elapsed: finishedWrite.elapsed)
    }

    /// The refresh runs outside the cancelled task so its Git reads can finish.
    func refreshAfterCancel(_ commandLine: String, focus: HistoryFocusBehavior = .keepSelection) async {
        await Task { await refresh(notes: [.cancelled(commandLine)], focus: focus) }.value
    }
}
