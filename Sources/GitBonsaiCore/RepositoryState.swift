import Foundation
import GitEngine
import Hosting

/// The latest repository read for this tab, shared by actions and their presentation.
@MainActor
package final class RepositoryState {
    package let history: HistoryModel
    package let remoteActivity = RemoteActivity()
    package let remoteFetch = RemoteFetchStates()
    /// How much disk space the repository's objects take.
    package let size: RepositorySize
    package let repository: Repository
    package private(set) var worktree: Worktree
    package private(set) var snapshot = RepositorySnapshot.empty
    package private(set) var status: RepositoryStatus?
    package private(set) var operationProgress: OperationProgress?

    private(set) var hasSnapshot = false
    /// What the remotes answered about their tags; the loader asks them.
    package let remoteTags: RemoteTagCache
    /// The pull requests of the shown branches; the loader asks for them.
    package let pullRequests: PullRequestCache

    init(worktree: Worktree, order: HistoryOrder, pullRequests source: (any PullRequestSource)?) {
        self.worktree = worktree
        repository = worktree.repository
        size = RepositorySize(repository: worktree.repository)
        remoteTags = RemoteTagCache(repository: worktree.repository)
        history = HistoryModel(order: order)
        pullRequests = PullRequestCache(source: source)
    }

    /// Status and operation progress belong to the worktree that produced them.
    func select(_ worktree: Worktree) {
        if !isCurrent(worktree) {
            status = nil
            operationProgress = nil
        }
        self.worktree = worktree
    }

    /// The listed worktree includes Git's current HEAD and canonical path.
    func apply(_ read: RepositorySnapshot, status: RepositoryStatus?, operationProgress: OperationProgress?) -> Bool {
        self.operationProgress = operationProgress
        let listed = read.worktree(at: worktree.path)?.worktree ?? worktree
        guard !hasSnapshot || read != snapshot || status != self.status || listed != worktree else { return false }
        hasSnapshot = true
        snapshot = read
        self.status = status
        worktree = listed
        return true
    }

    func isCurrent(_ worktree: Worktree) -> Bool { worktree.path == self.worktree.path }

    package var headSHA: ObjectName? { status?.head?.commit }
    package var currentBranch: Ref? { status?.head?.branch }
    package var currentBranchState: Branch? { currentBranch.flatMap(snapshot.refs.branch) }
    package var currentUpstream: Ref? { currentBranchState?.upstream?.trackingBranch }

    /// The pull request of a local or remote branch, when its remote's host has one.
    package func pullRequest(for ref: Ref) -> PullRequest? {
        pullRequests.pullRequest(for: ref, in: snapshot)
    }

    package var conflictSides: ConflictSides {
        ConflictSides.of(operationProgress, branch: currentBranch, head: headSHA, refAt: snapshot.preferredRef(at:))
    }

    package var commandState: CommandRules.State {
        CommandRules.State(status: status, upstream: currentUpstream, remotes: snapshot.remotes, stashCount: snapshot.stashes.count, operation: operationProgress?.kind, remoteRunning: remoteActivity.runningKinds)
    }

    /// Whether `ref` is the branch this tab's worktree has checked out.
    package func isCheckedOut(_ ref: Ref) -> Bool { ref.kind == .branch && ref == currentBranch }

    /// The other worktree that has the branch checked out, when there is one.
    package func otherWorktree(checkingOut branch: Ref) -> Worktree? {
        guard let owner = snapshot.worktreesByBranch[branch], !isCurrent(owner) else { return nil }
        return owner
    }

    /// Deletion checks the other local branches, including branches in other worktrees, and the remote ones. Git checks the live refs again before deleting.
    package func isKeptByAnotherBranch(_ commit: ObjectName, deleting ref: Ref) -> Bool {
        let descendants = history.descendants(of: commit)
        return snapshot.refs.branches.contains { $0.ref != ref && descendants.contains($0.commit) } || snapshot.refs.remoteTrackingBranches.contains { descendants.contains($0.commit) }
    }

    /// The current branch for an integration that needs a merge or rebase.
    package func branchIntegrationTarget(for ref: Ref) -> Ref? {
        guard let current = currentBranch, let commit = snapshot.refs.commit(of: ref), fastForwardBlocker(to: commit) != nil, !history.isReachableFromHead(commit) else { return nil }
        return current
    }

    /// Whether the loaded history allows the checked-out branch to move forward to `target`.
    package func fastForwardBlocker(to target: ObjectName) -> CommandRules.Blocker? {
        guard currentBranch != nil else { return .detachedHead }
        guard let head = headSHA else { return .noCommits }
        return CommandRules.fastForward(branchHead: head, target: target, targetReachesBranch: history.descendants(of: head).contains(target))
    }
}
