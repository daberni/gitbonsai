import Foundation
import GitEngine

/// What a repository tab knows when the command bar opens: enough to say for each command whether it can run, without asking git.
struct RepositoryCommandState: Sendable, Equatable {
    /// Nil when HEAD is detached.
    var branch: Ref?
    var headSHA: ObjectName?
    var upstream: String?
    var remotes: [Remote]
    var stagedCount: Int
    /// Tracked files with changes in the working tree, untracked files included.
    var unstagedCount: Int
    /// Changes `git restore` can take back: tracked files only.
    var trackedChangeCount: Int
    var conflictCount: Int
    var stashCount: Int
    var operation: OperationProgress.Kind?
    /// The fetches, pulls and pushes the user started that still run.
    var remoteRunning: Set<RemoteActivity.Kind>

    init(branch: Ref? = nil, headSHA: ObjectName? = nil, upstream: String? = nil, remotes: [Remote] = [], stagedCount: Int = 0, unstagedCount: Int = 0, trackedChangeCount: Int = 0, conflictCount: Int = 0, stashCount: Int = 0, operation: OperationProgress.Kind? = nil, remoteRunning: Set<RemoteActivity.Kind> = []) {
        self.branch = branch
        self.headSHA = headSHA
        self.upstream = upstream
        self.remotes = remotes
        self.stagedCount = stagedCount
        self.unstagedCount = unstagedCount
        self.trackedChangeCount = trackedChangeCount
        self.conflictCount = conflictCount
        self.stashCount = stashCount
        self.operation = operation
        self.remoteRunning = remoteRunning
    }

    init(status: RepositoryStatus?, upstream: Ref?, remotes: [Remote], stashCount: Int, operation: OperationProgress.Kind?, remoteRunning: Set<RemoteActivity.Kind> = []) {
        let entries = status?.entries.filter { !$0.isIgnored } ?? []
        self.init(
            branch: status?.head?.branch,
            headSHA: status?.head?.commit,
            upstream: upstream?.shortName,
            remotes: remotes,
            stagedCount: status?.staged.count ?? 0,
            unstagedCount: status?.unstaged.count ?? 0,
            trackedChangeCount: entries.filter { !$0.isUntracked && $0.worktreeState != .unmodified && $0.conflict == nil }.count,
            conflictCount: status?.conflicted.count ?? 0,
            stashCount: stashCount,
            operation: operation,
            remoteRunning: remoteRunning
        )
    }

    var hasChanges: Bool { stagedCount + unstagedCount + conflictCount > 0 }
}

/// Why a command cannot run right now. The command bar shows it greyed out with this reason instead of hiding it.
enum CommandBlocker: Sendable, Equatable {
    case detachedHead
    case noCommits
    case noRemote
    case noUpstream
    case nothingStaged
    case nothingToStage
    case nothingToUnstage
    case noTrackedChanges
    case noChanges
    case noStash
    case conflicts
    case operationInProgress(OperationProgress.Kind)
    /// The same fetch, pull or push is still running.
    case remoteRunning(RemoteActivity.Kind)
    case noOperation
    /// The branch has commits the target does not have.
    case notFastForward
    /// The branch already contains the target.
    case upToDate
    /// The branch is checked out, or the worktree is the one shown.
    case checkedOut
    /// A stash has no checkout.
    case notCheckoutable
    /// The command acts on one selected commit.
    case noCommitSelected
    /// A root commit has no parent.
    case rootCommit
    /// No loaded commit has the selected one as parent.
    case noChildren
    /// Squashing needs several selected commits.
    case tooFewCommits
    /// A selected commit is not on the current branch's first-parent line.
    case notOnCurrentBranch
    /// Other commits lie between the selected ones.
    case notConsecutive
    /// A selected commit is a merge.
    case containsMerge
    /// A merge lies above the selected commits and would be flattened by the replay.
    case mergeAbove
    /// No closed repository tab is left to reopen.
    case noClosedTab
    /// Only one tab is open, so there is no other tab to switch to.
    case onlyOneTab
    /// No tab is open at the number's place.
    case noSuchTab
    /// The diff's hunk commands need the focus in the diff.
    case diffNotFocused
    /// The file commands act on the selection of the focused file list.
    case fileListNotFocused
    /// The diff shows no hunk to step to or act on.
    case noHunks
    /// Hunks are staged in the "Diff" mode only.
    case wholeFileMode
    /// Word diff or ignored whitespace changes the hunks, so they no longer apply to the file.
    case hunksChangedByOptions
    /// A commit's or stash's diff: nothing in it can be staged or discarded.
    case notWorkingDirectory
    /// Staged changes are unstaged, not discarded.
    case stagedChanges
}

/// The enabled rules of the repository commands, one function per command family. Nil means the command can run.
enum CommandRules {
    static func fetch(_ state: RepositoryCommandState) -> CommandBlocker? {
        if state.remotes.isEmpty { return .noRemote }
        if state.remoteRunning.contains(.fetch) { return .remoteRunning(.fetch) }
        return nil
    }

    static func pull(_ state: RepositoryCommandState) -> CommandBlocker? {
        if state.branch == nil { return .detachedHead }
        if state.remotes.isEmpty { return .noRemote }
        if state.upstream == nil { return .noUpstream }
        if let operation = state.operation { return .operationInProgress(operation) }
        if state.remoteRunning.contains(.pull) { return .remoteRunning(.pull) }
        return nil
    }

    /// A branch without upstream can still be pushed: the first push sets it.
    static func push(_ state: RepositoryCommandState) -> CommandBlocker? {
        if state.branch == nil { return .detachedHead }
        if state.headSHA == nil { return .noCommits }
        if state.remotes.isEmpty { return .noRemote }
        if state.remoteRunning.contains(.push) { return .remoteRunning(.push) }
        return nil
    }

    static func pushTags(_ state: RepositoryCommandState) -> CommandBlocker? {
        if state.remotes.isEmpty { return .noRemote }
        if state.remoteRunning.contains(.push) { return .remoteRunning(.push) }
        return nil
    }

    static func commit(_ state: RepositoryCommandState) -> CommandBlocker? {
        if state.conflictCount > 0 { return .conflicts }
        return state.stagedCount == 0 ? .nothingStaged : nil
    }

    /// Stages everything first, so any change will do; unresolved conflicts still block, as staging would mark them resolved.
    static func commitAll(_ state: RepositoryCommandState) -> CommandBlocker? {
        if state.conflictCount > 0 { return .conflicts }
        return state.hasChanges ? nil : .noChanges
    }

    static func amend(_ state: RepositoryCommandState) -> CommandBlocker? {
        if state.headSHA == nil { return .noCommits }
        return state.conflictCount > 0 ? .conflicts : nil
    }

    static func stageAll(_ state: RepositoryCommandState) -> CommandBlocker? {
        state.unstagedCount == 0 ? .nothingToStage : nil
    }

    static func unstageAll(_ state: RepositoryCommandState) -> CommandBlocker? {
        state.stagedCount == 0 ? .nothingToUnstage : nil
    }

    /// Untracked files are left alone; discarding them would delete work git never saw.
    static func discardAll(_ state: RepositoryCommandState) -> CommandBlocker? {
        state.trackedChangeCount == 0 ? .noTrackedChanges : nil
    }

    static func stash(_ state: RepositoryCommandState) -> CommandBlocker? {
        if state.headSHA == nil { return .noCommits }
        if state.conflictCount > 0 { return .conflicts }
        return state.hasChanges ? nil : .noChanges
    }

    static func pop(_ state: RepositoryCommandState) -> CommandBlocker? {
        state.stashCount == 0 ? .noStash : nil
    }

    static func reopenTab(reopenableCount: Int) -> CommandBlocker? {
        reopenableCount == 0 ? .noClosedTab : nil
    }

    static func switchTab(tabCount: Int) -> CommandBlocker? {
        tabCount > 1 ? nil : .onlyOneTab
    }

    /// The tab after (or before) the active one, wrapping around at either end; nil when there is no other tab.
    static func adjacentTab(from active: Int, count: Int, forward: Bool) -> Int? {
        guard switchTab(tabCount: count) == nil else { return nil }
        let step = forward ? 1 : count - 1
        return (active + step) % count
    }

    /// The tab index ⌘1…⌘9 select: 1 to 8 by place, 9 the last tab as in browsers; nil when no tab is at that place.
    static func numberedTab(_ number: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        if number == 9 { return count - 1 }
        return number <= count ? number - 1 : nil
    }

    static func newBranch(_ state: RepositoryCommandState) -> CommandBlocker? {
        state.headSHA == nil ? .noCommits : nil
    }

    /// Menu entries that move HEAD or rewrite history (checkout, pull, merge, rebase, cherry-pick, reset, revert, rewording, moving or dropping commits, squash, applying a stash) wait while git is in the middle of an operation; copying, opening, creating refs, fetching and pushing stay possible.
    static func movingHead(operation: OperationProgress.Kind?) -> CommandBlocker? {
        operation.map { .operationInProgress($0) }
    }

    static func checkout(_ state: RepositoryCommandState) -> CommandBlocker? {
        state.operation.map { .operationInProgress($0) }
    }

    /// Fast-forwarding the current branch to some ref, before a target is chosen.
    static func fastForward(_ state: RepositoryCommandState) -> CommandBlocker? {
        if state.branch == nil { return .detachedHead }
        if let operation = state.operation { return .operationInProgress(operation) }
        return state.headSHA == nil ? .noCommits : nil
    }

    /// Fast-forwarding a branch at `branchHead` to `target` is offered only when the branch is a strict ancestor of the target.
    /// `reachableFromTarget` holds the commits the target's history reaches; a branch outside it has commits of its own, or the history is not loaded that far.
    static func fastForward(branchHead: ObjectName, target: ObjectName, reachableFromTarget: Set<ObjectName>) -> CommandBlocker? {
        if branchHead == target { return .upToDate }
        return reachableFromTarget.contains(branchHead) ? nil : .notFastForward
    }

    /// Fast-forwarding another local branch to HEAD is offered only for a branch that is not HEAD's and is a strict ancestor of HEAD.
    static func fastForwardToHead(branch: Ref, currentBranch: Ref?, branchHead: ObjectName, head: ObjectName?, reachableFromHead: Set<ObjectName>) -> CommandBlocker? {
        guard let currentBranch else { return .detachedHead }
        guard let head else { return .noCommits }
        if branch == currentBranch { return .upToDate }
        return fastForward(branchHead: branchHead, target: head, reachableFromTarget: reachableFromHead)
    }

    static func rebaseInteractive(_ state: RepositoryCommandState) -> CommandBlocker? {
        if state.branch == nil { return .detachedHead }
        if let operation = state.operation { return .operationInProgress(operation) }
        return state.headSHA == nil ? .noCommits : nil
    }

    /// Continuing needs every conflict resolved; aborting is always possible while something runs.
    static func continueOperation(_ state: RepositoryCommandState) -> CommandBlocker? {
        if state.operation == nil { return .noOperation }
        return state.conflictCount > 0 ? .conflicts : nil
    }

    static func abortOperation(_ state: RepositoryCommandState) -> CommandBlocker? {
        state.operation == nil ? .noOperation : nil
    }

    static func copyBranchName(_ state: RepositoryCommandState) -> CommandBlocker? {
        state.branch == nil ? .detachedHead : nil
    }

    /// `parentCount` is nil when no single commit is selected.
    static func goToParent(parentCount: Int?) -> CommandBlocker? {
        guard let parentCount else { return .noCommitSelected }
        return parentCount == 0 ? .rootCommit : nil
    }

    /// `childCount` counts the loaded commits that have the selected one as parent; nil when no single commit is selected.
    static func goToChild(childCount: Int?) -> CommandBlocker? {
        guard let childCount else { return .noCommitSelected }
        return childCount == 0 ? .noChildren : nil
    }

    /// Comparing the selected commit with the working directory, whose history row exists only while there are changes. `selectedCommit` is nil when no single commit is selected.
    static func compareWithWorkingDirectory(_ state: RepositoryCommandState, selectedCommit: ObjectName?) -> CommandBlocker? {
        guard selectedCommit != nil else { return .noCommitSelected }
        return state.hasChanges ? nil : .noChanges
    }

    static func copyHead(_ state: RepositoryCommandState) -> CommandBlocker? {
        state.headSHA == nil ? .noCommits : nil
    }

    /// Squashing the selected commits. `line` is HEAD's first-parent line as far as it is loaded, newest first, with each commit's parent count.
    static func squash(_ state: RepositoryCommandState, selected: Set<ObjectName>, line: [(id: ObjectName, parentCount: Int)]) -> CommandBlocker? {
        if state.branch == nil { return .detachedHead }
        if let operation = state.operation { return .operationInProgress(operation) }
        guard selected.count >= 2 else { return .tooFewCommits }
        let positions = line.indices.filter { selected.contains(line[$0].id) }
        guard positions.count == selected.count, let first = positions.first, let last = positions.last else { return .notOnCurrentBranch }
        if last - first + 1 != positions.count { return .notConsecutive }
        if positions.contains(where: { line[$0].parentCount > 1 }) { return .containsMerge }
        if line[..<first].contains(where: { $0.parentCount > 1 }) { return .mergeAbove }
        return line[last].parentCount == 0 ? .rootCommit : nil
    }

    // MARK: Diff keys

    static func stepHunk(_ state: DiffKeyState) -> CommandBlocker? {
        if !state.hasFocus { return .diffNotFocused }
        return state.stops == 0 ? .noHunks : nil
    }

    static func stepFile(_ state: DiffKeyState) -> CommandBlocker? {
        state.hasFocus ? nil : .diffNotFocused
    }

    /// What every hunk action needs before the side it acts on.
    private static func hunkAction(_ state: DiffKeyState) -> CommandBlocker? {
        if !state.hasFocus { return .diffNotFocused }
        if state.showsWholeFile { return .wholeFileMode }
        if state.stops == 0 { return .noHunks }
        if state.hunksChanged { return .hunksChangedByOptions }
        return nil
    }

    static func stageHunk(_ state: DiffKeyState) -> CommandBlocker? {
        if let blocker = hunkAction(state) { return blocker }
        if state.isUnstageable { return .nothingToStage }
        return state.isStageable ? nil : .notWorkingDirectory
    }

    static func unstageHunk(_ state: DiffKeyState) -> CommandBlocker? {
        if let blocker = hunkAction(state) { return blocker }
        if state.isStageable { return .nothingToUnstage }
        return state.isUnstageable ? nil : .notWorkingDirectory
    }

    static func toggleHunk(_ state: DiffKeyState) -> CommandBlocker? {
        if let blocker = hunkAction(state) { return blocker }
        return state.isStageable || state.isUnstageable ? nil : .notWorkingDirectory
    }

    static func discardHunk(_ state: DiffKeyState) -> CommandBlocker? {
        if let blocker = hunkAction(state) { return blocker }
        if state.isUnstageable { return .stagedChanges }
        return state.isStageable ? nil : .notWorkingDirectory
    }

    // MARK: File list keys

    private static func fileAction(_ state: FileKeyState) -> CommandBlocker? {
        if state.count == 0 { return .notWorkingDirectory }
        return state.hasConflicts ? .conflicts : nil
    }

    static func toggleFiles(_ state: FileKeyState) -> CommandBlocker? {
        if let blocker = fileAction(state) { return blocker }
        return state.allStageable || state.allUnstageable ? nil : .notWorkingDirectory
    }

    static func discardFiles(_ state: FileKeyState) -> CommandBlocker? {
        if let blocker = fileAction(state) { return blocker }
        if state.allUnstageable { return .stagedChanges }
        return state.allStageable ? nil : .notWorkingDirectory
    }
}
