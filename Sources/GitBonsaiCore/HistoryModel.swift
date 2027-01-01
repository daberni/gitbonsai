import Foundation
import GitEngine
import GraphLayout

/// The history of one tab: the streamed commits with their layout, the working directory row on top and what HEAD reaches.
///
/// It reads the log in two ways: streaming it on the first load, and as a refresh that reuses the loaded commits as long as every starting point is loaded. A refresh is prepared off to the side and applied in one step, so the table never shows a half-built history.
@MainActor
package final class HistoryModel {
    // MARK: Loaded rows

    private var loaded = HistoryRows()
    package var commits: [Commit] { loaded.commits }
    package var commitCount: Int { loaded.commitCount }
    package var rows: [GraphRow] { loaded.rows }
    package var kinds: [HistoryRows.Kind] { loaded.kinds }
    package private(set) var maxLaneCount = 1

    /// While a file is edited, the row stays from the next read on although a save left no changes.
    package var keepsWorkingDirectoryRow = false

    /// The lane of the strand between the working directory row and HEAD, and HEAD's row.
    package var wipStrand: (lane: Lane, headRow: Int)? { loaded.workingDirectory.map { ($0.lane, $0.headRow) } }

    package func rowIndex(of commitID: ObjectName) -> Int? { loaded.rowIndex(of: commitID) }

    /// The row of the uncommitted changes, while there are any.
    package var workingDirectoryRow: Int? { loaded.wipRow }

    // MARK: What the rows were loaded from

    /// The order the loaded history is in; a different choice in the settings reads it again.
    var order: HistoryOrder
    /// How long the last full read of the log took; nil until one finished.
    package private(set) var loadDuration: Duration?
    /// The commit the current layout keeps the leftmost lane for.
    private var layoutHead: ObjectName?
    /// The history starting points the loaded commits were last checked against; nil until a refresh checked them after a load.
    private var checkedTips: Set<ObjectName>?
    /// Whether this tab already asked git to write a missing commit-graph file.
    private var hasCheckedCommitGraph = false
    /// What the working directory row and the stash rows show, so a refresh redraws them only when it changed.
    private var shownContent = RowContent()

    init(order: HistoryOrder) {
        self.order = order
    }

    /// Forgets everything loaded before the log is read again.
    func reset() {
        loaded = HistoryRows()
        checkedTips = nil
        shownContent = RowContent()
        reachableCache = nil
        descendantsCache = nil
        reachableFromHead = []
        maxLaneCount = 1
    }

    // MARK: Reachability

    private var reachableFromHead: Set<ObjectName> = []
    private var reachableCache: (key: ReachableKey, set: Set<ObjectName>)?
    private var descendantsCache: (key: ReachableKey, set: Set<ObjectName>)?

    private struct ReachableKey: Equatable {
        let target: ObjectName
        let commits: Int
        let tips: Set<ObjectName>?
    }

    package func isReachableFromHead(_ commitID: ObjectName) -> Bool {
        reachableFromHead.isEmpty || reachableFromHead.contains(commitID)
    }

    func computeReachability(head: ObjectName?) {
        guard let head else { return }
        reachableFromHead = loaded.reachable(from: head)
    }

    /// The same target is asked for several times in a row; the walk is linear in the loaded history, so its result is kept while the history holds the same commits: the same starting points reach the same commits, and the count follows a load still streaming.
    package func reachable(from sha: ObjectName) -> Set<ObjectName> {
        let key = ReachableKey(target: sha, commits: loaded.commitCount, tips: checkedTips)
        if let cached = reachableCache, cached.key == key { return cached.set }
        let set = loaded.reachable(from: sha)
        reachableCache = (key, set)
        return set
    }

    /// The loaded commits whose history contains `sha`. All git log orders put parents after their children.
    func descendants(of sha: ObjectName) -> Set<ObjectName> {
        let key = ReachableKey(target: sha, commits: loaded.commitCount, tips: checkedTips)
        if let cached = descendantsCache, cached.key == key { return cached.set }
        var result: Set<ObjectName> = [sha]
        for commit in commits.reversed() where commit.parents.contains(where: result.contains) {
            result.insert(commit.id)
        }
        descendantsCache = (key, result)
        return result
    }

    // MARK: Streaming

    /// A change of the rows while the log streams in.
    enum StreamChange {
        /// A batch arrived at the end.
        case appended(Range<Int>)
        /// The working directory row appeared above rows already shown.
        case shifted
    }

    /// Streams the first load into the rows; `head` is what the log was started from. `opening` ends once the first screenful of rows is laid out, or with the load when the history is shorter.
    func stream(_ running: LogLoader.Running, head: ObjectName?, content: RowContent, opening: Signposts.Interval, onChange: (StreamChange) -> Void, onProgress: (Duration) -> Void) async -> LogLoader.Outcome {
        layoutHead = head
        shownContent = content
        let status = content.status
        let start = ContinuousClock.now
        var opened = false
        defer { if !opened { opening.end("whole history") } }

        let outcome = await LogLoader.stream(running, onBatch: { batch in
            let range = loaded.append(batch.commits, rows: batch.rows, kinds: batch.kinds)
            maxLaneCount = batch.maxLaneCount
            onChange(.appended(range))
            if !opened, loaded.commitCount >= LogLoader.firstScreenful {
                opened = true
                opening.end("\(LogLoader.firstScreenful) rows")
            }
            // HEAD arrived in this batch: the new first row shifts every row that is already on screen.
            if loaded.wipRow == nil, insertWipRow(into: &loaded, status: status) { onChange(.shifted) }
        }, onProgress: {
            onProgress(start.duration(to: .now))
        })

        // Without any commit no batch arrived to put the working directory row on.
        if loaded.wipRow == nil, outcome.isFinished, insertWipRow(into: &loaded, status: status) { onChange(.shifted) }
        if outcome.isFinished { loadDuration = start.duration(to: .now) }
        return outcome
    }

    /// Once per tab and after the first load, so it never competes with it; the next load streams from the graph.
    func writeCommitGraphOnce(of repository: Repository) {
        guard !hasCheckedCommitGraph else { return }
        hasCheckedCommitGraph = true
        // Not at background priority: on a busy Mac such a thread can stand still for minutes inside a kernel call, such as the start of git, and hold up the other gits of the app meanwhile.
        Task.detached(priority: .utility) { await Signposts.measure("commitGraph.write", repository.commonDirectory.string) { await repository.writeCommitGraphIfMissing() } }
    }

    /// Uncommitted changes always show as the first row, also on a branch that has no commit yet; `keepsWorkingDirectoryRow` shows it without any.
    @discardableResult
    private func insertWipRow(into rows: inout HistoryRows, status: RepositoryStatus?) -> Bool {
        guard let status, keepsWorkingDirectoryRow || !status.entries.isEmpty else { return false }
        return rows.insertWorkingDirectoryRow(head: status.head?.commit)
    }

    // MARK: Refreshing

    /// A refreshed history, ready to replace the shown one.
    struct Update {
        fileprivate let next: HistoryRows
        fileprivate let laneCount: Int
        fileprivate let tips: Set<ObjectName>
        fileprivate let head: ObjectName?
        fileprivate let historyMoved: Bool
        fileprivate let layoutDiff: HistoryRowDiff?
        fileprivate let content: RowContent
        fileprivate let loadDuration: Duration?
    }

    /// After a checkout, a reset or a worktree switch the commits are mostly the same: HEAD, the working directory and the refs moved.
    /// So nothing is read from the log as long as every tip is loaded: commits no tip reaches anymore leave, and the rest are laid out again when HEAD or the commits changed. A new tip, such as a new commit or stash, reads the whole log into rows of their own.
    /// Throws `CancellationError` when the log was cancelled and git's error when it could not be read to its end.
    func prepare(snapshot: RepositorySnapshot, status: RepositoryStatus?, in worktree: Worktree) async throws -> Update {
        var next = loaded
        next.removeWorkingDirectoryRow()
        var laneCount = maxLaneCount
        var duration: Duration?
        let head = status?.head?.commit
        let worktreeHeads = snapshot.detachedHeads
        let stashesByCommit = snapshot.stashesByCommit

        // A new commit, stash or a worktree HEAD that no branch contains is not loaded and needs the log.
        let tips = HistoryRefresh.tips(refs: snapshot.refs, head: head, stashCommits: stashesByCommit.keys, worktreeHeads: worktreeHeads)
        // With the same starting points and HEAD, the loaded commits, their layout and what HEAD reaches stay as they are; on a large history the walks cost hundreds of milliseconds.
        let historyMoved = tips != checkedTips || head != layoutHead
        if historyMoved {
            let loadedCommits = next.commits
            switch await Task.detached(operation: { HistoryRefresh.plan(loaded: loadedCommits, tips: tips) }).value {
            case .reload:
                (next, laneCount, duration) = try await readLog(in: worktree, head: head, stashesByCommit: stashesByCommit, worktreeHeads: worktreeHeads)
            case .keep(let dropping):
                if !dropping.isEmpty {
                    next.remove(dropping)
                    // The rest can move in git's order once commits left it, so git names the order again; without it the whole log is read.
                    if let gitOrder = try? await worktree.historyOrder(order, stashCommits: stashesByCommit.keys.sorted(), worktreeHeads: worktreeHeads) {
                        next.reorder(as: gitOrder)
                    } else {
                        (next, laneCount, duration) = try await readLog(in: worktree, head: head, stashesByCommit: stashesByCommit, worktreeHeads: worktreeHeads)
                    }
                }
                // HEAD's strand owns the leftmost lane, so a HEAD on another commit means another layout of the same commits.
                if head != layoutHead || !dropping.isEmpty {
                    let result = await LogLoader.relayout(next.commits, head: head, stashesByCommit: stashesByCommit)
                    next.replaceRows(result.rows)
                    laneCount = result.maxLaneCount
                }
            }
        }
        insertWipRow(into: &next, status: status)

        // Comparing every row is linear in the history; it runs off the main actor.
        let shownRows = loaded.rows
        let nextRows = next.rows
        let layoutDiff = await Task.detached { HistoryRowDiff.between(shownRows, nextRows) }.value
        return Update(next: next, laneCount: laneCount, tips: tips, head: head, historyMoved: historyMoved, layoutDiff: layoutDiff, content: RowContent(status: status, stashes: stashesByCommit), loadDuration: duration)
    }

    /// Swaps the prepared rows in and returns what the table has to redraw: nil when rows that stayed changed their order. `update` must be prepared from the rows shown now.
    func apply(_ update: Update) -> HistoryRowDiff? {
        if update.historyMoved {
            checkedTips = update.tips
            layoutHead = update.head
        }
        if let duration = update.loadDuration { loadDuration = duration }
        loaded = update.next
        maxLaneCount = update.laneCount
        if update.historyMoved { computeReachability(head: update.head) }
        let redrawn = update.content.rows(differingFrom: shownContent)
        shownContent = update.content
        return Self.rowDiff(update.layoutDiff, to: update.next, redrawing: redrawn)
    }

    /// Reads the whole log into rows of their own while the table keeps showing the current ones.
    private func readLog(in worktree: Worktree, head: ObjectName?, stashesByCommit: [ObjectName: StashEntry], worktreeHeads: [ObjectName]) async throws -> (HistoryRows, Int, Duration?) {
        let start = ContinuousClock.now
        let loader = LogLoader(worktree: worktree, stashesByCommit: stashesByCommit, head: head, worktreeHeads: worktreeHeads, order: order)
        var read = HistoryRows()
        var laneCount = 1
        let outcome = await loader.stream { batch in
            _ = read.append(batch.commits, rows: batch.rows, kinds: batch.kinds)
            laneCount = batch.maxLaneCount
        }
        switch outcome {
        case .finished: return (read, laneCount, start.duration(to: .now))
        case .cancelled: throw CancellationError()
        case .failed(let error): throw error
        }
    }

    /// Besides the rows the layout changed, the rows in `redrawn` whose content changed; inserted rows draw anyway.
    private static func rowDiff(_ layoutDiff: HistoryRowDiff?, to next: HistoryRows, redrawing redrawn: [ObjectName]) -> HistoryRowDiff? {
        guard var diff = layoutDiff else { return nil }
        for id in redrawn {
            guard let row = next.rowIndex(of: id), !diff.inserted.contains(row) else { continue }
            diff.changed.insert(row)
        }
        return diff
    }
}

/// What the working directory row and the stash rows show besides the layout: the status and each stash's place in the stash list.
/// Redrawing them on every refresh costs tens of milliseconds on the main actor when the table is scrolled far from them.
struct RowContent: Equatable {
    var status: RepositoryStatus?
    var stashSelectors: [ObjectName: String] = [:]

    init(status: RepositoryStatus? = nil, stashes: [ObjectName: StashEntry] = [:]) {
        self.status = status
        stashSelectors = stashes.mapValues(\.selector)
    }

    /// The rows that show something else than they did with `earlier`.
    func rows(differingFrom earlier: RowContent) -> [ObjectName] {
        let wip = status == earlier.status ? [] : [HistoryRows.wipID]
        return wip + stashSelectors.filter { earlier.stashSelectors[$0.key] != $0.value }.map(\.key)
    }
}
