import Foundation
import GitEngine
@testable import GitBonsaiCore

// Delegates that answer a use case's questions with scripted replies and record what they were asked and told.

@MainActor
final class PullSpy: PullDelegate {
    var wayOut: PullUseCase.DivergedWayOut?
    /// Runs while the question about the diverged branch is open.
    var whileAsked: () -> Void = {}
    private(set) var diverged: [DivergedBranch] = []
    private(set) var failures: [Error] = []
    private(set) var resets: [Ref] = []

    func pullBranchWayOut(for diverged: DivergedBranch) async -> PullUseCase.DivergedWayOut? {
        self.diverged.append(diverged)
        whileAsked()
        return wayOut
    }

    func pullBranchDidReset(_ branch: Ref, to upstream: Ref) { resets.append(branch) }
    func pullBranchDidFail(_ operation: PullUseCase.BranchOperation, _ error: Error, for branch: Ref) { failures.append(error) }
    func pullDidFail(_ error: Error) { failures.append(error) }
    func pullDidStopDiverged(_ diverged: DivergedBranch?, error: GitError, retry: @escaping (PullMode) -> Void) {}
    func pullDidStopOnConflicts(files: [String]) {}
    func pullBranchOfferSwitch(to worktree: Worktree, for diverged: DivergedBranch) async {}
    func pullBranchDidFastForward(_ branch: Ref, by commits: Int, to upstream: Ref, in worktree: Worktree?) {}
    func pullBranchIsUpToDate(_ branch: Ref, with upstream: Ref, ahead: Int) {}
    func changesLeftInStash(_ left: ChangesLeftInStash) {}
    private(set) var outcomes: [UseCaseOutcome] = []
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

@MainActor
final class PushSpy: PushDelegate {
    var choice: PushUseCase.RejectedChoice = .leave
    /// `canPullFirst` of every rejection, in order.
    private(set) var rejections: [Bool] = []
    private(set) var refusedForce: [Ref] = []
    private(set) var failures: [PushUseCase.Operation] = []

    func pushChoice(forRejected branch: Ref, upstream: Ref, canPullFirst: Bool, error: GitError) async -> PushUseCase.RejectedChoice {
        rejections.append(canPullFirst)
        return choice
    }

    func pushDidRefuseForce(to upstream: Ref, _ error: Error) { refusedForce.append(upstream) }
    func pushDidFail(_ operation: PushUseCase.Operation, _ error: Error) { failures.append(operation) }
    func pushUpstream(forFirstPushOf branch: Ref, remotes: [Remote]) async -> (remote: Remote, branch: String)? { nil }
    private(set) var outcomes: [UseCaseOutcome] = []
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

@MainActor
final class UpstreamUpdateSpy: UpstreamUpdateDelegate {
    var choice: UpstreamUpdateUseCase.OwnCommitsChoice = .keep
    /// `ownCommits` of every question about them.
    private(set) var asked: [Int?] = []
    private(set) var failures: [Error] = []

    func upstreamUpdateChoice(forOwnCommitsOf branch: Ref, upstream: Ref, ownCommits: Int?, mode: PullMode) async -> UpstreamUpdateUseCase.OwnCommitsChoice {
        asked.append(ownCommits)
        return choice
    }

    func upstreamUpdateShouldReset(_ branch: Ref, to upstream: Ref, lostCommits: Int?) async -> Bool { false }
    func upstreamUpdateDidStopOnConflicts(_ operation: OperationProgress.Kind, files: [String]) {}
    func upstreamUpdateDidFail(_ error: Error, updating branch: Ref, to upstream: Ref) { failures.append(error) }
    func upstreamUpdateDidReset(_ branch: Ref, to upstream: Ref) {}
    func upstreamUpdateDidFail(_ error: Error, resetting branch: Ref, to upstream: Ref) { failures.append(error) }
    func changesLeftInStash(_ left: ChangesLeftInStash) {}
    private(set) var outcomes: [UseCaseOutcome] = []
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

@MainActor
final class ResetSpy: ResetDelegate {
    var proceed = false
    private(set) var losses: [ResetUseCase.Loss] = []
    private(set) var failures: [ActionRunner.Failure] = []

    func resetShouldProceed(losing loss: ResetUseCase.Loss, on branch: Ref, to commit: Commit, hint: PublishedRewrite?) async -> Bool {
        losses.append(loss)
        return proceed
    }

    func resetDidFail(_ failure: ActionRunner.Failure) { failures.append(failure) }
    private(set) var outcomes: [UseCaseOutcome] = []
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

@MainActor
final class StagingSpy: StagingDelegate {
    /// Answers to "Discard all", taken in order; a missing answer cancels.
    var discardAllChoices: [StagingUseCase.DiscardAllChoice?] = []
    private(set) var discardAllAsked: [(scope: StagingUseCase.DiscardScope, files: Int, untracked: Int)] = []
    private(set) var failures: [ActionRunner.Failure] = []

    func stagingDiscardAllChoice(_ scope: StagingUseCase.DiscardScope, files: Int, untracked: Int) async -> StagingUseCase.DiscardAllChoice? {
        discardAllAsked.append((scope, files, untracked))
        return discardAllChoices.isEmpty ? nil : discardAllChoices.removeFirst()
    }

    func stagingShouldDiscard(_ target: StagingUseCase.DiscardTarget) async -> Bool { false }
    func stagingDidFail(_ operation: StagingUseCase.Operation, _ failure: ActionRunner.Failure) { failures.append(failure) }
    private(set) var outcomes: [UseCaseOutcome] = []
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

@MainActor
final class DeleteBranchSpy: DeleteBranchDelegate {
    var deleteWithWorktree = false
    private(set) var askedWithWorktree: [Ref] = []
    private(set) var failures: [ActionRunner.Failure] = []

    func deleteBranchShouldDelete(_ branch: Ref, with worktree: Worktree) async -> Bool {
        askedWithWorktree.append(branch)
        return deleteWithWorktree
    }

    func removalDidFail(_ operation: DeleteBranchUseCase.Operation, _ failure: ActionRunner.Failure) { failures.append(failure) }
    func deleteBranchShouldDeleteRemote(_ branch: Ref, on remote: Remote) async -> Bool { false }
    /// Without a choice, the sheet is cancelled.
    var chooseTargets: ((BranchDeletion) -> [BranchDeletion.Target])?
    private(set) var askedTargetsWithWorktree: [Ref] = []

    func deleteBranchTargets(_ deletion: BranchDeletion, with worktree: Worktree?) async -> [BranchDeletion.Target]? {
        if worktree != nil { askedTargetsWithWorktree.append(deletion.branch) }
        return chooseTargets?(deletion)
    }
    func confirmRemovingWithChanges(_ worktree: Worktree) async -> Bool { false }
    func confirmDeletingUnmerged(_ branch: Ref, unmergedCommits: Int) async -> Bool { false }
    private(set) var outcomes: [UseCaseOutcome] = []
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

@MainActor
final class RemoveWorktreeSpy: RemoveWorktreeDelegate {
    var removal: RemoveWorktreeUseCase.Removal?
    private(set) var asked: [Worktree] = []
    private(set) var unmergedCommitsAsked: [Int] = []
    private(set) var askedToDeleteUnmerged: [Ref] = []

    func worktreeRemoval(of worktree: Worktree, unmergedCommits: Int) async -> RemoveWorktreeUseCase.Removal? {
        asked.append(worktree)
        unmergedCommitsAsked.append(unmergedCommits)
        return removal
    }

    func worktreeShouldRemoveLocked(_ worktree: Worktree) async -> Bool { false }
    func worktreeRemovalDidFail(_ failure: ActionRunner.Failure, deletingBranch: Bool) {}
    func confirmRemovingWithChanges(_ worktree: Worktree) async -> Bool { false }

    func confirmDeletingUnmerged(_ branch: Ref, unmergedCommits: Int) async -> Bool {
        askedToDeleteUnmerged.append(branch)
        return false
    }
    private(set) var outcomes: [UseCaseOutcome] = []
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

@MainActor
final class FastForwardSpy: FastForwardDelegate {
    private(set) var left: [ChangesLeftInStash] = []
    private(set) var notMoved: [FastForwardUseCase.Refusal] = []
    private(set) var failures: [ActionRunner.Failure] = []
    private(set) var succeeded = 0

    func fastForwardDidSucceed(_ branch: Ref, by commits: Int, to target: FastForwardUseCase.Target) { succeeded += 1 }
    func fastForwardDidNotMove(_ branch: Ref, to target: FastForwardUseCase.Target, because reason: FastForwardUseCase.Refusal) { notMoved.append(reason) }
    func fastForwardDidFail(_ branch: Ref, _ failure: ActionRunner.Failure) { failures.append(failure) }
    func changesLeftInStash(_ left: ChangesLeftInStash) { self.left.append(left) }
    private(set) var outcomes: [UseCaseOutcome] = []
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

@MainActor
final class InteractiveRebaseSpy: InteractiveRebaseDelegate {
    /// Edits the model and returns whether to start; false cancels.
    var answer: (InteractiveRebaseUseCase.Model) -> Bool = { _ in false }
    private(set) var asked = 0
    private(set) var failures: [ActionRunner.Failure] = []

    func interactiveRebasePlan(for model: InteractiveRebaseUseCase.Model) async -> RebasePlan? {
        asked += 1
        return answer(model) ? model.plan : nil
    }

    func interactiveRebaseDidFail(_ operation: InteractiveRebaseUseCase.Operation, _ failure: ActionRunner.Failure) { failures.append(failure) }
    func interactiveRebaseDidStop(onFailedCommand command: String, output: String) {}
    func changesLeftInStash(_ left: ChangesLeftInStash) {}
    private(set) var outcomes: [UseCaseOutcome] = []
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

@MainActor
final class RewordSpy: RewordDelegate {
    private(set) var failures: [ActionRunner.Failure] = []

    func rewordDidFail(_ failure: ActionRunner.Failure) { failures.append(failure) }
    func rewordDidStop(onFailedCommand command: String, output: String) {}
    private(set) var outcomes: [UseCaseOutcome] = []
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

/// A detail panel that hands out editors without views.
@MainActor
final class FakeMessageHost: MessageEditingHost {
    private(set) var editor: FakeMessageEditor?
    private(set) var refusals = 0

    func beginEditingMessage(of commitID: ObjectName, message: String) -> (any MessageEditor)? {
        let editor = FakeMessageEditor(message: message)
        self.editor = editor
        return editor
    }

    func endEditingMessage() { editor?.isShown = false }
    func refuseEditing() { refusals += 1 }
}

@MainActor
final class FakeMessageEditor: MessageEditor {
    var message: String
    var canSave = false
    var isSaving = false
    var isShown = true
    var onSave: (() -> Void)?
    var onCancel: (() -> Void)?
    private(set) var note: RewordUseCase.Note?

    init(message: String) {
        self.message = message
    }

    var isSaveEnabled: Bool { canSave && !isSaving }
    func focus() {}
    func showNote(_ note: RewordUseCase.Note) { self.note = note }
    func showProblem(_ error: Error) {}
}

/// Collects the failures a runner reports.
@MainActor
final class FailureRecorder {
    private(set) var failures: [ActionRunner.Failure] = []
    var handler: ActionRunner.FailureHandler { { [weak self] in self?.failures.append($0) } }
}
