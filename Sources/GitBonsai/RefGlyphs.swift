import GitEngine

/// The one mapping from refs and worktrees to their glyphs, so history labels, sidebar, ref picker, command bar and pills in text agree.
/// A local branch is a laptop; a branch checked out in a worktree shows that worktree's bonsai instead, the main worktree its own; the tab's own checkout adds the check in front.
extension Glyph {
    static let localBranch: Glyph = .laptop

    /// A worktree by its state: prunable and locked first, since they ask for attention, then detached, main and linked.
    static func worktree(_ worktree: Worktree) -> Glyph {
        worktree.isPrunable ? .bonsaiPrunable : worktree.isLocked ? .bonsaiLocked : worktree.isDetached ? .bonsaiDetached : worktree.isMain ? .bonsaiMain : .bonsaiLinked
    }

    /// Where a local branch stands: checked out in a worktree, or only local.
    static func localBranch(checkedOutIn worktree: Worktree?) -> Glyph {
        worktree.map(Glyph.worktree) ?? .localBranch
    }

    /// The glyph of a pill in text; nil for a commit, which draws the graph's ring.
    static func pill(_ kind: RefKind) -> Glyph? {
        switch kind {
        case .branch: .localBranch
        case .remoteBranch, .remote: .cloud
        case .tag: .tag
        case .path: .document
        case .worktree: .bonsaiLinked
        case .mainWorktree: .bonsaiMain
        case .stash: .stashBowl
        case .commit: nil
        }
    }
}
