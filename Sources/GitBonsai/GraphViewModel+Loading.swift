import Foundation
import GitEngine
import GraphLayout

/// Reading the history, refs, stashes, worktrees and status, in full and as refreshes in place.
extension GraphViewModel {
    // MARK: Loading

    /// Drops everything that was loaded and reads the repository again.
    func reload(focus: Focus = .keepSelection) {
        loadTask?.cancel()
        loadGeneration += 1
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
        let load = Signposts.begin("history.load", path)
        let opening = Signposts.begin("repository.open", path)
        // The log waits for HEAD and the stashes. Reading them and starting the log off the main actor lets git and the layout run while the window is still being built.
        let read = worktree
        let order = historyOrder
        let prelude = Task.detached { () -> Prelude in
            async let status = try? read.status()
            async let stashes = RefLoader.stashes(of: read.repository)
            async let worktrees = try? read.repository.worktrees()
            let (readStatus, readStashes, readWorktrees) = await (status, stashes, worktrees)
            let worktreeHeads = LogOptions.detachedHeads(of: readWorktrees ?? [])
            let log = LogLoader(worktree: read, stashesByCommit: readStashes?.byCommit ?? [:], head: readStatus?.head?.commit, worktreeHeads: worktreeHeads, order: order).start()
            return Prelude(status: readStatus, stashes: readStashes, worktreeHeads: worktreeHeads, log: log)
        }
        loadTask = Task { [weak self] in
            let started = await prelude.value
            guard let self else { started.log.producer.cancel(); return }
            defer { load.end(Task.isCancelled ? "cancelled" : "finished") }
            await replaceRemovedWorktree()
            var log: LogLoader.Running?
            if Task.isCancelled {
                started.log.producer.cancel()
                return
            } else if worktree.path == read.path {
                status = started.status
                if let readStashes = started.stashes { (stashes, stashesByCommit) = readStashes }
                logWorktreeHeads = started.worktreeHeads
                log = started.log
            } else {
                started.log.producer.cancel()
                status = try? await worktree.status()
                await loadStashes()
                logWorktreeHeads = LogOptions.detachedHeads(of: (try? await repository.worktrees()) ?? [])
            }
            layoutHead = headSHA
            async let sidebarTask: Void = loadSidebarContent()
            async let fetchTask: Void = loadLastFetch()
            await streamLog(log, opening: opening)
            _ = await (sidebarTask, fetchTask)
            // A reload that started meanwhile owns the state now.
            if Task.isCancelled { return }
            computeReachability()
            isLoading = false
            readRevision += 1
            onChange?(.repositoryRead)
            publishStatus()
            // Once per tab and after the first load, so it never competes with it; the next load streams from the graph.
            if !hasCheckedCommitGraph {
                hasCheckedCommitGraph = true
                let repository = repository
                Task.detached(priority: .background) { await Signposts.measure("commitGraph.write", repository.commonDirectory) { await repository.writeCommitGraphIfMissing() } }
            }
        }
    }

    enum Reconciliation {
        /// The first load or a reload is under way and reads everything anyway.
        case loading
        /// Another in-place refresh is under way; it may have read the repository before the change that asked for this one.
        case refreshing
        case done
    }

    /// `opening` ends once the first screenful of rows is laid out, or with the load when the history is shorter.
    private func streamLog(_ started: LogLoader.Running?, opening: Signposts.Interval) async {
        let start = ContinuousClock.now
        var opened = false
        defer { if !opened { opening.end("whole history") } }
        let running = started ?? LogLoader(worktree: worktree, stashesByCommit: stashesByCommit, head: layoutHead, worktreeHeads: logWorktreeHeads, order: historyOrder).start()
        let generation = loadGeneration
        let outcome = await LogLoader.stream(running, onBatch: { batch in
            // A reload started meanwhile owns the emptied history; batches of this log would append to it.
            guard generation == loadGeneration else { return }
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
}
