import Foundation
import GitEngine
import GraphLayout

/// Refreshing in place: reading refs, status and the history again and showing only what changed.
extension RepositoryViewModel {
    /// Brings the tab in line with the repository after changes made outside the app, in a terminal, an editor or another worktree. Local only: it never fetches.
    /// Everything is read again, the time of the last fetch too, since a fetch in a terminal moves it; only reading the log depends on whether a commit is new.
    func reconcile() async -> Reconciliation {
        if isLoading { return .loading }
        await loadLastFetch()
        await update()
        return .done
    }

    /// Brings the tab up to date after an action; `note` replaces the previous action's note, nil clears it.
    func refresh(note: String?, focus: HistoryFocusBehavior = .keepSelection) async {
        setNote(note)
        await update(focus: focus)
    }

    /// The one in-place refresh under way, with what it was asked for, so a newer one that supersedes it can take that over.
    struct RunningRefresh {
        let task: Task<Void, Never>
        let focus: HistoryFocusBehavior
        let headBefore: ObjectName?
    }

    /// Refreshes run one at a time: a newer one cancels the running one, whose read may predate the change that asked for the newer one, and only the latest read applies.
    /// A superseded action still gets its focus, as after a checkout the file watcher refreshes too; and every caller returns once the read that applies is shown.
    func update(focus requested: HistoryFocusBehavior = .keepSelection) async {
        guard !isLoading else {
            reload(focus: Self.reloadFocus(requested))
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

    /// Reads everything into a new snapshot and lets `history` prepare its rows beside the shown ones; both apply together at the end, and the table hears only the difference. The status line's note stays as it is.
    private func read(focus requested: HistoryFocusBehavior, headBefore: ObjectName?) async {
        let start = ContinuousClock.now
        let interval = Signposts.begin("history.refresh", worktree.path.string)
        defer { interval.end() }
        await replaceRemovedWorktree()
        let read = await RepositorySnapshot.read(of: worktree, keeping: snapshot, status: status)
        let update: HistoryModel.Update
        do {
            update = try await history.prepare(snapshot: read.snapshot, status: read.status, in: worktree)
        } catch {
            // A failure is shown only while this refresh still owns the history.
            if !(error is CancellationError), !Task.isCancelled { showLogFailure(error) }
            return
        }
        // A newer refresh, a reload or the closing tab owns the history now.
        guard !Task.isCancelled else { return }
        apply(read.snapshot, status: read.status)
        if let refsError = read.refsError { showRefsFailure(refsError) }
        let diff = history.apply(update)
        let focus: HistoryFocusBehavior = switch requested {
        case .followHead: headSHA == headBefore ? .keepSelection : .current
        default: requested
        }
        onChange?(.rowsRebuilt(diff, focus))
        onChange?(.repositoryRead)
        setSummary(loadedSummary + " · " + String(localized: "history.status.view", defaultValue: "view \(elapsed(since: start))", bundle: .module, comment: "Status line: how long updating the history view took, e.g. view 3 ms"))
        gatherWorktreeStatuses()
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
