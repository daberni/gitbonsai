import System
import Foundation
import Hosting

struct PillModel: Hashable {
    let name: String
    let glyphs: [Glyph]
    let isHead: Bool
    let ref: PillRef
    /// The pull request of the pill's branch, drawn as a glyph in its state's colour after the others.
    var pullRequest: PullRequest? = nil
}

/// What a pill stands for, so a click on it can act on that ref: a branch pill joins the local branch and its same-named remote branches.
enum PillRef: Hashable {
    case branch(String)
    case tag(String)
    case detachedHead
    /// Another worktree's detached HEAD, by the worktree's path.
    case worktree(FilePath)
    case other(String)
}
