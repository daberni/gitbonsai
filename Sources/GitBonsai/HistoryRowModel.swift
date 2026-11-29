import AppKit
import GitEngine
import GraphLayout

/// Turns one row of the view model into what a history row draws.
@MainActor
enum HistoryRowModel {
    static func make(row index: Int, in viewModel: GraphViewModel, avatars: AvatarStore, isSelected: Bool, columns: HistoryColumns, search: CommitSearchViewModel) -> GraphRowView.Model {
        let commit = viewModel.commits[index]
        let kind = viewModel.kinds[index]
        let refs = viewModel.refsByCommit[commit.id] ?? []
        let isDetachedHead = kind != .wip && viewModel.currentBranch == nil && commit.id == viewModel.headSHA
        let stash = viewModel.stashesByCommit[commit.id]
        var wipCounts: GraphRowView.WipCounts?
        if kind == .wip, let status = viewModel.status {
            let unstaged = status.unstaged
            let untracked = unstaged.filter(\.isUntracked).count
            let deleted = unstaged.filter { $0.worktreeState == .deleted }.count
            wipCounts = GraphRowView.WipCounts(conflicts: status.conflicted.count, changed: unstaged.count - untracked - deleted, deleted: deleted, staged: status.staged.count, untracked: untracked)
        }
        let subject = stash.map { "\($0.selector): \($0.message)" } ?? commit.subject
        let isMatch = search.isMatch(row: index)
        return GraphRowView.Model(
            commit: commit,
            row: viewModel.rows[index],
            previous: index > 0 ? viewModel.rows[index - 1] : nil,
            next: index + 1 < viewModel.rows.count ? viewModel.rows[index + 1] : nil,
            kind: kind,
            previousKind: index > 0 ? viewModel.kinds[index - 1] : nil,
            wipLaneAbove: viewModel.wipStrand.flatMap { index >= 1 && index <= $0.headRow ? $0.lane : nil },
            wipLaneBelow: viewModel.wipStrand.flatMap { index < $0.headRow ? $0.lane : nil },
            pills: pills(for: refs, in: viewModel.refs, checkedOut: viewModel.currentBranch, in: viewModel.listedWorktree, branchesElsewhere: viewModel.branchesInOtherWorktrees, detachedHead: isDetachedHead, detachedWorktrees: kind == .wip ? [] : viewModel.detachedWorktreesByCommit[commit.id] ?? []),
            isHead: isDetachedHead || refs.contains { viewModel.isCheckedOut($0) },
            dimmed: kind != .stash && !viewModel.isReachableFromHead(commit.id),
            isSelected: isSelected,
            subject: subject,
            wipCounts: wipCounts,
            isSearchMiss: !isMatch,
            avatar: kind == .commit ? avatars.image(email: commit.authorEmail, commit: commit.id.rawValue, in: viewModel.repository) : nil,
            avatarFallback: avatars.fallbackStyle,
            highlights: isMatch ? highlights(of: search.search, subject: subject, commit: commit) : GraphRowView.Highlights(),
            columns: columns
        )
    }

    /// What a match shows of the query: its occurrences in the subject and author, and the SHA prefix it names.
    private static func highlights(of search: CommitSearch?, subject: String, commit: Commit) -> GraphRowView.Highlights {
        guard let search else { return GraphRowView.Highlights() }
        let shaLength = search.matchesSHA(commit.id) ? min(search.text.utf16.count, RefString.shortSHA) : 0
        return GraphRowView.Highlights(subject: search.occurrences(in: subject), author: search.occurrences(in: commit.authorName), shaPrefix: shaLength)
    }

    /// A local branch and its same-named remote branches share one label. The first glyph says where the branch stands: checked out in a worktree (its bonsai, after a check for this tab's own) or just local.
    /// A detached HEAD has no branch to carry that mark, so the commit gets a "HEAD" label of its own in front of its other labels; another worktree's detached HEAD gets a label with that worktree's folder name and bonsai.
    static func pills(for refs: [Ref], in listing: RefListing, checkedOut: Ref?, in current: Worktree?, branchesElsewhere elsewhere: [Ref: Worktree], detachedHead: Bool, detachedWorktrees: [Worktree]) -> [PillModel] {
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
                else { glyphs.append(.localBranch(checkedOutIn: elsewhere[ref])) }
            }
            glyphs += Array(repeating: Glyph.cloud, count: remoteCount[name] ?? 0)
            return PillModel(name: name, glyphs: glyphs, isHead: local[name] != nil && local[name] == checkedOut, ref: .branch(name))
        }
        // The pill list is drawn right to left, so the most important label comes first.
        let head = detachedHead ? [PillModel(name: "HEAD", glyphs: [.check, current.map(Glyph.worktree) ?? .localBranch], isHead: true, ref: .detachedHead)] : []
        let worktrees = detachedWorktrees.map { PillModel(name: ($0.path as NSString).lastPathComponent, glyphs: [Glyph.worktree($0)], isHead: false, ref: .worktree($0.path)) }
        return head + branches.sorted { $0.isHead && !$1.isHead } + worktrees + others
    }
}
