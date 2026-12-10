import Foundation
import GitEngine
import GraphLayout

/// Refreshes the repository snapshot and updates the history rows in place.
extension RepositoryLoader {
    package enum Reconciliation {
        /// The first load or a reload is under way and reads everything anyway.
        case loading
        case done
    }

    /// Brings the tab in line with the repository after changes made outside the app, in a terminal, an editor or another worktree. Local only: it never fetches.
    /// Everything is read again, the time of the last fetch too, since a fetch in a terminal moves it; only reading the log depends on whether a commit is new.
    package func reconcile() async -> Reconciliation {
        if isLoading { return .loading }
        await loadLastFetch()
        await refresh()
        return .done
    }

    /// The one in-place refresh under way, with what it was asked for, so a newer one that supersedes it can take that over.
    struct RunningRefresh {
        let task: Task<Void, Never>
        let focus: HistoryFocusBehavior
        let headBefore: ObjectName?
    }

    /// Refreshes run one at a time: a newer one cancels the running one, whose read may predate the change that asked for the newer one, and only the latest read applies.
    /// A superseded action still gets its focus, as after a checkout the file watcher refreshes too; and every caller returns once the read that applies is shown.
    package func refresh(focus requested: HistoryFocusBehavior = .keepSelection) async {
        guard !isLoading else {
            load(focus: Self.reloadFocus(requested))
            return
        }
        let superseded = runningRefresh
        superseded?.task.cancel()
        let focus = superseded.map { Self.focus(requested, superseding: $0.focus) } ?? requested
        let headBefore = superseded.map(\.headBefore) ?? headSHA
        let task = Task { await read(focus: focus, headBefore: headBefore) }
        runningRefresh = RunningRefresh(task: task, focus: focus, headBefore: headBefore)
        var awaited = task
        await awaited.value
        while let latest = runningRefresh, latest.task != awaited {
            awaited = latest.task
            await awaited.value
        }
        if runningRefresh?.task == awaited { runningRefresh = nil }
    }

    /// A refresh that only keeps the view where it is leaves the superseded one's request standing.
    static func focus(_ requested: HistoryFocusBehavior, superseding running: HistoryFocusBehavior) -> HistoryFocusBehavior {
        switch requested {
        case .keepSelection, .keepPlace: running == .keepPlace ? requested : running
        default: requested
        }
    }

    /// Reads everything into a new snapshot and lets `history` prepare its rows beside the shown ones; both apply together at the end, and the table hears only the difference.
    private func read(focus requested: HistoryFocusBehavior, headBefore: ObjectName?) async {
        let start = ContinuousClock.now
        let interval = Signposts.begin("history.refresh", worktree.path.string)
        defer { interval.end() }
        guard let (read, prepared, progress) = await readWorktree(readForRefresh(in:)), !Task.isCancelled else { return }
        let update: HistoryModel.Update
        switch prepared {
        case .success(let rows): update = rows
        case .failure(let error):
            if !(error is CancellationError) { onActivity?(.logFailed(error)) }
            return
        }
        let previousOperation = operationProgress
        apply(read.snapshot, status: read.status, operationProgress: progress)
        if let refsError = read.refsError { onActivity?(.refsFailed(refsError)) }
        let diff = history.apply(update)
        let focus: HistoryFocusBehavior = switch requested {
        case .followHead: headSHA == headBefore ? .keepSelection : .current
        default: requested
        }
        onChange?(.rowsRebuilt(diff, focus))
        onChange?(.repositoryRead(previousOperation: previousOperation))
        onActivity?(.historyLoaded(refresh: start.duration(to: .now)))
        gatherWorktreeStatuses()
    }

    private func readForRefresh(in worktree: Worktree) async -> (RepositorySnapshot.Read, Result<HistoryModel.Update, Error>, OperationProgress?) {
        async let progress = worktree.operationInProgress()
        let read = await RepositorySnapshot.read(of: worktree, keeping: snapshot, status: status)
        let prepared = await Result { try await history.prepare(snapshot: read.snapshot, status: read.status, in: worktree) }
        return await (read, prepared, progress)
    }

    /// A reload forgets the rows before HEAD is read again, so a selection can follow HEAD only by selecting the current row.
    static func reloadFocus(_ requested: HistoryFocusBehavior) -> HistoryFocusBehavior {
        switch requested {
        case .followHead: .current
        case .followSelectedHead: .keepSelection
        default: requested
        }
    }
}
