import GitBonsaiCore
import GitEngine
import Hosting
import System

/// The sidebar's data: refs, worktrees, the counts of changes and stashes, and the remotes, read from the tab's snapshot and status as plain values.
@MainActor
final class SidebarModel {
    private let state: RepositoryState
    private let avatars: AvatarStore

    init(state: RepositoryState, avatars: AvatarStore) {
        self.state = state
        self.avatars = avatars
    }

    /// The worktree the tab shows; the sidebar keeps its collapsed sections per worktree.
    var worktreePath: FilePath { state.worktree.path }
    private var headSHA: ObjectName? { state.headSHA }

    var content: SidebarContent {
        var content = SidebarContent(refs: state.snapshot.refs, checkedOut: state.currentBranch, worktrees: state.snapshot.worktrees, currentWorktree: worktreePath, changes: state.status?.entries.count ?? 0, stashes: state.snapshot.stashes.count, headSHA: headSHA, remotes: state.snapshot.remotes)
        content.worktreesByBranch = state.snapshot.worktreesByBranch
        let refs = state.snapshot.refs.branches.map(\.ref) + state.snapshot.refs.remoteTrackingBranches.map(\.ref)
        content.pullRequests = Dictionary(uniqueKeysWithValues: refs.compactMap { ref in state.pullRequest(for: ref).map { (ref, $0) } })
        content.remoteFetch = Dictionary(uniqueKeysWithValues: state.snapshot.remotes.map { ($0, state.remoteFetch[$0]) })
        content.remoteAvatars = Dictionary(uniqueKeysWithValues: state.snapshot.remotes.map { ($0, avatars.ownerAvatar(of: $0, among: state.snapshot.remotes)) })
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
    /// How each configured remote stands after the fetches so far.
    var remoteFetch: [Remote: RemoteFetchStates.State] = [:]
    /// The pull request each branch shows, local and remote-tracking.
    var pullRequests: [Ref: PullRequest] = [:]
    /// The picture of each remote's owner, shown at its header instead of the cloud.
    var remoteAvatars: [Remote: OwnerAvatar] = [:]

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
