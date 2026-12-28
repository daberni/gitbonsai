import System
import Foundation
import GitEngine
import GraphLayout
import Hosting

/// Streams, refreshes and replaces the reads that populate one tab’s repository state.
@MainActor
package final class RepositoryLoader {
    package let repositoryContext: RepositoryContext
    package var state: RepositoryState { repositoryContext.state }
    var history: HistoryModel { state.history }
    var snapshot: RepositorySnapshot { state.snapshot }
    var status: RepositoryStatus? { state.status }
    var operationProgress: OperationProgress? { state.operationProgress }
    var headSHA: ObjectName? { state.headSHA }
    package internal(set) var lastFetch: Date?

    /// Changes to the repository state and the history rows, in the order they happen.
    package enum Change {
        /// A batch of the streamed history arrived at the end.
        case rowsAppended(Range<Int>)
        /// The working directory row appeared while commits were still streaming in.
        case rowsShifted
        /// All rows were dropped before a reload; the table has to forget them and, once the reload finished, show the focus.
        case reset(HistoryFocusBehavior)
        /// A refresh swapped in new rows at once: the difference to the rows shown before, nil when rows that stayed changed their order.
        case rowsRebuilt(HistoryRowDiff?, HistoryFocusBehavior)
        /// A read brought a snapshot of refs, stashes, worktrees and status that differs from the shown one, or the tab shows another worktree.
        case snapshotChanged
        /// A load or refresh finished. The previous operation is for detecting edit stops and completed operations.
        case repositoryRead(previousOperation: OperationProgress?)
        /// The tab shows another worktree, switched to or replacing a removed one; the panels' models belong to the old one.
        case worktreeSwitched(Worktree)
        /// The shown worktree was removed outside the app and the tab moved to this one.
        case worktreeReplaced(Worktree)
        /// A remote answered what tags it has, or is being asked again.
        case remoteTagsChanged
        /// The pull requests of the branches arrived or changed.
        case pullRequestsChanged
    }

    package var onChange: ((Change) -> Void)?

    /// Progress and diagnostics from reads, and feedback from actions using this repository context.
    package enum Activity {
        case historyReading(Duration)
        case historyLoaded(refresh: Duration?)
        case logFailed(Error)
        case refsFailed(Error)
        case actionNotes([StatusLine.Note])
        case worktreeSelected(Worktree)
        case worktreeRemoved(Worktree, replacement: Worktree)
    }

    package var onActivity: ((Activity) -> Void)?

    func emit(_ activity: Activity) {
        let path = worktree.path.string
        switch activity {
        case .historyReading, .actionNotes: break
        case .historyLoaded(nil): Log.load.info("history loaded in \(path, privacy: .private)")
        case .historyLoaded(let duration?): Log.load.info("history refreshed in \(path, privacy: .private) in \(duration, privacy: .public)")
        case .logFailed(let error): Log.load.error("history failed in \(path, privacy: .private): \(Log.kind(of: error), privacy: .public) \(String(describing: error), privacy: .private)")
        case .refsFailed(let error): Log.load.error("refs failed in \(path, privacy: .private): \(Log.kind(of: error), privacy: .public) \(String(describing: error), privacy: .private)")
        case .worktreeSelected(let selected): Log.window.info("worktree selected \(selected.path.string, privacy: .private)")
        case .worktreeRemoved(let removed, let replacement): Log.window.notice("worktree \(removed.path.string, privacy: .private) disappeared, showing \(replacement.path.string, privacy: .private)")
        }
        onActivity?(activity)
    }

    /// Everything the repository's worktrees share: refs, remotes, stashes, config.
    var repository: Repository { state.repository }
    /// The worktree the tab shows, as the last read listed it; rebound when the tab moves to another worktree of the same repository.
    var worktree: Worktree { state.worktree }
    package internal(set) var loadTask: Task<Void, Never>?
    package var isLoading: Bool { loadTask != nil }
    /// Why the last read got no refs. The read ends with it instead of the loaded history, which would hide it at once.
    var refsError: Error?
    /// The in-place refresh under way; a newer one cancels it, so only the latest read applies.
    var runningRefresh: RunningRefresh?
    /// The gathering of the other worktrees' change counters still running; a newer one replaces it, so older counters never land after newer ones.
    var worktreeStatusTask: Task<Void, Never>?

    /// `pullRequests` answers for the branches' pull requests; without one the tab shows none.
    package init(worktree: Worktree, historyOrder: HistoryOrder, pullRequests: (any PullRequestSource)? = nil) {
        repositoryContext = RepositoryContext(worktree: worktree, historyOrder: historyOrder, pullRequests: pullRequests)
        repositoryContext.loader = self
        state.remoteTags.onChange = { [weak self] in self?.onChange?(.remoteTagsChanged) }
        state.pullRequests.onChange = { [weak self] in self?.onChange?(.pullRequestsChanged) }
    }

    /// Reads the history again in another order; the same order changes nothing.
    package func setHistoryOrder(_ order: HistoryOrder) {
        guard order != history.order else { return }
        history.order = order
        load(focus: .keepSelection)
    }

    func apply(_ read: RepositorySnapshot, status: RepositoryStatus?, operationProgress: OperationProgress?) {
        if state.apply(read, status: status, operationProgress: operationProgress) {
            onChange?(.snapshotChanged)
        }
    }

    /// Asks the remotes whose answer about their tags is missing or stale; the answers arrive as `remoteTagsChanged`. Local tags already follow the snapshot.
    package func reloadRemoteTags() async {
        let log = await repository.commandLog
        guard !Task.isCancelled else { return }
        state.remoteTags.refresh(remotes: snapshot.remotes, commandLog: log)
        onChange?(.remoteTagsChanged)
    }

    /// Asks for the branches' pull requests when they are due; `force` after events that may have changed them, such as a fetch, the app's activation or a sign-in.
    package func refreshPullRequests(force: Bool) {
        state.pullRequests.refresh(snapshot, force: force)
    }

    /// The accounts changed: what the old ones answered goes, and the new ones are asked.
    package func reloadPullRequests() {
        state.pullRequests.discard()
        refreshPullRequests(force: true)
    }

    /// The tab closed: a log still streaming and a refresh under way stop.
    package func close() {
        if loadTask != nil { Log.load.info("history load cancelled, tab closed: \(self.worktree.path.string, privacy: .private)") }
        loadTask?.cancel()
        loadTask = nil
        runningRefresh?.task.cancel()
        worktreeStatusTask?.cancel()
    }

    /// Shows another worktree of the same repository in place.
    package func switchWorktree(to worktree: Worktree) {
        if !state.isCurrent(worktree) {
            loadTask?.cancel()
            runningRefresh?.task.cancel()
        }
        state.select(worktree)
        onChange?(.worktreeSwitched(worktree))
        onChange?(.snapshotChanged)
        Task {
            emit(.worktreeSelected(worktree))
            await refresh(focus: .current)
        }
    }

    /// Repeat the read in the replacement if its worktree disappears before it finishes.
    func readWorktree<Value>(_ read: (Worktree) async -> Value) async -> Value? {
        _ = await replaceRemovedWorktree()
        while !Task.isCancelled {
            let value = await read(worktree)
            let replaced = await replaceRemovedWorktree()
            guard !Task.isCancelled else { return nil }
            if !replaced { return value }
        }
        return nil
    }

    private func replaceRemovedWorktree() async -> Bool {
        guard !Task.isCancelled, let replacement = await repository.replacement(for: worktree), !Task.isCancelled else { return false }
        let removed = worktree
        state.select(replacement)
        onChange?(.worktreeSwitched(replacement))
        onChange?(.snapshotChanged)
        emit(.worktreeRemoved(removed, replacement: replacement))
        onChange?(.worktreeReplaced(replacement))
        return true
    }
}

// MARK: - After actions

extension RepositoryLoader {
    package func setNotes(_ notes: [StatusLine.Note]) {
        emit(.actionNotes(notes))
    }

    package func refresh(notes: [StatusLine.Note], focus: HistoryFocusBehavior) async {
        setNotes(notes)
        await refresh(focus: focus)
    }

    func fetchDidFinish(_ note: StatusLine.Note) async {
        await loadLastFetch()
        await refresh(notes: [note], focus: .keepPlace)
        refreshPullRequests(force: true)
    }
}
