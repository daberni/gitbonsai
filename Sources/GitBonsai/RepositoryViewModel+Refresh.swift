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
    func refresh(note: String?, focus: Focus = .keepSelection) async {
        setNote(note)
        await update(focus: focus)
    }

    /// The one in-place refresh under way, with what it was asked for, so a newer one that supersedes it can take that over.
    struct RunningRefresh {
        let task: Task<Void, Never>
        let focus: Focus
        let headBefore: ObjectName?
    }

    /// Refreshes run one at a time: a newer one cancels the running one, whose read may predate the change that asked for the newer one, and only the latest read applies.
    /// A superseded action still gets its focus, as after a checkout the file watcher refreshes too; and every caller returns once the read that applies is shown.
    func update(focus requested: Focus = .keepSelection) async {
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
    static func focus(_ requested: Focus, superseding running: Focus) -> Focus {
        switch requested {
        case .keepSelection, .keepPlace: running == .keepPlace ? requested : running
        default: requested
        }
    }

    /// After a checkout, a reset or a worktree switch the commits are mostly the same: HEAD, the working directory and the refs moved.
    /// So nothing is read from the log as long as every tip is loaded: commits no tip reaches anymore leave, and the rest are laid out again when HEAD or the commits changed. A new tip, such as a new commit or stash, reads the whole log into rows of their own.
    /// The new rows replace the shown ones in one step at the end, and the table hears only the difference, so it never shows an empty or half-built history.
    /// The history keeps its selection unless `focus` asks for another row. The status line's note stays as it is.
    private func read(focus requested: Focus, headBefore: ObjectName?) async {
        let start = ContinuousClock.now
        let interval = Signposts.begin("history.refresh", worktree.path.string)
        defer { interval.end() }
        await replaceRemovedWorktree()
        // Everything is read into a new snapshot and applied together, after the check for a newer refresh.
        let read = await Self.readSnapshot(of: worktree, keeping: snapshot, status: status)
        let fresh = read.snapshot
        var next = history
        next.removeWorkingDirectoryRow()
        var laneCount = maxLaneCount
        let head = read.status?.head?.commit
        let worktreeHeads = fresh.detachedHeads
        // A new commit, stash or a worktree HEAD that no branch contains is not loaded and needs the log.
        let tips = HistoryRefresh.tips(refs: fresh.refs, head: head, stashCommits: fresh.stashesByCommit.keys, worktreeHeads: worktreeHeads)
        // With the same starting points and HEAD, the loaded commits, their layout and what HEAD reaches stay as they are; on a large history the walks cost hundreds of milliseconds.
        let historyMoved = tips != checkedTips || head != layoutHead
        if historyMoved {
            let loaded = next.commits
            switch await Task.detached(operation: { HistoryRefresh.plan(loaded: loaded, tips: tips) }).value {
            case .reload:
                guard let streamed = await readHistory(head: head, stashesByCommit: fresh.stashesByCommit, worktreeHeads: worktreeHeads) else { return }
                (next, laneCount) = streamed
            case .keep(let dropping):
                if !dropping.isEmpty {
                    next.remove(dropping)
                    // The rest can move in git's order once commits left it, so git names the order again; without it the whole log is read.
                    if let order = try? await worktree.historyOrder(historyOrder, stashCommits: fresh.stashesByCommit.keys.sorted(), worktreeHeads: worktreeHeads) {
                        next.reorder(as: order)
                    } else if let streamed = await readHistory(head: head, stashesByCommit: fresh.stashesByCommit, worktreeHeads: worktreeHeads) {
                        (next, laneCount) = streamed
                    } else {
                        return
                    }
                }
                // HEAD's strand owns the leftmost lane, so a HEAD on another commit means another layout of the same commits.
                if head != layoutHead || !dropping.isEmpty {
                    let result = await LogLoader.relayout(next.commits, head: head, stashesByCommit: fresh.stashesByCommit)
                    next.replaceRows(result.rows)
                    laneCount = result.maxLaneCount
                }
            }
        }
        insertWipRow(into: &next, status: read.status)
        // Comparing every row is linear in the history; it runs off the main actor. No other refresh applies meanwhile, since a newer one cancels this one first.
        let shownRows = history.rows
        let nextRows = next.rows
        let layoutDiff = await Task.detached { HistoryRowDiff.between(shownRows, nextRows) }.value
        // A newer refresh, a reload or the closing tab owns the history now.
        guard !Task.isCancelled else { return }
        apply(fresh, status: read.status)
        if let refsError = read.refsError { showRefsFailure(refsError) }
        if historyMoved {
            checkedTips = tips
            layoutHead = head
            logWorktreeHeads = worktreeHeads
        }
        let shown = history
        history = next
        maxLaneCount = laneCount
        if historyMoved { computeReachability() }
        let focus: Focus = switch requested {
        case .followHead: head == headBefore ? .keepSelection : .current
        default: requested
        }
        onChange?(.rowsRebuilt(rowDiff(layoutDiff, from: shown, to: next), focus))
        onChange?(.repositoryRead)
        setSummary(loadedSummary + " · " + String(localized: "history.status.view", defaultValue: "view \(elapsed(since: start))", bundle: .module, comment: "Status line: how long updating the history view took, e.g. view 3 ms"))
        gatherWorktreeStatuses()
    }

    /// A reload forgets the rows before HEAD is read again, so a selection can follow HEAD only by selecting the current row.
    static func reloadFocus(_ requested: Focus) -> Focus {
        switch requested {
        case .followHead: .current
        case .followSelectedHead: .keepSelection
        default: requested
        }
    }

    /// Reads the whole log into rows of their own while the table keeps showing the current ones. Nil when the log could not be read to its end; the failure is shown only while this refresh still owns the history.
    func readHistory(head: ObjectName?, stashesByCommit: [ObjectName: StashEntry], worktreeHeads: [ObjectName]) async -> (HistoryRows, Int)? {
        let start = ContinuousClock.now
        let loader = LogLoader(worktree: worktree, stashesByCommit: stashesByCommit, head: head, worktreeHeads: worktreeHeads, order: historyOrder)
        var read = HistoryRows()
        var laneCount = 1
        let outcome = await loader.stream(onBatch: { batch in
            _ = read.append(batch.commits, rows: batch.rows, kinds: batch.kinds)
            laneCount = batch.maxLaneCount
        }, onProgress: {})
        switch outcome {
        case .finished:
            loadDuration = elapsed(since: start)
            return (read, laneCount)
        case .cancelled:
            return nil
        case .failed(let error):
            guard !Task.isCancelled else { return nil }
            setSummary(String(localized: "history.status.logFailed", defaultValue: "git log failed: \(String(describing: error))", bundle: .module))
            return nil
        }
    }

    /// Besides the rows the layout changed, the working directory row shows the new status and stash rows their new position in the stash list.
    func rowDiff(_ layoutDiff: HistoryRowDiff?, from shown: HistoryRows, to next: HistoryRows) -> HistoryRowDiff? {
        guard var diff = layoutDiff else { return nil }
        let redrawn = (shown.wipRow == nil ? [] : [Self.wipID]) + stashesByCommit.keys
        for id in redrawn {
            guard let row = next.rowIndex(of: id), !diff.inserted.contains(row) else { continue }
            diff.changed.insert(row)
        }
        return diff
    }
}
