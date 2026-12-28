import GitBonsaiCore
import System
import AppKit
import GitEngine

/// Reconciles a repository tab with its repository: when it becomes the visible tab, when the app becomes active, and when its files change on disk.
/// Changes made in a terminal, an editor or another worktree show up without a click. Tabs in the background wait until they are shown, which reconciles them anyway.
///
/// The refresh is local; fetching stays with `AutoFetchScheduler`, which listens to activation on its own.
@MainActor
final class TabReconciler {
    private let trace: TraceSink
    enum Trigger: String {
        case activation, visible, files
    }

    /// Activation, the window becoming key and a tab switch arrive within a few milliseconds; this long a pause lets them meet.
    private static let gatherDelay: Duration = .milliseconds(30)

    private let name: String
    private let refresh: () async -> RepositoryLoader.Reconciliation
    private let isVisible: () -> Bool
    /// Called after every run that reconciled the tab.
    var onReconciled: (() -> Void)?
    private var coalescer = RefreshCoalescer()
    private var triggers: [Trigger] = []
    private var isLoaded = false
    private var observer: NSObjectProtocol?
    private var watcher: RepositoryWatcher?
    /// Counts the watchers started, so a scope that is read after the tab moved on is dropped.
    private var watchGeneration = 0

    init(name: String, refresh: @escaping () async -> RepositoryLoader.Reconciliation, isVisible: @escaping () -> Bool, trace: TraceSink) {
        self.trace = trace
        self.name = name
        self.refresh = refresh
        self.isVisible = isVisible
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.request(.activation) }
        }
    }

    isolated deinit {
        observer.map(NotificationCenter.default.removeObserver)
        watcher?.stop()
    }

    /// Watches the working tree of `worktree` and the repository's git directories; replaces the watcher of a worktree the tab showed before.
    func watch(_ worktree: Worktree) {
        stopWatching()
        let generation = watchGeneration
        Task { [weak self] in
            guard let scope = try? await WatchScope.of(root: worktree.path, commonDirectory: worktree.repository.commonDirectory, gitPath: worktree.gitPath) else { return }
            guard let self, generation == watchGeneration else { return }
            let watcher = RepositoryWatcher(scope: scope) { [weak self] burst in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.received(burst, in: worktree) } }
            }
            watcher.start()
            self.watcher = watcher
            trace.note("watcher", "\(name): " + "watching \(scope.watchedPaths.map(\.string).joined(separator: ", "))")
        }
    }

    /// The tab closed: the stream stops before the tab goes away.
    private func stopWatching() {
        watchGeneration += 1
        guard let watcher else { return }
        watcher.stop()
        self.watcher = nil
        trace.note("watcher", "\(name): " + "stopped")
    }

    /// The tab closed: no watching, no reconciling, no following the app's activation any more.
    func stop() {
        stopWatching()
        isLoaded = false
        triggers = []
        observer.map(NotificationCenter.default.removeObserver)
        observer = nil
    }

    /// A burst that touched only files git ignores, such as a build's output, is no change. git decides by the rules as they are now, so an edited `.gitignore` applies at once.
    private func received(_ burst: RepositoryWatcher.Burst, in worktree: Worktree) {
        guard let files = burst.workingTreeFiles else { return filesChanged(burst) }
        Task { [weak self] in
            guard await !worktree.ignoresAll(files) else { return }
            self?.filesChanged(burst)
        }
    }

    /// A hidden tab only notes the change; becoming visible reconciles it.
    private func filesChanged(_ burst: RepositoryWatcher.Burst) {
        let visible = isVisible()
        trace.note("watcher", "\(name): " + "\(burst.events) events from \(burst.firstPath)\(visible ? "" : ", hidden: waits until shown")")
        if visible { request(.files) }
    }

    /// The first load finished; before it there is nothing to bring up to date.
    func loaded() {
        isLoaded = true
    }

    func request(_ trigger: Trigger) {
        guard isLoaded, isVisible() else { return }
        triggers.append(trigger)
        if coalescer.request() { schedule() }
    }

    private func schedule() {
        Task { [weak self] in
            try? await Task.sleep(for: Self.gatherDelay)
            await self?.run()
        }
    }

    private func traceReturn(_ triggers: [Trigger], outcome: String, since start: ContinuousClock.Instant) {
        let duration = start.duration(to: .now)
        let milliseconds = Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
        trace.note("returnRefresh", "\(name) [\(triggers.map(\.rawValue).joined(separator: ","))]: \(outcome) in \(String(format: "%.1f", milliseconds)) ms")
    }

    private func run() async {
        coalescer.begin()
        let gathered = triggers
        triggers = []
        let start = ContinuousClock.now
        // A tab that went into the background meanwhile reconciles when it comes back.
        guard isVisible() else {
            traceReturn(gathered, outcome: "skipped, hidden", since: start)
            if coalescer.finish() { schedule() }
            return
        }
        let outcome = await refresh()
        traceReturn(gathered, outcome: "\(outcome)", since: start)
        if outcome == .done { onReconciled?() }
        // A file change during the read may have come after it; that change is owed a run of its own.
        if coalescer.finish() { schedule() }
    }
}
