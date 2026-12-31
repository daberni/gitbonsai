import Foundation
import GitEngine

/// The enabled rules of the repository commands, one function per command family. Nil means the command can run.
package enum CommandRules {
    /// What a repository tab knows without asking git: enough to say for each command whether it can run.
    package struct State: Sendable, Equatable {
        /// Nil when HEAD is detached.
        package var branch: Ref?
        package var headSHA: ObjectName?
        package var upstream: String?
        package var remotes: [Remote]
        package var stagedCount: Int
        /// Changes in the working tree, including untracked files.
        fileprivate let unstagedCount: Int
        /// Every unmerged file: git needs them all staged.
        fileprivate let conflictCount: Int
        /// Those among them not yet resolved in the working tree.
        fileprivate let openConflictCount: Int
        package var stashCount: Int
        package var operation: OperationProgress.Kind?
        /// The fetches, pulls and pushes the user started that still run.
        fileprivate let remoteRunning: Set<RemoteActivity.Kind>

        package init(branch: Ref? = nil, headSHA: ObjectName? = nil, upstream: String? = nil, remotes: [Remote] = [], stagedCount: Int = 0, unstagedCount: Int = 0, conflictCount: Int = 0, openConflictCount: Int = 0, stashCount: Int = 0, operation: OperationProgress.Kind? = nil, remoteRunning: Set<RemoteActivity.Kind> = []) {
            self.branch = branch
            self.headSHA = headSHA
            self.upstream = upstream
            self.remotes = remotes
            self.stagedCount = stagedCount
            self.unstagedCount = unstagedCount
            self.conflictCount = conflictCount
            self.openConflictCount = openConflictCount
            self.stashCount = stashCount
            self.operation = operation
            self.remoteRunning = remoteRunning
        }

        package init(status: RepositoryStatus?, upstream: Ref?, remotes: [Remote], stashCount: Int, operation: OperationProgress.Kind?, remoteRunning: Set<RemoteActivity.Kind> = []) {
            self.init(
                branch: status?.head?.branch,
                headSHA: status?.head?.commit,
                upstream: upstream?.shortName,
                remotes: remotes,
                stagedCount: status?.staged.count ?? 0,
                unstagedCount: status?.unstaged.count ?? 0,
                conflictCount: status?.conflicted.count ?? 0,
                openConflictCount: status?.openConflicts.count ?? 0,
                stashCount: stashCount,
                operation: operation,
                remoteRunning: remoteRunning
            )
        }

        fileprivate var hasChanges: Bool { stagedCount + unstagedCount + conflictCount > 0 }
    }

    /// Why a command cannot run right now. A blocked command stays on offer, disabled with this reason, instead of hidden.
    package enum Blocker: Error, Equatable {
        case detachedHead
        case noCommits
        case noRemote
        case noUpstream
        case nothingStaged
        case nothingToStage
        case nothingToUnstage
        case noUnstagedChanges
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
        /// The file's history and blame need one selected file that git tracks.
        case noTrackedFileSelected
        /// The diff shows no hunk to step to or act on.
        case noHunks
        /// Hunks are staged in the "Diff" mode only.
        case wholeFileMode
        case notEditable
        case onlyContextSelected
        /// A commit's or stash's diff: nothing in it can be staged or discarded.
        case notWorkingDirectory
        /// Staged changes are unstaged, not discarded.
        case stagedChanges
        /// Ignore rules have no effect on a file git tracks.
        case notAllUntracked
        case notAllStageable
        case notAllUnstageable
    }

    package static func fetch(_ state: State) -> Blocker? {
        if state.remotes.isEmpty { return .noRemote }
        return remoteBusy(state)
    }

    package static func pull(_ state: State) -> Blocker? {
        if state.branch == nil { return .detachedHead }
        if state.remotes.isEmpty { return .noRemote }
        if state.upstream == nil { return .noUpstream }
        return pullBranch(state)
    }

    /// Pulling a named branch, which brings its own upstream, so the current branch does not matter.
    package static func pullBranch(_ state: State) -> Blocker? {
        if let operation = state.operation { return .operationInProgress(operation) }
        return remoteBusy(state)
    }

    /// A branch without upstream can still be pushed: the first push sets it.
    package static func push(_ state: State) -> Blocker? {
        if state.branch == nil { return .detachedHead }
        if state.headSHA == nil { return .noCommits }
        return pushToRemote(state)
    }

    /// A tag or explicit branch can be pushed regardless of the current checkout.
    package static func pushToRemote(_ state: State) -> Blocker? {
        if state.remotes.isEmpty { return .noRemote }
        return remoteBusy(state)
    }

    /// One fetch, pull or push the user started runs at a time: they write the same remote-tracking refs, and a push during a pull would send the state before it.
    private static func remoteBusy(_ state: State) -> Blocker? {
        for kind in [RemoteActivity.Kind.fetch, .pull, .push] where state.remoteRunning.contains(kind) { return .remoteRunning(kind) }
        return nil
    }

    package static func commit(_ state: State) -> Blocker? {
        if state.conflictCount > 0 { return .conflicts }
        return state.stagedCount == 0 ? .nothingStaged : nil
    }

    /// Stages everything first, so any change will do; unresolved conflicts still block, as staging would mark them resolved.
    package static func commitAll(_ state: State) -> Blocker? {
        if state.conflictCount > 0 { return .conflicts }
        return state.hasChanges ? nil : .noChanges
    }

    package static func amend(_ state: State) -> Blocker? {
        if state.headSHA == nil { return .noCommits }
        return state.conflictCount > 0 ? .conflicts : nil
    }

    package static func stageAll(_ state: State) -> Blocker? {
        state.unstagedCount == 0 ? .nothingToStage : nil
    }

    package static func unstageAll(_ state: State) -> Blocker? {
        state.stagedCount == 0 ? .nothingToUnstage : nil
    }

    package static func discardAll(_ state: State) -> Blocker? {
        state.unstagedCount == 0 ? .noUnstagedChanges : nil
    }

    package static func stash(_ state: State, scope: StashScope = .includingUntracked) -> Blocker? {
        if state.headSHA == nil { return .noCommits }
        if state.conflictCount > 0 { return .conflicts }
        if scope == .staged, state.stagedCount == 0 { return .nothingStaged }
        return state.hasChanges ? nil : .noChanges
    }

    package static func pop(_ state: State) -> Blocker? {
        state.stashCount == 0 ? .noStash : movingHead(operation: state.operation)
    }

    package static func newBranch(head: ObjectName?) -> Blocker? {
        head == nil ? .noCommits : nil
    }

    /// Menu entries that move HEAD or rewrite history (checkout, pull, merge, rebase, cherry-pick, reset, revert, rewording, moving or dropping commits, squash, applying a stash) wait while git is in the middle of an operation; copying, opening, creating refs, fetching and pushing stay possible.
    package static func movingHead(operation: OperationProgress.Kind?) -> Blocker? {
        operation.map { .operationInProgress($0) }
    }

    /// Fast-forwarding a branch at `branchHead` to `target` is offered only when the branch is a strict ancestor of the target.
    /// Reachability can be decided from the loaded history for presentation and by Git when writing.
    package static func fastForward(branchHead: ObjectName, target: ObjectName, targetReachesBranch: Bool) -> Blocker? {
        if branchHead == target { return .upToDate }
        return targetReachesBranch ? nil : .notFastForward
    }

    /// Fast-forwarding another local branch to HEAD is offered only for a branch that is not HEAD's and is a strict ancestor of HEAD.
    package static func fastForwardToHead(branch: Ref, currentBranch: Ref?, branchHead: ObjectName, head: ObjectName?, reachableFromHead: Set<ObjectName>) -> Blocker? {
        guard let currentBranch else { return .detachedHead }
        guard let head else { return .noCommits }
        if branch == currentBranch { return .upToDate }
        return fastForward(branchHead: branchHead, target: head, targetReachesBranch: reachableFromHead.contains(branchHead))
    }

    /// Moving the checked-out branch, by a fast-forward or an interactive rebase, before a target is chosen.
    package static func movingCurrentBranch(_ state: State) -> Blocker? {
        if state.branch == nil { return .detachedHead }
        if let operation = state.operation { return .operationInProgress(operation) }
        return state.headSHA == nil ? .noCommits : nil
    }

    /// Continuing needs every conflict resolved; aborting is always possible while something runs.
    package static func continueOperation(_ state: State) -> Blocker? {
        if state.operation == nil { return .noOperation }
        return state.conflictCount > 0 ? .conflicts : nil
    }

    /// The way forward the operation banner offers.
    package enum OperationStep: Equatable {
        /// Conflicts are open: the first conflicted file opens.
        case resolve
        /// Every conflict is resolved in the working tree: the files are staged.
        case markResolved
        case `continue`
        /// The resolution left the stopped step empty, so it is left out (`--skip`).
        case skip
    }

    /// Mirrors `Worktree.continueOperation`: a conflict stop resolved to exactly HEAD (nothing staged) has nothing to commit. An edit stop, a failed exec, the plan and a merge always continue.
    package static func operationStep(_ state: State, stop: RebaseStop?) -> OperationStep {
        guard let operation = state.operation else { return .continue }
        if state.conflictCount > 0 { return state.openConflictCount > 0 ? .resolve : .markResolved }
        let stoppedOnConflict: Bool = switch operation {
        case .merge: false
        case .cherryPick, .revert: true
        case .rebase: if case .conflict? = stop { true } else { false }
        }
        return stoppedOnConflict && state.stagedCount == 0 ? .skip : .continue
    }

    package static func abortOperation(_ state: State) -> Blocker? {
        state.operation == nil ? .noOperation : nil
    }

    package static func copyBranchName(_ state: State) -> Blocker? {
        state.branch == nil ? .detachedHead : nil
    }

    /// `parentCount` is nil when no single commit is selected.
    package static func goToParent(parentCount: Int?) -> Blocker? {
        guard let parentCount else { return .noCommitSelected }
        return parentCount == 0 ? .rootCommit : nil
    }

    /// `childCount` counts the loaded commits that have the selected one as parent; nil when no single commit is selected.
    package static func goToChild(childCount: Int?) -> Blocker? {
        guard let childCount else { return .noCommitSelected }
        return childCount == 0 ? .noChildren : nil
    }

    /// Comparing the selected commit with the working directory, whose history row exists only while there are changes. `selectedCommit` is nil when no single commit is selected.
    package static func compareWithWorkingDirectory(_ state: State, selectedCommit: ObjectName?) -> Blocker? {
        guard selectedCommit != nil else { return .noCommitSelected }
        return state.hasChanges ? nil : .noChanges
    }

    package static func copyHead(_ state: State) -> Blocker? {
        state.headSHA == nil ? .noCommits : nil
    }

    /// Squashing the selected commits. `line` is HEAD's first-parent line as far as it is loaded, newest first, with each commit's parent count.
    package static func squash(_ state: State, selected: Set<ObjectName>, line: [(id: ObjectName, parentCount: Int)]) -> Blocker? {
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

    package static func stepHunk(_ state: DiffKeyState) -> Blocker? {
        if !state.hasFocus { return .diffNotFocused }
        return state.stops == 0 ? .noHunks : nil
    }

    package static func stepFile(_ state: DiffKeyState) -> Blocker? {
        state.hasFocus ? nil : .diffNotFocused
    }

    package static func editFile(_ state: DiffKeyState) -> Blocker? {
        if !state.hasFocus { return .diffNotFocused }
        return state.isEditable ? nil : .notEditable
    }

    /// What every hunk action needs before the side it acts on.
    private static func hunkAction(_ state: DiffKeyState) -> Blocker? {
        if !state.hasFocus { return .diffNotFocused }
        if state.showsWholeFile { return .wholeFileMode }
        if state.stops == 0 { return .noHunks }
        if state.selectsOnlyContext { return .onlyContextSelected }
        return nil
    }

    package static func stageHunk(_ state: DiffKeyState) -> Blocker? {
        if let blocker = hunkAction(state) { return blocker }
        if state.isUnstageable { return .nothingToStage }
        return state.isStageable ? nil : .notWorkingDirectory
    }

    package static func unstageHunk(_ state: DiffKeyState) -> Blocker? {
        if let blocker = hunkAction(state) { return blocker }
        if state.isStageable { return .nothingToUnstage }
        return state.isUnstageable ? nil : .notWorkingDirectory
    }

    package static func toggleHunk(_ state: DiffKeyState) -> Blocker? {
        if let blocker = hunkAction(state) { return blocker }
        return state.isStageable || state.isUnstageable ? nil : .notWorkingDirectory
    }

    package static func discardHunk(_ state: DiffKeyState) -> Blocker? {
        if let blocker = hunkAction(state) { return blocker }
        if state.isUnstageable { return .stagedChanges }
        return state.isStageable ? nil : .notWorkingDirectory
    }

    // MARK: File list keys

    package static func stageFiles(_ state: FileKeyState) -> Blocker? {
        if state.count == 0 { return .notWorkingDirectory }
        return state.allStageable ? nil : .notAllStageable
    }

    package static func unstageFiles(_ state: FileKeyState) -> Blocker? {
        if state.count == 0 { return .notWorkingDirectory }
        if state.hasConflicts { return .conflicts }
        return state.allUnstageable ? nil : .notAllUnstageable
    }

    /// Space leaves conflicted files alone: staging one marks it resolved, which takes the explicit Stage or the conflict view.
    package static func toggleFiles(_ state: FileKeyState) -> Blocker? {
        if state.hasConflicts { return .conflicts }
        return state.allUnstageable ? unstageFiles(state) : stageFiles(state)
    }

    package static func discardFiles(_ state: FileKeyState) -> Blocker? {
        if state.hasConflicts { return .conflicts }
        let blocker = stageFiles(state)
        return blocker == .notAllStageable && state.allUnstageable ? .stagedChanges : blocker
    }

    package static func ignoreFiles(_ files: [FileSelection]) -> Blocker? {
        files.allSatisfy { $0.source == .untracked } ? nil : .notAllUntracked
    }
}
