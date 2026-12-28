import Foundation
import GitEngine
import GraphLayout

/// The first read of the repository: the history streams in while the snapshot is read beside it.
extension RepositoryLoader {
    /// Streams history from scratch. An explicit focus applies even if the previous load has yet to produce a row.
    package func load(focus: HistoryFocusBehavior? = nil) {
        Log.load.info("history load \(self.loadTask == nil ? "started" : "restarted", privacy: .public) in \(self.worktree.path.string, privacy: .private)")
        loadTask?.cancel()
        worktreeStatusTask?.cancel()
        runningRefresh?.task.cancel()
        runningRefresh = nil
        // Start the read before the caller goes on building its views. The read leaves the main actor before it can finish.
        loadTask = Task.immediate { [weak self] in await self?.loadHistory(focus: focus) }
    }

    private func loadHistory(focus: HistoryFocusBehavior?) async {
        var attemptFocus = focus ?? (history.rows.isEmpty ? nil : .keepSelection)
        let result = await readWorktree { worktree in
            if let attemptFocus {
                history.reset()
                onChange?(.reset(attemptFocus))
            }
            let previousOperation = operationProgress
            let outcome = await loadHistory(in: worktree, order: history.order)
            attemptFocus = history.rows.isEmpty ? nil : .current
            return (previousOperation, outcome)
        }
        guard let (previousOperation, outcome) = result, !Task.isCancelled else { return }
        history.computeReachability(head: headSHA)
        loadTask = nil
        onChange?(.repositoryRead(previousOperation: previousOperation))
        switch outcome {
        case .finished: emit(refsError.map(Activity.refsFailed) ?? .historyLoaded(refresh: nil))
        case .failed(let error): emit(.logFailed(error))
        case .cancelled: Log.load.info("history load cancelled in \(self.worktree.path.string, privacy: .private)")
        }
        history.writeCommitGraphOnce(of: repository)
    }

    private nonisolated func loadHistory(in worktree: Worktree, order: HistoryOrder) async -> LogLoader.Outcome {
        let load = Signposts.begin("history.load", worktree.path.string)
        defer { load.end(Task.isCancelled ? "cancelled" : "finished") }
        let opening = Signposts.begin("repository.open", worktree.path.string)
        // A status costs hundreds of milliseconds on a large working tree, so it runs beside the log instead of before it.
        async let statusRead = try? worktree.status()
        let prelude = await RepositorySnapshot.Prelude.read(worktree)
        guard !Task.isCancelled else {
            opening.end("cancelled")
            return .cancelled
        }
        let log = LogLoader(worktree: worktree, stashesByCommit: prelude.stashesByCommit, head: prelude.head, worktreeHeads: prelude.worktreeHeads, order: order).start()
        // The first rows wait for the status while the log reads ahead, so the working directory row comes with them instead of shifting every row later.
        let status = await statusRead
        async let snapshotTask: Void = completeSnapshot(prelude, status: status, in: worktree)
        async let fetchTask: Void = loadLastFetch()
        let outcome = await streamLog(log, head: prelude.head, content: RowContent(status: status, stashes: prelude.stashesByCommit), opening: opening)
        _ = await (snapshotTask, fetchTask)
        return outcome
    }

    /// Adds the refs to what the prelude read and swaps the result in as the first snapshot, without waiting for the log; the worktrees' counters follow into it.
    private func completeSnapshot(_ prelude: RepositorySnapshot.Prelude, status: RepositoryStatus?, in worktree: Worktree) async {
        async let progress = worktree.operationInProgress()
        async let configuredRemotes = try? worktree.repository.remotes()
        async let pullMode = worktree.repository.defaultPullMode()
        let refs = await Result { try await repository.refListing() }
        let (operationProgress, remotes, defaultPullMode) = await (progress, configuredRemotes, pullMode)
        guard !Task.isCancelled else { return }
        apply(prelude.snapshot(refs: (try? refs.get()) ?? RefListing(), remotes: remotes ?? snapshot.remotes, defaultPullMode: defaultPullMode), status: status, operationProgress: operationProgress)
        refsError = if case .failure(let error) = refs { error } else { nil }
        seedRemoteFetchTimes()
        gatherWorktreeStatuses()
    }

    private func streamLog(_ running: LogLoader.Running, head: ObjectName?, content: RowContent, opening: Signposts.Interval) async -> LogLoader.Outcome {
        guard !Task.isCancelled else {
            running.producer.cancel()
            opening.end("cancelled")
            return .cancelled
        }
        return await history.stream(running, head: head, content: content, opening: opening, onChange: { change in
            switch change {
            case .appended(let range): onChange?(.rowsAppended(range))
            case .shifted: onChange?(.rowsShifted)
            }
        }, onProgress: { duration in
            emit(.historyReading(duration))
        })
    }
}
