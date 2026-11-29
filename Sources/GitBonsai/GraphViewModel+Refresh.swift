import Foundation
import GitEngine
import GraphLayout

/// Refreshing in place: reading refs, status and the history again and showing only what changed.
extension GraphViewModel {
    /// Brings the tab in line with the repository after changes made outside the app, in a terminal, an editor or another worktree. Local only: it never fetches.
    /// Everything is read again, the time of the last fetch too, since a fetch in a terminal moves it; only reading the log depends on whether a commit is new.
    func reconcile() async -> Reconciliation {
        if isLoading { return .loading }
        guard inPlaceRefreshes == 0 else { return .refreshing }
        await loadLastFetch()
        await update()
        return .done
    }

    /// Brings the tab up to date after an action; `note` replaces the previous action's note, nil clears it.
    func refresh(note: String?, focus: Focus = .keepSelection) async {
        setNote(note)
        await update(focus: focus)
    }

    /// After a checkout, a reset or a worktree switch the commits are mostly the same: HEAD, the working directory and the refs moved.
    /// So nothing is read from the log as long as every tip is loaded: commits no tip reaches anymore leave, and the rest are laid out again when HEAD or the commits changed. A new tip, such as a new commit or stash, reads the whole log into rows of their own.
    /// The new rows replace the shown ones in one step at the end, and the table hears only the difference, so it never shows an empty or half-built history.
    /// The history keeps its selection unless `focus` asks for another row. The status line's note stays as it is.
    func update(focus requested: Focus = .keepSelection) async {
        guard !isLoading else {
            reload(focus: Self.reloadFocus(requested))
            return
        }
        let headBefore = headSHA
        let start = ContinuousClock.now
        let interval = Signposts.begin("history.refresh", worktree.path)
        defer { interval.end() }
        inPlaceRefreshes += 1
        defer { inPlaceRefreshes -= 1 }
        await replaceRemovedWorktree()
        startedRefreshes += 1
        let ticket = startedRefreshes
        let generation = loadGeneration
        let repository = repository
        let worktree = worktree
        let knownWorktrees = worktrees
        // Everything is read into locals and applied together after the ticket check, so a refresh that read the repository earlier never overwrites a later one's state.
        async let statusRead = try? worktree.status()
        async let stashesRead = RefLoader.stashes(of: repository)
        async let refsRead = Result { try await RefLoader.refs(of: repository) }
        async let worktreesRead = WorktreeLoader.list(of: repository, keeping: knownWorktrees)
        let (readStatus, readStashes, readRefs, readWorktrees) = await (statusRead, stashesRead, refsRead, worktreesRead)
        // A status that could not be read keeps the last one rather than dropping the working directory row and HEAD's lane.
        let newStatus = readStatus ?? status
        let (newStashes, newStashesByCommit) = readStashes ?? (stashes, stashesByCommit)
        let (newRefs, newRefsByCommit) = (try? readRefs.get()) ?? (refs, refsByCommit)
        var next = history
        next.removeWorkingDirectoryRow()
        var laneCount = maxLaneCount
        let head = newStatus?.head?.commit
        let worktreeHeads = readWorktrees.map { LogOptions.detachedHeads(of: $0.map(\.worktree)) } ?? logWorktreeHeads
        // A new commit, stash or a worktree HEAD that no branch contains is not loaded and needs the log.
        let tips = HistoryRefresh.tips(refs: newRefs, head: head, stashCommits: newStashesByCommit.keys, worktreeHeads: worktreeHeads)
        // With the same starting points and HEAD, the loaded commits, their layout and what HEAD reaches stay as they are; on a large history the walks cost hundreds of milliseconds.
        let historyMoved = tips != checkedTips || head != layoutHead
        if historyMoved {
            let loaded = next.commits
            switch await Task.detached(operation: { HistoryRefresh.plan(loaded: loaded, tips: tips) }).value {
            case .reload:
                guard let streamed = await readHistory(head: head, stashesByCommit: newStashesByCommit, worktreeHeads: worktreeHeads, ticket: ticket, generation: generation) else { return }
                (next, laneCount) = streamed
            case .keep(let dropping):
                if !dropping.isEmpty {
                    next.remove(dropping)
                    // The rest can move in git's order once commits left it, so git names the order again; without it the whole log is read.
                    if let order = try? await worktree.historyOrder(historyOrder, stashCommits: newStashesByCommit.keys.sorted(), worktreeHeads: worktreeHeads) {
                        next.reorder(as: order)
                    } else if let streamed = await readHistory(head: head, stashesByCommit: newStashesByCommit, worktreeHeads: worktreeHeads, ticket: ticket, generation: generation) {
                        (next, laneCount) = streamed
                    } else {
                        return
                    }
                }
                // HEAD's strand owns the leftmost lane, so a HEAD on another commit means another layout of the same commits.
                if head != layoutHead || !dropping.isEmpty {
                    let result = await LogLoader.relayout(next.commits, head: head, stashesByCommit: newStashesByCommit)
                    next.replaceRows(result.rows)
                    laneCount = result.maxLaneCount
                }
            }
        }
        insertWipRow(into: &next, status: newStatus)
        // Comparing every row is linear in the history; it runs off the main actor against the rows shown when it started.
        let shownRows = history.rows
        let nextRows = next.rows
        let appliedBefore = appliedRefresh
        var layoutDiff = await Task.detached { HistoryRowDiff.between(shownRows, nextRows) }.value
        // A reload, or a refresh that started later and finished first, owns the history now.
        guard generation == loadGeneration, ticket > appliedRefresh else { return }
        // An earlier refresh applied while the rows were compared: compare against what it showed.
        if appliedRefresh != appliedBefore { layoutDiff = HistoryRowDiff.between(history.rows, nextRows) }
        appliedRefresh = ticket
        status = newStatus
        (stashes, stashesByCommit) = (newStashes, newStashesByCommit)
        (refs, refsByCommit) = (newRefs, newRefsByCommit)
        if let readWorktrees { worktrees = readWorktrees }
        if case .failure(let error) = readRefs {
            setSummary(String(localized: "history.status.refsFailed", defaultValue: "Reading refs failed: \(String(describing: error))", bundle: .module))
        }
        if historyMoved {
            checkedTips = tips
            layoutHead = head
            logWorktreeHeads = worktreeHeads
        }
        let shown = history
        history = next
        maxLaneCount = laneCount
        if historyMoved { computeReachability() }
        readRevision += 1
        let focus: Focus = switch requested {
        case .followHead: head == headBefore ? .keepSelection : .current
        default: requested
        }
        onChange?(.rowsRebuilt(rowDiff(layoutDiff, from: shown, to: next), focus))
        onChange?(.repositoryRead)
        setSummary(loadedSummary + " · " + String(localized: "history.status.view", defaultValue: "view \(elapsed(since: start))", bundle: .module, comment: "Status line: how long updating the history view took, e.g. view 3 ms"))
        // The other worktrees' change counters are slow to gather and nothing waits for them.
        worktreeStatusTask?.cancel()
        worktreeStatusTask = Task { [weak self] in await self?.loadWorktreeStatuses() }
    }

    /// A reload forgets the rows before HEAD is read again, so a selection can follow HEAD only by selecting the current row.
    static func reloadFocus(_ requested: Focus) -> Focus {
        switch requested {
        case .followHead: .current
        case .followSelectedHead: .keepSelection
        default: requested
        }
    }

    /// Reads the whole log into rows of their own while the table keeps showing the current ones. Nil when the log could not be read to its end; the failure is shown only while the refresh of `ticket` and `generation` still owns the history.
    func readHistory(head: ObjectName?, stashesByCommit: [ObjectName: StashEntry], worktreeHeads: [ObjectName], ticket: Int, generation: Int) async -> (HistoryRows, Int)? {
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
            guard generation == loadGeneration, ticket > appliedRefresh else { return nil }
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

    /// What `load` reads off the main actor before the history arrives: status and stashes, and the log already streaming from them.
    struct Prelude: Sendable {
        let status: RepositoryStatus?
        let stashes: (stashes: [StashEntry], byCommit: [ObjectName: StashEntry])?
        let worktreeHeads: [ObjectName]
        let log: LogLoader.Running
    }
}
