import GitBonsaiCore
import AppKit
import GitEngine
import GraphLayout

/// Turns one row of the view model into what a history row draws.
@MainActor
enum HistoryRowModel {
    static func make(row index: Int, in viewModel: RepositoryViewModel, avatars: AvatarStore, isSelected: Bool, columns: HistoryColumns, search: CommitSearchViewModel) -> GraphRowContent {
        let commit = viewModel.state.history.commits[index]
        let kind = viewModel.state.history.kinds[index]
        let refs = viewModel.state.snapshot.refsByCommit[commit.id] ?? []
        let isDetachedHead = kind != .wip && viewModel.state.currentBranch == nil && commit.id == viewModel.state.headSHA
        let stash = viewModel.state.snapshot.stashesByCommit[commit.id]
        var wipCounts: GraphRowContent.WipCounts?
        if kind == .wip, let status = viewModel.state.status {
            let unstaged = status.unstaged
            let added = unstaged.filter { $0.isUntracked || $0.worktreeState == .added }.count
            let deleted = unstaged.filter { $0.worktreeState == .deleted }.count
            wipCounts = GraphRowContent.WipCounts(conflicts: status.openConflicts.count, changed: unstaged.count - added - deleted + status.resolvedConflicts.count, added: added, deleted: deleted, staged: status.staged.count)
        }
        let subject = stash.map { "\($0.selector): \($0.message)" } ?? commit.subject
        let isMatch = search.isMatch(row: index)
        return GraphRowContent(
            commit: commit,
            row: viewModel.state.history.rows[index],
            previous: index > 0 ? viewModel.state.history.rows[index - 1] : nil,
            next: index + 1 < viewModel.state.history.rows.count ? viewModel.state.history.rows[index + 1] : nil,
            kind: kind,
            previousKind: index > 0 ? viewModel.state.history.kinds[index - 1] : nil,
            wipLaneAbove: viewModel.state.history.wipStrand.flatMap { index >= 1 && index <= $0.headRow ? $0.lane : nil },
            wipLaneBelow: viewModel.state.history.wipStrand.flatMap { index < $0.headRow ? $0.lane : nil },
            pills: PillModel.pills(for: refs, in: viewModel.state.snapshot.refs, checkedOut: viewModel.state.currentBranch, snapshot: viewModel.state.snapshot, current: viewModel.state.worktree, at: kind == .wip ? nil : commit.id, detachedHead: isDetachedHead, pullRequest: viewModel.state.pullRequest(for:), remoteAvatar: { avatars.ownerAvatar(of: $0, among: viewModel.state.snapshot.remotes) }),
            isHead: isDetachedHead || refs.contains { viewModel.state.isCheckedOut($0) },
            dimmed: kind != .stash && !viewModel.state.history.isReachableFromHead(commit.id),
            isSelected: isSelected,
            subject: subject,
            wipCounts: wipCounts,
            isSearchMiss: !isMatch,
            avatar: kind == .commit ? avatars.image(email: commit.authorEmail, commit: commit.id.rawValue, in: viewModel.state.repository) : nil,
            avatarFallback: avatars.fallbackStyle,
            highlights: isMatch ? highlights(of: search.search, subject: subject, commit: commit) : GraphRowContent.Highlights(),
            columns: columns
        )
    }

    /// What a match shows of the query: its occurrences in the subject and author, and the SHA prefix it names.
    private static func highlights(of search: CommitSearch?, subject: String, commit: Commit) -> GraphRowContent.Highlights {
        guard let search else { return GraphRowContent.Highlights() }
        let shaLength = search.matchesSHA(commit.id) ? min(search.text.utf16.count, ObjectName.shortLength) : 0
        return GraphRowContent.Highlights(subject: search.occurrences(in: subject), author: search.occurrences(in: commit.authorName), shaPrefix: shaLength)
    }
}

/// What one history row draws: the commit, its strands and pills, and the state of the row.
struct GraphRowContent {
    var commit: Commit
    var row: GraphRow
    var previous: GraphRow?
    var next: GraphRow?
    var kind: HistoryRows.Kind
    var previousKind: HistoryRows.Kind?
    /// Lane of the strand between the working directory row and HEAD where it enters and where it leaves this row.
    var wipLaneAbove: Lane?
    var wipLaneBelow: Lane?
    var pills: [PillModel]
    var isHead: Bool
    var dimmed: Bool
    var isSelected: Bool
    var subject: String
    var wipCounts: WipCounts?
    /// A search is active and this row does not match: everything but the strands is drawn at `Theme.Focus.dimmedAlpha`.
    var isSearchMiss = false
    /// The author's picture when the avatar store has it; the node shows the generated fallback otherwise.
    var avatar: NSImage?
    var avatarFallback: AvatarFallbackStyle = .initials
    var highlights = Highlights()
    var columns: HistoryColumns

    /// What the working directory row counts; open conflicts lead and tint the row.
    struct WipCounts {
        var conflicts: Int
        var changed: Int
        /// Untracked files count as added, as the file list shows them.
        var added: Int
        var deleted: Int
        var staged: Int
    }

    struct Highlights {
        var subject: [NSRange] = []
        var author: [NSRange] = []
        var shaPrefix = 0
    }
}
