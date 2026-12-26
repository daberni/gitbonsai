import GitEngine

/// Monochrome glyphs: SF Symbols for the generic ones, hand-drawn paths on a 24 pt grid for the bonsai family, the laptop, whose SF Symbol has a filled screen, and the pencil.
enum Glyph: Hashable {
    case check
    case laptop
    case cloud
    case tag
    case document
    case folder
    case star
    case lock
    case starFill
    case folderNew
    case cloneDown
    case listFlat
    case listTree
    case chevronRight
    case chevronDown
    case plus
    case minus
    case pencil
    case staged
    case branch
    case xmark
    case trash
    case warning
    case bonsaiMain
    case bonsaiLinked
    case bonsaiLocked
    case bonsaiDetached
    case bonsaiPrunable
    case stashBowl
    case wrapLines
    case ignoreWhitespace
    case pullRequestOpen
    case pullRequestDraft
    case pullRequestMerged
    case pullRequestClosed

    // MARK: - Ref and worktree glyphs

    static let localBranch: Glyph = .laptop

    /// A worktree by its state: prunable and locked first, since they ask for attention, then detached, main and linked.
    static func worktree(_ worktree: Worktree) -> Glyph {
        if worktree.isPrunable { return .bonsaiPrunable }
        if worktree.isLocked { return .bonsaiLocked }
        if worktree.isDetached { return .bonsaiDetached }
        if worktree.isMain { return .bonsaiMain }
        return .bonsaiLinked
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
