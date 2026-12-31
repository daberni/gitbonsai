import AppKit
import System
import Foundation
import Hosting

struct PillModel: Hashable {
    let name: String
    let glyphs: [NSImage]
    let isHead: Bool
    /// Nil where a click on the pill has nothing to act on, as in the command bar.
    let ref: PillRef?
    /// The pull request of the pill's branch, drawn as a glyph in its state's colour after the others.
    var pullRequest: PullRequest? = nil
    /// The owners of the remotes that have the branch at this commit, drawn at the pill's right end: whatever is local leads, whatever is remote follows.
    var remotes: [OwnerAvatar] = []
}

/// What a pill stands for, so a click on it can act on that ref: a branch pill joins the local branch and its same-named remote branches.
enum PillRef: Hashable {
    case branch(String)
    case tag(String)
    case detachedHead
    /// Another worktree's detached HEAD, by the worktree's path.
    case worktree(FilePath)
}
