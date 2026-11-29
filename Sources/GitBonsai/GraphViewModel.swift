import Foundation
import GitEngine
import GraphLayout

/// Owns everything one repository window shows: the streamed commit list with its layout, refs, stashes, worktrees and the working directory status.
///
/// It coordinates the parts: `LogLoader` streams the history into `HistoryRows`, `RefLoader` and `WorktreeLoader` read the rest.
@MainActor
final class GraphViewModel {
    enum RowKind: Sendable { case commit, merge, stash, wip }

    /// Which row the history shows once a refresh rebuilt its rows.
    enum Focus: Equatable {
        /// The selected commit stays selected at the same place on screen, as long as it is still in the history.
        case keepSelection
        /// Nobody asked to look elsewhere, as after a fetch: like `keepSelection`, but when the selected commit left the history the view stays where it was and nothing else is selected.
        case keepPlace
        /// The action moved the working tree on purpose, such as a checkout or applying a stash: the uncommitted changes or HEAD are selected and HEAD is brought into view.
        case current
        /// The action may have moved HEAD, such as a reset, pull, rebase or undo: `current` when HEAD is on another commit afterwards, else `keepSelection`.
        case followHead
        /// The action moved HEAD away from `from`, such as a pull: a selection on that commit moves to the new HEAD, any other selection stays. `from` is read before git runs, since a refresh from the file watcher can take in the new HEAD first.
        case followSelectedHead(from: ObjectName?)
    }

    static let wipID = HistoryRows.wipID

    var history = HistoryRows()
    var commits: [Commit] { history.commits }
    var rows: [GraphRow] { history.rows }
    var kinds: [RowKind] { history.kinds }
    // Only real changes count, so a reconcile that read the same state leaves the sidebar alone.
    var refs = RefListing() { didSet { if refs != oldValue { sidebarChanges += 1 } } }
    var refsByCommit: [ObjectName: [Ref]] = [:]
    var stashes: [StashEntry] = [] { didSet { if stashes != oldValue { sidebarChanges += 1 } } }
    var stashesByCommit: [ObjectName: StashEntry] = [:]
    var worktrees: [WorktreeInfo] = [] {
        didSet {
            guard worktrees != oldValue else { return }
            sidebarChanges += 1
            updateBranchesInOtherWorktrees()
        }
    }
    var status: RepositoryStatus? { didSet { if status != oldValue { sidebarChanges += 1 } } }
    /// The folder of the repository's main worktree, whichever worktree the tab shows.
    let repositoryName: String
    var lastFetch: Date?
    /// The last local operation the status line's Undo can take back.
    var undoOffer: UndoOffer?
    private(set) var isFetching = false {
        didSet { if isFetching != oldValue { onChange?(.fetchActivity) } }
    }
    /// git's first line from the last fetch while it failed; nil once a fetch succeeded.
    private(set) var lastFetchFailure: String?
    /// The fetch, pull or push running in this tab.
    let remoteActivity = RemoteActivity()
    var statusLine = StatusLine(summary: String(localized: "history.status.loading", defaultValue: "Loading…", bundle: .module))
    var isLoading = false
    var maxLaneCount = 1

    /// What changed, in the order it happened; the tab routes each change to the parts that show it.
    enum Change {
        /// A batch of the streamed history arrived at the end.
        case rowsAppended(Range<Int>)
        /// The working directory row appeared while commits were still streaming in.
        case rowsShifted
        /// All rows were dropped before a reload; the table has to forget them and, once the reload finished, show the focus.
        case reset(Focus)
        /// A refresh swapped in new rows at once: the difference to the rows shown before, nil when rows that stayed changed their order.
        case rowsRebuilt(HistoryRowDiff?, Focus)
        /// The refs were read while the history was still loading.
        case refsRead
        /// The worktree list or the worktrees' change counters were read.
        case worktreesRead
        /// The first load knows refs and worktrees, so the sidebar can be built.
        case sidebarReady
        /// A load or a refresh read the whole repository: status, refs, stashes, worktrees and what HEAD reaches.
        case repositoryRead
        case statusLine(String)
        /// A fetch started or ended, also one started by the auto fetch.
        case fetchActivity
        /// The shown worktree was removed outside the app and the tab moved to another one; the path is the new working tree.
        case worktreeReplaced(String)
    }

    /// The one observer of the changes, the tab's view controller.
    var onChange: ((Change) -> Void)?

    /// Everything the repository's worktrees share: refs, remotes, stashes, config.
    let repository: Repository
    /// The working tree the tab shows; rebound when the tab moves to another worktree of the same repository.
    private(set) var worktree: Worktree
    /// The commit the current layout keeps the leftmost lane for.
    var layoutHead: ObjectName?
    var loadTask: Task<Void, Never>?
    var loadDuration = ""
    /// Counted live, because a refresh can drop commits and lay them out again.
    var loadedSummary: String { [String(localized: "common.commitCount", defaultValue: "\(history.commitCount) commits", bundle: .module), String(localized: "history.status.lanes", defaultValue: "\(maxLaneCount) lanes", bundle: .module, comment: "Status line: lanes of the commit graph"), String(localized: "history.status.stashes", defaultValue: "\(stashes.count) stashes", bundle: .module), String(localized: "history.status.loadedIn", defaultValue: "loaded in \(loadDuration)", bundle: .module, comment: "Status line: how long reading the history took, e.g. 26 ms")].joined(separator: " · ") }
    var reachableFromHead: Set<ObjectName> = []
    private var sidebarChanges = 0
    /// Counts the loads and refreshes that read the whole repository; what depends on more than the view model's state, such as remotes, upstream or a running operation, is read again only when it changes.
    var readRevision = 0
    var hasSidebarContent = false
    var inPlaceRefreshes = 0
    /// Counts the in-place refreshes started and the newest one applied, so that one which read the repository earlier never replaces the rows of a later one.
    var startedRefreshes = 0
    var appliedRefresh = 0
    /// Counts full reloads; a refresh that began before one drops its rows.
    var loadGeneration = 0
    /// The gathering of the other worktrees' change counters still running; a newer one replaces it, so older counters never land after newer ones.
    var worktreeStatusTask: Task<Void, Never>?
    /// The tab's writes, one at a time; `write` queues each.
    let writes: WriteQueue
    /// The history starting points the loaded commits were last checked against; nil until a refresh checked them after a load.
    var checkedTips: Set<ObjectName>?
    /// The worktrees' detached HEADs the loaded history starts from besides refs, HEAD and stashes.
    var logWorktreeHeads: [ObjectName] = []
    /// The order the loaded history is in; a different choice in the settings reads it again.
    private(set) var historyOrder: HistoryOrder
    private let observers = NotificationObservers()
    /// Whether this tab already asked git to write a missing commit-graph file.
    var hasCheckedCommitGraph = false

    /// Changes whenever something the sidebar shows changed. Nil until the first load knows the refs, the worktrees and their counters, so the sidebar is built once with all of them.
    var sidebarRevision: Int? { hasSidebarContent ? sidebarChanges : nil }

    /// The lane of the strand between the working directory row and HEAD, and HEAD's row.
    var wipStrand: (lane: Lane, headRow: Int)? { history.workingDirectory.map { ($0.lane, $0.headRow) } }
    /// The row that stands for where the working tree is: its uncommitted changes if there are any, otherwise HEAD.
    var currentRow: Int? { history.wipRow ?? headSHA.flatMap { rowIndex(of: $0) } }

    /// Shared by every worktree, so git still runs there after the shown worktree was removed.
    var commonDirectory: String { repository.commonDirectory }

    private let settings: AppSettings

    init(worktree: Worktree, settings: AppSettings, writes: WriteQueue = WriteQueue()) {
        self.writes = writes
        repository = worktree.repository
        self.worktree = worktree
        self.settings = settings
        historyOrder = settings.historyOrder
        repositoryName = worktree.repository.name
        // Only its own settings: another instance, such as a test's, changing its order is none of this tab's business.
        observers.observe(AppSettings.didChange, object: settings) { [weak self] in self?.followHistoryOrder() }
    }

    private func followHistoryOrder() {
        guard settings.historyOrder != historyOrder else { return }
        historyOrder = settings.historyOrder
        reload()
    }

    var headSHA: ObjectName? { status?.head?.commit }
    var currentBranch: Ref? { status?.head?.branch }
    /// The remote-tracking branch the checked-out branch follows, from the ref listing.
    var currentUpstream: Ref? { currentBranch.flatMap { refs.branch($0)?.upstream?.trackingBranch } }

    /// Whether `ref` is the branch this tab's worktree has checked out.
    func isCheckedOut(_ ref: Ref) -> Bool { ref.kind == .branch && ref == currentBranch }

    /// The commit `ref` points to, peeled for a tag; nil for a ref the last read did not list.
    func commit(of ref: Ref) -> ObjectName? { refs.commit(of: ref) }

    /// Full ref names of branches checked out in a worktree other than this window's. Kept, since every history row asks while it draws and resolving paths costs file system calls.
    private(set) var branchesInOtherWorktrees: [Ref: Worktree] = [:]
    /// This tab's worktree as the worktree list reads it, which knows whether it is the main one; nil before the first listing.
    private(set) var listedWorktree: Worktree?

    /// Worktrees other than this window's with a detached HEAD, by that commit; their pills mark commits no ref names.
    private(set) var detachedWorktreesByCommit: [ObjectName: [Worktree]] = [:]

    private func updateBranchesInOtherWorktrees() {
        var result: [Ref: Worktree] = [:]
        listedWorktree = worktrees.first { isCurrent($0.worktree) }?.worktree
        var detached: [ObjectName: [Worktree]] = [:]
        for info in worktrees where !isCurrent(info.worktree) {
            switch info.worktree.head {
            case .branch(let branch, _)?: result[branch] = info.worktree
            case .detached(let commit)? where !info.worktree.isPrunable: detached[commit, default: []].append(info.worktree)
            default: break
            }
        }
        branchesInOtherWorktrees = result
        detachedWorktreesByCommit = detached
    }

    enum CheckoutOutcome {
        case done
        /// The switch happened, but the carried changes conflict there; they stay in the stash `CarriedChangesConflict` names.
        case changesLeftInStash(CarriedChangesConflict)
        case failed(String)
    }

    /// The working tree this tab shows, as opposed to the repository's other worktrees.
    func isCurrent(_ worktree: Worktree) -> Bool {
        URL(fileURLWithPath: worktree.path).resolvingSymlinksInPath().path == URL(fileURLWithPath: self.worktree.path).resolvingSymlinksInPath().path
    }

    func rowIndex(of commitID: ObjectName) -> Int? {
        history.rowIndex(of: commitID)
    }

    func isReachableFromHead(_ commitID: ObjectName) -> Bool {
        reachableFromHead.isEmpty || reachableFromHead.contains(commitID)
    }

    /// The tab closed: a log still streaming and a refresh under way stop.
    func close() {
        observers.removeAll()
        loadTask?.cancel()
        loadGeneration += 1
    }

    // MARK: Actions

    func checkout(_ target: CheckoutTarget) async -> CheckoutOutcome {
        setNote(String(localized: "history.status.switching", defaultValue: "Switching…", bundle: .module, comment: "Status line while checking out"))
        let start = ContinuousClock.now
        do {
            let worktree = worktree
            try await write(undo: target.undoScope, operation: "git switch") { try await worktree.checkout(target, stashMessage: target.stashMessage) }
            await refresh(note: "git switch \(elapsed(since: start))", focus: .current)
            return .done
        } catch let conflict as CarriedChangesConflict {
            await refresh(note: nil, focus: .current)
            return .changesLeftInStash(conflict)
        } catch let error as GitError {
            // A failed attempt may still have moved things, for instance a fast-forward that switched but could not move the branch.
            await refresh(note: nil)
            return .failed(error.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            setNote(nil)
            return .failed("\(error)")
        }
    }

    /// Shows another worktree of the same repository in place.
    func switchWorktree(to worktree: Worktree) {
        self.worktree = worktree
        updateBranchesInOtherWorktrees()
        Task { await refresh(note: worktreeShownNote(path: worktree.path), focus: .current) }
    }

    /// The listed worktree at `path`, as the sidebar and the menus name it.
    func listedWorktree(at path: String) -> Worktree? {
        worktrees.first { $0.worktree.path == path }?.worktree
    }

    /// The status line after the tab moved to another worktree, so a switch is never silent.
    func worktreeShownNote(path: String) -> String {
        let folder = (path as NSString).lastPathComponent
        return String(localized: "history.status.worktreeShown", defaultValue: "Showing worktree \(folder)", bundle: .module, comment: "Status line after the tab switched to another worktree; the argument is its folder name.")
    }

    /// A worktree removed outside the app, such as by `git worktree remove` in a terminal, fails every git call run in it. The tab then moves to the main worktree before reading, so it never keeps showing, or running git in, a folder that is gone.
    func replaceRemovedWorktree() async {
        let shown = worktree.path
        guard let replacement = await repository.replacement(for: worktree), worktree.path == shown else { return }
        worktree = replacement
        updateBranchesInOtherWorktrees()
        let removed = (shown as NSString).lastPathComponent
        let shownNow = (replacement.path as NSString).lastPathComponent
        setNote(String(localized: "history.status.worktreeRemoved", defaultValue: "Worktree \(removed) was removed; showing \(shownNow)", bundle: .module, comment: "Status line after the shown worktree was removed outside the app: removed folder, folder shown now"))
        onChange?(.worktreeReplaced(replacement.path))
    }

    /// Runs one fetch variant; the status line names the command and its duration. Returns git's error so the caller can show its message.
    /// New remote commits only enter the history through the log, so the fetch ends with an in-place refresh, which reads it when a ref points at a commit that is not loaded. A failed fetch may still have moved some refs.
    /// A `background` fetch, such as the automatic one, only shows in the fetch state, not on the Fetch button. A cancelled fetch is no failure and returns nil.
    func fetch(_ variant: FetchVariant, background: Bool = false) async -> Error? {
        if !background, remoteActivity.isRunning(.fetch) { return nil }
        return await remoteActivity.run(.fetch, background: background) { [self] in await performFetch(variant) }
    }

    private func performFetch(_ variant: FetchVariant) async -> Error? {
        setNote("\(variant.commandLine) …")
        isFetching = true
        let interval = Signposts.begin("fetch", variant.commandLine)
        defer {
            isFetching = false
            interval.end()
        }
        let start = ContinuousClock.now
        do {
            try await repository.fetch(variant)
            lastFetchFailure = nil
            await loadLastFetch()
            // A fetch moves no local branch and no HEAD, so it never takes the view to HEAD, whether the user or the timer started it.
            await refresh(note: "\(variant.commandLine) \(elapsed(since: start))", focus: .keepPlace)
            return nil
        } catch is CancellationError {
            await refreshAfterCancel(variant.commandLine, focus: .keepPlace)
            return nil
        } catch {
            await loadLastFetch()
            let message = (error as? GitError)?.stderr.split(separator: "\n").first.map(String.init) ?? "\(error)"
            lastFetchFailure = message
            await refresh(note: String(localized: "history.status.failedAfter", defaultValue: "\(variant.commandLine) failed after \(elapsed(since: start)): \(message)", bundle: .module, comment: "Status line: git command, duration, git's error"), focus: .keepPlace)
            return error
        }
    }

    /// Refreshes after the user cancelled a remote operation, which may have moved refs already. The refresh runs outside the cancelled task, whose git calls would stop at once.
    func refreshAfterCancel(_ commandLine: String, focus: Focus = .keepSelection) async {
        let note = String(localized: "history.status.cancelled", defaultValue: "\(commandLine) cancelled", bundle: .module, comment: "Status line: git command the user cancelled")
        await Task { @MainActor in await refresh(note: note, focus: focus) }.value
    }
}

/// `ActionRunner` refreshes the tab and records undo through the view model.
extension GraphViewModel: ActionContext {}
