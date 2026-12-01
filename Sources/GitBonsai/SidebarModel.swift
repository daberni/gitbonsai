import System
import GitEngine

/// The sidebar's data: refs, worktrees, the counts of changes and stashes, and the remotes, read from the tab's snapshot and status as plain values.
@MainActor
final class SidebarModel {
    private let source: RepositoryViewModel
    /// The configured remotes; one without fetched branches still gets its header. The fetch use case keeps them.
    var remotes: [Remote] = []

    init(model: RepositoryViewModel) {
        source = model
    }

    /// The worktree the tab shows; the sidebar keeps its collapsed sections per worktree.
    var worktreePath: FilePath { source.worktree.path }
    var headSHA: ObjectName? { source.headSHA }

    var content: SidebarContent {
        var content = SidebarContent(refs: source.snapshot.refs, checkedOut: source.currentBranch, worktrees: source.snapshot.worktrees, currentWorktree: worktreePath, changes: source.status?.entries.count ?? 0, stashes: source.snapshot.stashes.count, headSHA: headSHA, remotes: remotes)
        content.worktreesByBranch = source.snapshot.worktreesByBranch
        return content
    }
}

/// What the sidebar shows, read from `SidebarModel` once per reload.
struct SidebarContent {
    var refs: RefListing
    /// The branch the tab's worktree has checked out.
    var checkedOut: Ref?
    var worktrees: [WorktreeInfo]
    var currentWorktree: FilePath?
    var changes: Int
    var stashes: Int
    var headSHA: ObjectName?
    /// The worktree each branch is checked out in, this tab's own included.
    var worktreesByBranch: [Ref: Worktree] = [:]
    /// The configured remotes; one without fetched branches still gets its header.
    var remotes: [Remote]

    init(refs: RefListing, checkedOut: Ref? = nil, worktrees: [WorktreeInfo] = [], currentWorktree: FilePath? = nil, changes: Int = 0, stashes: Int = 0, headSHA: ObjectName? = nil, remotes: [Remote] = []) {
        self.refs = refs
        self.checkedOut = checkedOut
        self.worktrees = worktrees
        self.currentWorktree = currentWorktree
        self.changes = changes
        self.stashes = stashes
        self.headSHA = headSHA
        self.remotes = remotes
    }
}
