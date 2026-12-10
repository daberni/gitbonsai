import Foundation
import GitEngine
import XCTest
@testable import GitBonsaiCore

final class CommandRulesTests: XCTestCase {
    private let clean = CommandRules.State(branch: .localBranch("main"), headSHA: "abc", upstream: "origin/main", remotes: ["origin"])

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

    /// One fetch, pull or push runs at a time; the others name the running one.
    func testRemoteOperationsWaitForTheRunningOne() {
        let pulling = CommandRules.State(branch: clean.branch, headSHA: clean.headSHA, upstream: clean.upstream, remotes: clean.remotes, remoteRunning: [.pull])
        XCTAssertEqual(CommandRules.pull(pulling), .remoteRunning(.pull))
        XCTAssertEqual(CommandRules.push(pulling), .remoteRunning(.pull))
        XCTAssertEqual(CommandRules.pushToRemote(pulling), .remoteRunning(.pull))
        XCTAssertEqual(CommandRules.fetch(pulling), .remoteRunning(.pull))
        XCTAssertNil(CommandRules.fetch(clean))
    }

    func testFastForwardOnlyToADescendantOfTheBranch() {
        // a ← b ← c on one line, d forked from a.
        XCTAssertNil(CommandRules.fastForward(branchHead: "a", target: "c", targetReachesBranch: true))
        XCTAssertEqual(CommandRules.fastForward(branchHead: "c", target: "c", targetReachesBranch: true), .upToDate)
        XCTAssertEqual(CommandRules.fastForward(branchHead: "d", target: "c", targetReachesBranch: false), .notFastForward)
        XCTAssertNil(CommandRules.movingCurrentBranch(clean))
        var state = clean
        state.operation = .merge
        XCTAssertEqual(CommandRules.movingCurrentBranch(state), .operationInProgress(.merge))
        state.branch = nil
        XCTAssertEqual(CommandRules.movingCurrentBranch(state), .detachedHead)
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
        XCTAssertEqual(CommandRules.pushToRemote(CommandRules.State(branch: .localBranch("main"))), .noRemote)
    }

    func testIndexCommandsFollowTheCounts() {
        XCTAssertEqual(CommandRules.commit(clean), .nothingStaged)
        XCTAssertEqual(CommandRules.stageAll(clean), .nothingToStage)
        XCTAssertEqual(CommandRules.unstageAll(clean), .nothingToUnstage)
        XCTAssertEqual(CommandRules.stash(clean), .noChanges)
        XCTAssertEqual(CommandRules.commitAll(clean), .noChanges)
        let unstaged = CommandRules.State(branch: clean.branch, headSHA: clean.headSHA, unstagedCount: 1)
        XCTAssertNil(CommandRules.commitAll(unstaged), "unstaged and untracked changes are enough, commit all stages them")
        let mixed = CommandRules.State(branch: clean.branch, headSHA: clean.headSHA, stagedCount: 1, unstagedCount: 2)
        XCTAssertNil(CommandRules.commit(mixed))
        XCTAssertNil(CommandRules.stageAll(mixed))
        XCTAssertNil(CommandRules.unstageAll(mixed))
        XCTAssertNil(CommandRules.stash(mixed))
        let conflicted = CommandRules.State(branch: clean.branch, headSHA: clean.headSHA, stagedCount: 1, unstagedCount: 2, conflictCount: 1)
        XCTAssertEqual(CommandRules.commit(conflicted), .conflicts)
        XCTAssertEqual(CommandRules.commitAll(conflicted), .conflicts, "staging all would mark the conflicts resolved")
    }

    func testDiscardAllIncludesUntrackedChanges() throws {
        let untracked = StatusEntry(path: "new.txt", originalPath: nil, indexState: .unmodified, worktreeState: .unmodified, isUntracked: true, isIgnored: false, conflict: nil, isSubmodule: false)
        let edited = StatusEntry(path: "a.txt", originalPath: nil, indexState: .unmodified, worktreeState: .modified, isUntracked: false, isIgnored: false, conflict: nil, isSubmodule: false)
        let head = Worktree.Head.branch(.localBranch("main"), at: "abc")
        let onlyUntracked = CommandRules.State(status: RepositoryStatus(head: head, entries: [untracked]), upstream: nil, remotes: [], stashCount: 0, operation: nil)
        XCTAssertNil(CommandRules.discardAll(onlyUntracked))
        XCTAssertNil(CommandRules.stageAll(onlyUntracked))
        let both = CommandRules.State(status: RepositoryStatus(head: head, entries: [untracked, edited]), upstream: nil, remotes: [], stashCount: 0, operation: nil)
        XCTAssertNil(CommandRules.discardAll(both))
        XCTAssertNotNil(CommandRules.discardAll(clean))
    }

    func testOperationCommandsNeedARunningOperationAndContinueNeedsResolvedConflicts() {
        XCTAssertEqual(CommandRules.continueOperation(clean), .noOperation)
        XCTAssertEqual(CommandRules.abortOperation(clean), .noOperation)
        let state = CommandRules.State(branch: clean.branch, headSHA: clean.headSHA, conflictCount: 2, operation: .cherryPick)
        XCTAssertEqual(CommandRules.continueOperation(state), .conflicts)
        XCTAssertNil(CommandRules.abortOperation(state))
        XCTAssertEqual(CommandRules.movingCurrentBranch(state), .operationInProgress(.cherryPick))
        XCTAssertEqual(CommandRules.movingHead(operation: state.operation), .operationInProgress(.cherryPick))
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
        let dirty = CommandRules.State(branch: .localBranch("main"), headSHA: "abc", unstagedCount: 1)
        XCTAssertEqual(CommandRules.compareWithWorkingDirectory(dirty, selectedCommit: nil), .noCommitSelected)
        XCTAssertEqual(CommandRules.compareWithWorkingDirectory(CommandRules.State(branch: .localBranch("main"), headSHA: "abc"), selectedCommit: "abc"), .noChanges)
        XCTAssertNil(CommandRules.compareWithWorkingDirectory(dirty, selectedCommit: "abc"))
    }

    func testSquashRule() {
        let state = CommandRules.State(branch: .localBranch("main"), headSHA: "d")
        let line: [(id: ObjectName, parentCount: Int)] = [("d", 1), ("m", 2), ("c", 1), ("b", 1), ("a", 0)]
        XCTAssertNil(CommandRules.squash(state, selected: ["c", "b"], line: Array(line.dropFirst(2))))
        XCTAssertEqual(CommandRules.squash(state, selected: ["c", "b"], line: line), .mergeAbove)
        XCTAssertEqual(CommandRules.squash(state, selected: ["d", "m"], line: line), .containsMerge)
        XCTAssertEqual(CommandRules.squash(state, selected: ["d", "c"], line: line), .notConsecutive)
        XCTAssertEqual(CommandRules.squash(state, selected: ["d", "x"], line: line), .notOnCurrentBranch)
        XCTAssertEqual(CommandRules.squash(state, selected: ["d"], line: line), .tooFewCommits)
        XCTAssertEqual(CommandRules.squash(state, selected: ["b", "a"], line: Array(line.dropFirst(2))), .rootCommit)
        XCTAssertEqual(CommandRules.squash(CommandRules.State(headSHA: "d"), selected: ["c", "b"], line: line), .detachedHead)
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
