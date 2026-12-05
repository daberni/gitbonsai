import Foundation
import GitEngine
import XCTest
@testable import GitBonsai

final class CommandRulesTests: XCTestCase {
    private let clean = RepositoryCommandState(branch: .localBranch("main"), headSHA: "abc", upstream: "origin/main", remotes: ["origin"])

    func testPullNeedsBranchRemoteUpstreamAndNoRunningOperation() {
        XCTAssertNil(CommandRules.pull(clean))
        var state = clean
        state.upstream = nil
        XCTAssertEqual(CommandRules.pull(state), .noUpstream)
        state.remotes = []
        XCTAssertEqual(CommandRules.pull(state), .noRemote)
        state.branch = nil
        XCTAssertEqual(CommandRules.pull(state), .detachedHead)
        var rebasing = clean
        rebasing.operation = .rebase
        XCTAssertEqual(CommandRules.pull(rebasing), .operationInProgress(.rebase))
    }

    /// A second fetch, pull or push of the same kind would race the first on git's lock files; another kind may run alongside.
    func testRemoteOperationIsBlockedWhileTheSameOneRuns() {
        var state = clean
        state.remoteRunning = [.pull]
        XCTAssertEqual(CommandRules.pull(state), .remoteRunning(.pull))
        XCTAssertNil(CommandRules.push(state))
        XCTAssertNil(CommandRules.fetch(state))
        state.remoteRunning = [.push, .fetch]
        XCTAssertEqual(CommandRules.push(state), .remoteRunning(.push))
        XCTAssertEqual(CommandRules.pushTags(state), .remoteRunning(.push))
        XCTAssertEqual(CommandRules.fetch(state), .remoteRunning(.fetch))
        XCTAssertNil(CommandRules.pull(state))
    }

    func testFastForwardOnlyToADescendantOfTheBranch() {
        // a ← b ← c on one line, d forked from a.
        let reachableFromC: Set<ObjectName> = ["c", "b", "a"]
        XCTAssertNil(CommandRules.fastForward(branchHead: "a", target: "c", reachableFromTarget: reachableFromC))
        XCTAssertEqual(CommandRules.fastForward(branchHead: "c", target: "c", reachableFromTarget: reachableFromC), .upToDate)
        XCTAssertEqual(CommandRules.fastForward(branchHead: "d", target: "c", reachableFromTarget: reachableFromC), .notFastForward)
        XCTAssertNil(CommandRules.fastForward(clean))
        var state = clean
        state.operation = .merge
        XCTAssertEqual(CommandRules.fastForward(state), .operationInProgress(.merge))
        state.branch = nil
        XCTAssertEqual(CommandRules.fastForward(state), .detachedHead)
    }

    func testFastForwardToHeadOnlyForAnotherBranchBehindHead() {
        // a ← b ← c (HEAD on main), d forked from a.
        let reachableFromHead: Set<ObjectName> = ["c", "b", "a"]
        XCTAssertNil(CommandRules.fastForwardToHead(branch: .localBranch("old"), currentBranch: .localBranch("main"), branchHead: "a", head: "c", reachableFromHead: reachableFromHead))
        XCTAssertEqual(CommandRules.fastForwardToHead(branch: .localBranch("main"), currentBranch: .localBranch("main"), branchHead: "c", head: "c", reachableFromHead: reachableFromHead), .upToDate)
        XCTAssertEqual(CommandRules.fastForwardToHead(branch: .localBranch("same"), currentBranch: .localBranch("main"), branchHead: "c", head: "c", reachableFromHead: reachableFromHead), .upToDate)
        XCTAssertEqual(CommandRules.fastForwardToHead(branch: .localBranch("forked"), currentBranch: .localBranch("main"), branchHead: "d", head: "c", reachableFromHead: reachableFromHead), .notFastForward)
        XCTAssertEqual(CommandRules.fastForwardToHead(branch: .localBranch("old"), currentBranch: nil, branchHead: "a", head: "c", reachableFromHead: reachableFromHead), .detachedHead)
    }

    func testFirstPushNeedsNoUpstreamButARemoteAndACommit() {
        var state = clean
        state.upstream = nil
        XCTAssertNil(CommandRules.push(state))
        state.headSHA = nil
        XCTAssertEqual(CommandRules.push(state), .noCommits)
        XCTAssertEqual(CommandRules.pushTags(RepositoryCommandState(branch: .localBranch("main"))), .noRemote)
    }

    func testIndexCommandsFollowTheCounts() {
        var state = clean
        XCTAssertEqual(CommandRules.commit(state), .nothingStaged)
        XCTAssertEqual(CommandRules.stageAll(state), .nothingToStage)
        XCTAssertEqual(CommandRules.unstageAll(state), .nothingToUnstage)
        XCTAssertEqual(CommandRules.stash(state), .noChanges)
        XCTAssertEqual(CommandRules.commitAll(state), .noChanges)
        state.unstagedCount = 1
        XCTAssertNil(CommandRules.commitAll(state), "unstaged and untracked changes are enough, commit all stages them")
        state.stagedCount = 1
        state.unstagedCount = 2
        XCTAssertNil(CommandRules.commit(state))
        XCTAssertNil(CommandRules.stageAll(state))
        XCTAssertNil(CommandRules.unstageAll(state))
        XCTAssertNil(CommandRules.stash(state))
        state.conflictCount = 1
        XCTAssertEqual(CommandRules.commit(state), .conflicts)
        XCTAssertEqual(CommandRules.commitAll(state), .conflicts, "staging all would mark the conflicts resolved")
    }

    func testDiscardAllOnlyCountsTrackedChanges() throws {
        let untracked = StatusEntry(path: "new.txt", originalPath: nil, indexState: .unmodified, worktreeState: .unmodified, isUntracked: true, isIgnored: false, conflict: nil, isSubmodule: false)
        let edited = StatusEntry(path: "a.txt", originalPath: nil, indexState: .unmodified, worktreeState: .modified, isUntracked: false, isIgnored: false, conflict: nil, isSubmodule: false)
        let head = Worktree.Head.branch(.localBranch("main"), at: "abc")
        let onlyUntracked = RepositoryCommandState(status: RepositoryStatus(head: head, entries: [untracked]), upstream: nil, remotes: [], stashCount: 0, operation: nil)
        XCTAssertEqual(CommandRules.discardAll(onlyUntracked), .noTrackedChanges)
        XCTAssertNil(CommandRules.stageAll(onlyUntracked))
        let both = RepositoryCommandState(status: RepositoryStatus(head: head, entries: [untracked, edited]), upstream: nil, remotes: [], stashCount: 0, operation: nil)
        XCTAssertNil(CommandRules.discardAll(both))
        XCTAssertEqual(both.unstagedCount, 2)
    }

    func testOperationCommandsNeedARunningOperationAndContinueNeedsResolvedConflicts() {
        XCTAssertEqual(CommandRules.continueOperation(clean), .noOperation)
        XCTAssertEqual(CommandRules.abortOperation(clean), .noOperation)
        var state = clean
        state.operation = .cherryPick
        state.conflictCount = 2
        XCTAssertEqual(CommandRules.continueOperation(state), .conflicts)
        XCTAssertNil(CommandRules.abortOperation(state))
        XCTAssertEqual(CommandRules.rebaseInteractive(state), .operationInProgress(.cherryPick))
        XCTAssertEqual(CommandRules.checkout(state), .operationInProgress(.cherryPick))
    }

    func testStashPopAndCopyCommands() {
        XCTAssertEqual(CommandRules.pop(clean), .noStash)
        var state = clean
        state.stashCount = 1
        XCTAssertNil(CommandRules.pop(state))
        state.branch = nil
        XCTAssertEqual(CommandRules.copyBranchName(state), .detachedHead)
        XCTAssertNil(CommandRules.copyHead(state))
    }

    func testRules() {
        XCTAssertEqual(CommandRules.goToParent(parentCount: nil), .noCommitSelected)
        XCTAssertEqual(CommandRules.goToParent(parentCount: 0), .rootCommit)
        XCTAssertNil(CommandRules.goToParent(parentCount: 1))
        XCTAssertNil(CommandRules.goToParent(parentCount: 3))
        XCTAssertEqual(CommandRules.goToChild(childCount: nil), .noCommitSelected)
        XCTAssertEqual(CommandRules.goToChild(childCount: 0), .noChildren)
        XCTAssertNil(CommandRules.goToChild(childCount: 2))
    }

    func testCompareWithWorkingDirectoryNeedsACommitAndChanges() {
        let dirty = RepositoryCommandState(branch: .localBranch("main"), headSHA: "abc", unstagedCount: 1)
        XCTAssertEqual(CommandRules.compareWithWorkingDirectory(dirty, selectedCommit: nil), .noCommitSelected)
        XCTAssertEqual(CommandRules.compareWithWorkingDirectory(RepositoryCommandState(branch: .localBranch("main"), headSHA: "abc"), selectedCommit: "abc"), .noChanges)
        XCTAssertNil(CommandRules.compareWithWorkingDirectory(dirty, selectedCommit: "abc"))
    }

    func testSquashRule() {
        let state = RepositoryCommandState(branch: .localBranch("main"), headSHA: "d")
        let line: [(id: ObjectName, parentCount: Int)] = [("d", 1), ("m", 2), ("c", 1), ("b", 1), ("a", 0)]
        XCTAssertNil(CommandRules.squash(state, selected: ["c", "b"], line: Array(line.dropFirst(2))))
        XCTAssertEqual(CommandRules.squash(state, selected: ["c", "b"], line: line), .mergeAbove)
        XCTAssertEqual(CommandRules.squash(state, selected: ["d", "m"], line: line), .containsMerge)
        XCTAssertEqual(CommandRules.squash(state, selected: ["d", "c"], line: line), .notConsecutive)
        XCTAssertEqual(CommandRules.squash(state, selected: ["d", "x"], line: line), .notOnCurrentBranch)
        XCTAssertEqual(CommandRules.squash(state, selected: ["d"], line: line), .tooFewCommits)
        XCTAssertEqual(CommandRules.squash(state, selected: ["b", "a"], line: Array(line.dropFirst(2))), .rootCommit)
        XCTAssertEqual(CommandRules.squash(RepositoryCommandState(headSHA: "d"), selected: ["c", "b"], line: line), .detachedHead)
    }
}

/// The diff's single-key commands: the focus first, then the mode and options, then the side the diff shows.
final class DiffKeyRulesTests: XCTestCase {
    private let unstaged = DiffKeyState(hasFocus: true, stops: 2, isStageable: true)
    private let staged = DiffKeyState(hasFocus: true, stops: 2, isUnstageable: true)

    func testEveryCommandNeedsTheFocus() {
        var state = unstaged
        state.hasFocus = false
        for rule in [CommandRules.stepHunk, CommandRules.stepFile, CommandRules.stageHunk, CommandRules.unstageHunk, CommandRules.toggleHunk, CommandRules.discardHunk] {
            XCTAssertEqual(rule(state), .diffNotFocused)
        }
    }

    func testSidesDecideStagingUnstagingAndDiscarding() {
        XCTAssertNil(CommandRules.stageHunk(unstaged))
        XCTAssertEqual(CommandRules.unstageHunk(unstaged), .nothingToUnstage)
        XCTAssertNil(CommandRules.discardHunk(unstaged))
        XCTAssertEqual(CommandRules.stageHunk(staged), .nothingToStage)
        XCTAssertNil(CommandRules.unstageHunk(staged))
        XCTAssertEqual(CommandRules.discardHunk(staged), .stagedChanges)
        XCTAssertNil(CommandRules.toggleHunk(unstaged))
        XCTAssertNil(CommandRules.toggleHunk(staged))
        let commit = DiffKeyState(hasFocus: true, stops: 2)
        XCTAssertEqual(CommandRules.toggleHunk(commit), .notWorkingDirectory)
        XCTAssertNil(CommandRules.stepHunk(commit), "a commit's diff can still be stepped through")
    }

    func testWholeFileAndOptionsBlockHunkActionsButNotSteps() {
        var whole = unstaged
        whole.showsWholeFile = true
        XCTAssertEqual(CommandRules.stageHunk(whole), .wholeFileMode)
        XCTAssertNil(CommandRules.stepHunk(whole))
        var words = unstaged
        words.hunksChanged = true
        XCTAssertEqual(CommandRules.discardHunk(words), .hunksChangedByOptions)
        var empty = unstaged
        empty.stops = 0
        XCTAssertEqual(CommandRules.stepHunk(empty), .noHunks)
        XCTAssertEqual(CommandRules.stageHunk(empty), .noHunks)
    }
}
