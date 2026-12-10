import Foundation
import GitBonsaiCore
import GitEngine
import Hosting
import System

/// Presents a repository tab’s current state and combines read progress with the last action’s feedback.
@MainActor
final class RepositoryViewModel {
    let loader: RepositoryLoader
    let repositoryName: String
    private(set) var statusLine = StatusLine()
    var onStatusLine: ((StatusLine) -> Void)?
    private let settingsObservers = NotificationObservers()

    var state: RepositoryState { loader.state }

    /// The row that stands for where the working tree is: its uncommitted changes if there are any, otherwise HEAD.
    var currentRow: Int? { state.history.rowIndex(of: HistoryRows.wipID) ?? state.headSHA.flatMap { state.history.rowIndex(of: $0) } }

    /// Shared by every worktree, so git still runs there after the shown worktree was removed.

    init(worktree: Worktree, settings: AppSettings, pullRequests: (any PullRequestSource)? = nil) {
        loader = RepositoryLoader(worktree: worktree, historyOrder: settings.historyOrder, pullRequests: pullRequests)
        repositoryName = worktree.repository.name
        loader.onActivity = { [weak self] activity in self?.show(activity) }
        // Only its own settings: another instance, such as a test's, changing its order is none of this tab's business.
        settingsObservers.observe(AppSettings.didChange, object: settings) { [weak self, weak settings] in
            guard let settings else { return }
            self?.loader.setHistoryOrder(settings.historyOrder)
        }
    }

    /// Replaces the last action’s feedback while refreshing. An empty list clears it.
    private func show(_ activity: RepositoryLoader.Activity) {
        switch activity {
        case .historyReading(let duration):
            statusLine.summary = .reading(commits: state.history.commits.count, elapsed: duration)
        case .historyLoaded(let refresh):
            statusLine.summary = .loaded(commits: state.history.commitCount, lanes: state.history.maxLaneCount, stashes: state.snapshot.stashes.count, elapsed: state.history.loadDuration, refresh: refresh)
        case .logFailed(let error):
            statusLine.summary = .logFailed(error)
        case .refsFailed(let error):
            statusLine.summary = .refsFailed(error)
        case .actionNotes(let notes):
            statusLine.notes = notes
        case .worktreeSelected(let worktree):
            statusLine.notes = [.showingWorktree(worktree.path.name)]
        case .worktreeRemoved(let removed, let replacement):
            statusLine.notes = [.replacedWorktree(removed: removed.path.name, shown: replacement.path.name)]
        }
        onStatusLine?(statusLine)
    }
}
