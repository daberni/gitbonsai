import Foundation
import GitEngine
import GraphLayout

/// The first read of the repository: the history streams in while the snapshot is read beside it.
extension RepositoryViewModel {
    /// Drops everything that was loaded and reads the repository again. Cancelling the running load stops its log, whose batches would otherwise append to the emptied history.
    func reload(focus: HistoryFocusBehavior = .keepSelection) {
        loadTask?.cancel()
        runningRefresh?.task.cancel()
        runningRefresh = nil
        history.reset()
        onChange?(.reset(focus))
        load()
    }

    func load() {
        // Loading again over a loaded history starts from empty rows, as a reload does; streaming into the shown rows would list every commit twice.
        guard history.loaded.commitCount == 0 else { return reload() }
        loadTask?.cancel()
        isLoading = true
        let path = worktree.path
        let load = Signposts.begin("history.load", path.string)
        let opening = Signposts.begin("repository.open", path.string)
        // The log waits for HEAD and the stashes. Reading them and starting the log off the main actor lets git and the layout run while the window is still being built.
        let read = worktree
        let order = history.order
        let prelude = Task.detached { () -> (RepositorySnapshot.Prelude, LogLoader.Running) in
            let prelude = await RepositorySnapshot.Prelude.read(read)
            let log = LogLoader(worktree: read, stashesByCommit: prelude.stashesByCommit, head: prelude.status?.head?.commit, worktreeHeads: prelude.worktreeHeads, order: order).start()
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
            let started = isSameWorktree ? readPrelude : await RepositorySnapshot.Prelude.read(worktree)
            let head = started.status?.head?.commit
            let running = isSameWorktree ? readLog : LogLoader(worktree: worktree, stashesByCommit: started.stashesByCommit, head: head, worktreeHeads: started.worktreeHeads, order: history.order).start()
            async let snapshotTask: Void = completeSnapshot(started)
            async let fetchTask: Void = loadLastFetch()
            let outcome = await streamLog(running, prelude: started, opening: opening)
            _ = await (snapshotTask, fetchTask)
            // A reload that started meanwhile owns the state now.
            if Task.isCancelled { return }
            history.computeReachability(head: headSHA)
            isLoading = false
            onChange?(.repositoryRead)
            // The summary counts the snapshot's stashes, which may arrive after the log ended.
            if outcome.isFinished { setSummary(loadedSummary) } else { publishStatus() }
            history.writeCommitGraphOnce(of: repository)
        }
    }

    /// Adds the refs to what the prelude read and swaps the result in as the first snapshot, without waiting for the log; the worktrees' counters follow into it.
    private func completeSnapshot(_ prelude: RepositorySnapshot.Prelude) async {
        let refs = await Result { try await repository.refListing() }
        if Task.isCancelled { return }
        apply(prelude.snapshot(refs: (try? refs.get()) ?? RefListing()), status: prelude.status)
        if case .failure(let error) = refs { showRefsFailure(String(describing: error)) }
        worktreeStatusTask?.cancel()
        await loadWorktreeStatuses()
    }

    enum Reconciliation {
        /// The first load or a reload is under way and reads everything anyway.
        case loading
        case done
    }

    private func streamLog(_ running: LogLoader.Running, prelude: RepositorySnapshot.Prelude, opening: Signposts.Interval) async -> LogLoader.Outcome {
        let outcome = await history.stream(running, head: prelude.status?.head?.commit, worktreeHeads: prelude.worktreeHeads, status: prelude.status, opening: opening, onChange: { change in
            switch change {
            case .appended(let range): onChange?(.rowsAppended(range))
            case .shifted: onChange?(.rowsShifted)
            }
        }, onProgress: { duration in
            setSummary(String(localized: "common.commitCount", defaultValue: "\(history.commits.count) commits", bundle: .module) + " · " + Self.formatted(duration))
        })
        switch outcome {
        case .finished: setSummary(loadedSummary)
        case .cancelled: break
        case .failed(let error): showLogFailure(error)
        }
        return outcome
    }

    // MARK: Status line

    /// Counted live, because a refresh can drop commits and lay them out again.
    var loadedSummary: String {
        let loadDuration = history.loadDuration.map(Self.formatted) ?? ""
        return [String(localized: "common.commitCount", defaultValue: "\(history.loaded.commitCount) commits", bundle: .module), String(localized: "history.status.lanes", defaultValue: "\(history.maxLaneCount) lanes", bundle: .module, comment: "Status line: lanes of the commit graph"), String(localized: "history.status.stashes", defaultValue: "\(snapshot.stashes.count) stashes", bundle: .module), String(localized: "history.status.loadedIn", defaultValue: "loaded in \(loadDuration)", bundle: .module, comment: "Status line: how long reading the history took, e.g. 26 ms")].joined(separator: " · ")
    }

    func showLogFailure(_ error: Error) {
        setSummary(String(localized: "history.status.logFailed", defaultValue: "git log failed: \(String(describing: error))", bundle: .module))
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
        Self.formatted(start.duration(to: .now))
    }

    static func formatted(_ duration: Duration) -> String {
        let milliseconds = Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
        let measurement = milliseconds < 1000 ? Measurement(value: milliseconds.rounded(), unit: UnitDuration.milliseconds) : Measurement(value: milliseconds / 1000, unit: UnitDuration.seconds)
        let digits = milliseconds < 1000 ? 0 : 2
        return measurement.formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(digits)).locale(AppLanguage.locale)).locale(AppLanguage.locale))
    }
}
