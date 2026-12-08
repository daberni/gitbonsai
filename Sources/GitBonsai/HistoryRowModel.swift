import AppKit
import GitEngine
import GraphLayout

/// Turns one row of the view model into what a history row draws.
@MainActor
enum HistoryRowModel {
    static func make(row index: Int, in viewModel: RepositoryViewModel, avatars: AvatarStore, isSelected: Bool, columns: HistoryColumns, search: CommitSearchViewModel) -> GraphRowContent {
        let commit = viewModel.history.commits[index]
        let kind = viewModel.history.kinds[index]
        let refs = viewModel.snapshot.refsByCommit[commit.id] ?? []
        let isDetachedHead = kind != .wip && viewModel.currentBranch == nil && commit.id == viewModel.headSHA
        let stash = viewModel.snapshot.stashesByCommit[commit.id]
        var wipCounts: GraphRowContent.WipCounts?
        if kind == .wip, let status = viewModel.status {
            let unstaged = status.unstaged
            let added = unstaged.filter { $0.isUntracked || $0.worktreeState == .added }.count
            let deleted = unstaged.filter { $0.worktreeState == .deleted }.count
            wipCounts = GraphRowContent.WipCounts(conflicts: status.conflicted.count, changed: unstaged.count - added - deleted, added: added, deleted: deleted, staged: status.staged.count)
        }
        let subject = stash.map { "\($0.selector): \($0.message)" } ?? commit.subject
        let isMatch = search.isMatch(row: index)
        return GraphRowContent(
            commit: commit,
            row: viewModel.history.rows[index],
            previous: index > 0 ? viewModel.history.rows[index - 1] : nil,
            next: index + 1 < viewModel.history.rows.count ? viewModel.history.rows[index + 1] : nil,
            kind: kind,
            previousKind: index > 0 ? viewModel.history.kinds[index - 1] : nil,
            wipLaneAbove: viewModel.history.wipStrand.flatMap { index >= 1 && index <= $0.headRow ? $0.lane : nil },
            wipLaneBelow: viewModel.history.wipStrand.flatMap { index < $0.headRow ? $0.lane : nil },
            pills: pills(for: refs, in: viewModel.snapshot.refs, checkedOut: viewModel.currentBranch, snapshot: viewModel.snapshot, current: viewModel.worktree, at: kind == .wip ? nil : commit.id, detachedHead: isDetachedHead),
            isHead: isDetachedHead || refs.contains { viewModel.isCheckedOut($0) },
            dimmed: kind != .stash && !viewModel.history.isReachableFromHead(commit.id),
            isSelected: isSelected,
            subject: subject,
            wipCounts: wipCounts,
            isSearchMiss: !isMatch,
            avatar: kind == .commit ? avatars.image(email: commit.authorEmail, commit: commit.id.rawValue, in: viewModel.repository) : nil,
            avatarFallback: avatars.fallbackStyle,
            highlights: isMatch ? highlights(of: search.search, subject: subject, commit: commit) : GraphRowContent.Highlights(),
            columns: columns
        )
    }

    /// What a match shows of the query: its occurrences in the subject and author, and the SHA prefix it names.
    private static func highlights(of search: CommitSearch?, subject: String, commit: Commit) -> GraphRowContent.Highlights {
        guard let search else { return GraphRowContent.Highlights() }
        let shaLength = search.matchesSHA(commit.id) ? min(search.text.utf16.count, RefString.shortSHA) : 0
        return GraphRowContent.Highlights(subject: search.occurrences(in: subject), author: search.occurrences(in: commit.authorName), shaPrefix: shaLength)
    }

    /// A local branch and its same-named remote branches share one label. The first glyph says where the branch stands: checked out in a worktree (its bonsai, after a check for this tab's own) or just local.
    /// A detached HEAD has no branch to carry that mark, so the commit gets a "HEAD" label of its own in front of its other labels; another worktree's detached HEAD gets a label with that worktree's folder name and bonsai.
    /// `commit` is nil for the working directory row, which carries no other worktree's HEAD.
    static func pills(for refs: [Ref], in listing: RefListing, checkedOut: Ref?, snapshot: RepositorySnapshot?, current: Worktree?, at commit: ObjectName?, detachedHead: Bool) -> [PillModel] {
        var order: [String] = []
        var local: [String: Ref] = [:]
        var remoteCount: [String: Int] = [:]
        var others: [PillModel] = []
        for ref in refs {
            if ref.kind == .branch {
                if local[ref.shortName] == nil, remoteCount[ref.shortName] == nil { order.append(ref.shortName) }
                local[ref.shortName] = ref
            } else if let base = listing.remoteTrackingBranch(ref)?.branchOnRemote.shortName {
                // `origin/HEAD` only points at the remote's default branch and carries no information of its own.
                if base == "HEAD" { continue }
                if local[base] == nil, remoteCount[base] == nil { order.append(base) }
                remoteCount[base, default: 0] += 1
            } else if ref.kind == .tag {
                others.append(PillModel(name: ref.shortName, glyphs: [.tag], isHead: false, ref: .tag(ref.shortName)))
            }
        }
        let branches = order.map { name -> PillModel in
            var glyphs: [Glyph] = []
            if let ref = local[name] {
                if ref == checkedOut { glyphs += [.check, .localBranch(checkedOutIn: current)] }
                else { glyphs.append(.localBranch(checkedOutIn: snapshot?.worktreesByBranch[ref])) }
            }
            glyphs += Array(repeating: Glyph.cloud, count: remoteCount[name] ?? 0)
            return PillModel(name: name, glyphs: glyphs, isHead: local[name] != nil && local[name] == checkedOut, ref: .branch(name))
        }
        // The pill list is drawn right to left, so the most important label comes first.
        let head = detachedHead ? [PillModel(name: "HEAD", glyphs: [.check, current.map(Glyph.worktree) ?? .localBranch], isHead: true, ref: .detachedHead)] : []
        let detachedWorktrees = (commit.flatMap { snapshot?.detachedWorktrees[$0] } ?? []).filter { $0.path != current?.path }.map { PillModel(name: $0.path.name, glyphs: [Glyph.worktree($0)], isHead: false, ref: .worktree($0.path)) }
        return head + branches.sorted { $0.isHead && !$1.isHead } + detachedWorktrees + others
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
