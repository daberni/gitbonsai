import Foundation
import GitEngine
import GraphLayout

/// Reading the history, refs, stashes, worktrees and status, in full and as refreshes in place.
extension RepositoryViewModel {
    // MARK: Loading

    /// Drops everything that was loaded and reads the repository again. Cancelling the running load stops its log, whose batches would otherwise append to the emptied history.
    func reload(focus: Focus = .keepSelection) {
        loadTask?.cancel()
        runningRefresh?.task.cancel()
        runningRefresh = nil
        history = HistoryRows()
        checkedTips = nil
        reachableFromHead = []
        maxLaneCount = 1
        onChange?(.reset(focus))
        load()
    }

    func load() {
        // Loading again over a loaded history starts from empty rows, as a reload does; streaming into the shown rows would list every commit twice.
        guard history.commitCount == 0 else { return reload() }
        loadTask?.cancel()
        isLoading = true
        let path = worktree.path
        let load = Signposts.begin("history.load", path.string)
        let opening = Signposts.begin("repository.open", path.string)
        // The log waits for HEAD and the stashes. Reading them and starting the log off the main actor lets git and the layout run while the window is still being built.
        let read = worktree
        let order = historyOrder
        let prelude = Task.detached { () -> (Prelude, LogLoader.Running) in
            let prelude = await Prelude.read(read)
            let log = LogLoader(worktree: read, stashesByCommit: RefLoader.byCommit(prelude.stashes ?? []), head: prelude.status?.head?.commit, worktreeHeads: prelude.worktreeHeads, order: order).start()
            return (prelude, log)
        }
        loadTask = Task { [weak self] in
            let (readPrelude, readLog) = await prelude.value
            guard let self else { readLog.producer.cancel(); return }
            defer { load.end(Task.isCancelled ? "cancelled" : "finished") }
            await replaceRemovedWorktree()
            if Task.isCancelled {
                readLog.producer.cancel()
                return
            }
            let isSameWorktree = worktree.path == read.path
            if !isSameWorktree { readLog.producer.cancel() }
            let started = isSameWorktree ? readPrelude : await Prelude.read(worktree)
            let log = isSameWorktree ? readLog : nil
            let head = started.status?.head?.commit
            layoutHead = head
            logWorktreeHeads = started.worktreeHeads
            let running = log ?? LogLoader(worktree: worktree, stashesByCommit: RefLoader.byCommit(started.stashes ?? []), head: head, worktreeHeads: started.worktreeHeads, order: historyOrder).start()
            async let snapshotTask: Void = completeSnapshot(started)
            async let fetchTask: Void = loadLastFetch()
            let outcome = await streamLog(running, status: started.status, opening: opening)
            _ = await (snapshotTask, fetchTask)
            // A reload that started meanwhile owns the state now.
            if Task.isCancelled { return }
            computeReachability()
            isLoading = false
            onChange?(.repositoryRead)
            // The summary counts the snapshot's stashes, which may arrive after the log ended.
            if outcome.isFinished { setSummary(loadedSummary) } else { publishStatus() }
            // Once per tab and after the first load, so it never competes with it; the next load streams from the graph.
            if !hasCheckedCommitGraph {
                hasCheckedCommitGraph = true
                let repository = repository
                Task.detached(priority: .background) { await Signposts.measure("commitGraph.write", repository.commonDirectory.string) { await repository.writeCommitGraphIfMissing() } }
            }
        }
    }

    /// Adds the refs to what the prelude read and swaps the result in as the first snapshot, without waiting for the log; the worktrees' counters follow into it.
    private func completeSnapshot(_ prelude: Prelude) async {
        let refs = await Result { try await repository.refListing() }
        if Task.isCancelled { return }
        let worktrees = prelude.worktrees.map { WorktreeInfo(worktree: $0, status: nil) }
        apply(RepositorySnapshot(refs: (try? refs.get()) ?? RefListing(), stashes: prelude.stashes ?? [], worktrees: worktrees), status: prelude.status)
        if case .failure(let error) = refs { showRefsFailure(String(describing: error)) }
        worktreeStatusTask?.cancel()
        await loadWorktreeStatuses()
    }

    enum Reconciliation {
        /// The first load or a reload is under way and reads everything anyway.
        case loading
        case done
    }

    /// `opening` ends once the first screenful of rows is laid out, or with the load when the history is shorter.
    @discardableResult
    private func streamLog(_ running: LogLoader.Running, status: RepositoryStatus?, opening: Signposts.Interval) async -> LogLoader.Outcome {
        let start = ContinuousClock.now
        var opened = false
        defer { if !opened { opening.end("whole history") } }
        let outcome = await LogLoader.stream(running, onBatch: { batch in
            let range = history.append(batch.commits, rows: batch.rows, kinds: batch.kinds)
            maxLaneCount = batch.maxLaneCount
            onChange?(.rowsAppended(range))
            if !opened, history.commitCount >= LogLoader.firstScreenful {
                opened = true
                opening.end("\(LogLoader.firstScreenful) rows")
            }
            // HEAD arrived in this batch: the new first row shifts every row that is already on screen.
            if history.wipRow == nil, insertWipRow(into: &history, status: status) { onChange?(.rowsShifted) }
        }, onProgress: {
            setSummary(String(localized: "common.commitCount", defaultValue: "\(commits.count) commits", bundle: .module) + " · " + elapsed(since: start))
        })
        // Without any commit no batch arrived to put the working directory row on.
        if history.wipRow == nil, outcome.isFinished, insertWipRow(into: &history, status: status) { onChange?(.rowsShifted) }
        switch outcome {
        case .finished:
            loadDuration = elapsed(since: start)
            setSummary(loadedSummary)
        case .cancelled:
            break
        case .failed(let error):
            setSummary(String(localized: "history.status.logFailed", defaultValue: "git log failed: \(String(describing: error))", bundle: .module))
        }
        return outcome
    }

    /// Uncommitted changes always show as the first row, also on a branch that has no commit yet.
    @discardableResult
    func insertWipRow(into rows: inout HistoryRows, status: RepositoryStatus?) -> Bool {
        guard let status, !status.entries.isEmpty else { return false }
        return rows.insertWorkingDirectoryRow(head: status.head?.commit)
    }

    func computeReachability() {
        guard let head = headSHA else { return }
        reachableFromHead = history.reachable(from: head)
    }

    func setSummary(_ summary: String) {
        statusLine.summary = summary
        publishStatus()
    }

    func setNote(_ note: String?) {
        statusLine.note = note
        publishStatus()
    }

    private func publishStatus() {
        onChange?(.statusLine(statusLine.text))
    }

    func elapsed(since start: ContinuousClock.Instant) -> String {
        let duration = start.duration(to: .now)
        let milliseconds = Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
        let measurement = milliseconds < 1000 ? Measurement(value: milliseconds.rounded(), unit: UnitDuration.milliseconds) : Measurement(value: milliseconds / 1000, unit: UnitDuration.seconds)
        let digits = milliseconds < 1000 ? 0 : 2
        return measurement.formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(digits)).locale(AppLanguage.locale)).locale(AppLanguage.locale))
    }

    /// What `load` reads off the main actor before the history arrives: what the log starts from.
    struct Prelude: Sendable {
        let status: RepositoryStatus?
        let stashes: [StashEntry]?
        let worktrees: [Worktree]
        var worktreeHeads: [ObjectName] { LogOptions.detachedHeads(of: worktrees) }

        static func read(_ worktree: Worktree) async -> Prelude {
            async let status = try? worktree.status()
            async let stashes = RefLoader.stashes(of: worktree.repository)
            async let worktrees = try? worktree.repository.worktrees()
            return await Prelude(status: status, stashes: stashes, worktrees: worktrees ?? [])
        }
    }
}
