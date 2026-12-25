import GitBonsaiCore
import System
import AppKit
import GitEngine

/// Owns whether a repository tab is shown, what keeps it current while it is, and its end: the window it is shown in, questions waiting for it to be shown, file watching and automatic fetches.
/// Once closed, nothing of it runs any more and everything waiting for it is answered with nil.
@MainActor
final class TabLifecycle {
    /// The tab's content; its window is the tab's while the tab is the one its window shows.
    weak var view: NSView?
    private(set) var isClosed = false
    private let viewModel: RepositoryViewModel
    private var autoFetch: AutoFetchScheduler?
    private var reconciler: TabReconciler?
    /// Questions and reports that arrived while the tab was in the background, waiting for it to be shown.
    private var shownWaiters: [CheckedContinuation<NSWindow?, Never>] = []

    init(viewModel: RepositoryViewModel) {
        self.viewModel = viewModel
    }

    var window: NSWindow? { view?.window }
    var isVisible: Bool { window != nil }

    /// Starts keeping the tab current; called once the tab's parts exist.
    func start(autoFetch: AutoFetchScheduler, reconciler: TabReconciler) {
        guard !isClosed else { return }
        self.autoFetch = autoFetch
        self.reconciler = reconciler
    }

    /// Watches the working tree at `root`, replacing the watcher of the worktree shown before.
    func watch(root: FilePath) {
        guard !isClosed else { return }
        reconciler?.watch(root: root, commonDirectory: viewModel.state.repository.commonDirectory, gitPath: viewModel.state.repository.gitPath)
    }

    /// The first full load finished; reconciling and fetching may start.
    func loaded() {
        autoFetch?.loaded()
        reconciler?.loaded()
    }

    /// The tab became the one its window shows.
    func becameVisible() {
        guard !isClosed else { return }
        reconciler?.request(.visible)
        autoFetch?.becameVisible()
        resumeShownWaiters(with: window)
    }

    /// The tab's window, at once while it is shown, otherwise once the tab is shown again; nil when the tab is or gets closed first.
    func windowWhenShown() async -> NSWindow? {
        if let window { return window }
        guard !isClosed else { return nil }
        return await withCheckedContinuation { shownWaiters.append($0) }
    }

    /// The tab or its window closed: watching, reconciling, fetching, loading and the running git that reads objects stop, and waiting questions get no window.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        resumeShownWaiters(with: nil)
        reconciler?.stop()
        reconciler = nil
        autoFetch?.stop()
        autoFetch = nil
        viewModel.loader.close()
        viewModel.state.repository.endObjectReaders()
    }

    private func resumeShownWaiters(with window: NSWindow?) {
        let waiters = shownWaiters
        shownWaiters = []
        for waiter in waiters { waiter.resume(returning: window) }
    }
}
