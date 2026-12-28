import Foundation
import GitEngine

/// A branch and its upstream that both have commits of their own.
package struct DivergedBranch {
    package let branch: Ref
    /// Where the branch was when its commits were counted; a reset goes ahead only while it is still there.
    let commit: ObjectName
    package let upstream: Ref
    package let ahead: Int
    package let behind: Int

    /// Nil when `branch` has no upstream to count against.
    init?(_ branch: Branch) {
        guard let upstream = branch.upstream?.trackingBranch, let ahead = branch.ahead, let behind = branch.behind else { return nil }
        self.branch = branch.ref
        commit = branch.commit
        self.upstream = upstream
        self.ahead = ahead
        self.behind = behind
    }
}

/// The decisions a pull waits for, and how it ended. The caller picks how to tell.
/// Every method starts with the use case's name, so one type can answer for several use cases.
@MainActor
package protocol PullDelegate: ChangesLeftInStashReporting, UseCaseDelegate {
    // MARK: The checked-out branch

    /// The pull went through; the local changes conflicted on their way back and stay in git's autostash.
    /// A fast-forward-only pull found commits on both sides; `retry` pulls again with the mode that joins them. `diverged` is nil when the counts could not be read.
    func pullDidStopDiverged(_ diverged: DivergedBranch?, error: GitError, retry: @escaping (PullMode) -> Void)
    /// The pull stopped on conflicts in `files`, empty when they could not be read; the operation goes on in the conflict view.
    func pullDidStopOnConflicts(files: [String])
    func pullDidFail(_ error: Error)

    // MARK: A named branch

    /// The branch has diverged and is checked out in another worktree, where the user can continue the pull.
    func pullBranchOfferSwitch(to worktree: Worktree, for diverged: DivergedBranch) async
    /// The branch has diverged and is checked out nowhere: check it out here and pull, reset it to its upstream, or nil to leave it.
    func pullBranchWayOut(for diverged: DivergedBranch) async -> PullUseCase.DivergedWayOut?

    /// `branch` moved up to `upstream`, here or in the worktree `worktree` it is checked out in.
    func pullBranchDidFastForward(_ branch: Ref, by commits: Int, to upstream: Ref, in worktree: Worktree?)
    /// `branch` already has every commit of `upstream`; `ahead` of its own are not pushed yet.
    func pullBranchIsUpToDate(_ branch: Ref, with upstream: Ref, ahead: Int)
    /// `branch` dropped its own commits and is at `upstream` now.
    func pullBranchDidReset(_ branch: Ref, to upstream: Ref)
    func pullBranchDidFail(_ operation: PullUseCase.BranchOperation, _ error: Error, for branch: Ref)
}

/// Pulling: the checked-out branch in one of its modes, or any local branch by name, which is only ever fast-forwarded where it is not checked out here.
@MainActor
package final class PullUseCase {
    let context: RepositoryContext
    package var state: RepositoryState { context.state }
    let checkout: CheckoutUseCase
    /// Without one nothing is asked: a diverged branch is left alone and outcomes go untold.
    package weak var delegate: (any PullDelegate)?

    package init(context: RepositoryContext, checkout: CheckoutUseCase) {
        self.context = context
        self.checkout = checkout
    }

    private var branch: Ref? { state.currentBranch }

    /// Pulls and refreshes the tab; true when the pull went through. Local changes come along through `--autostash`: when they conflict on the way back, that ends as conflicts to resolve, not as a failure.
    @discardableResult
    package func invoke(_ variant: PullVariant) async -> Bool {
        let outcome = await pull(variant)
        delegate?.useCaseDidFinish(outcome)
        return outcome == .succeeded
    }

    /// A diverged pull ends as failed once the delegate heard of it; the retry it was offered is a pull of its own.
    func pull(_ variant: PullVariant) async -> UseCaseOutcome {
        guard CommandRules.pull(context.state.commandState) == nil else { return .declined }
        return await context.state.remoteActivity.run(.pull, command: variant.commandLine) { [self] in await pullAndRefresh(variant) }
    }

    private func pullAndRefresh(_ variant: PullVariant) async -> UseCaseOutcome {
        let worktree = context.state.worktree
        let focus = HistoryFocusBehavior.followSelectedHead(from: context.state.headSHA)
        do {
            let result = try await context.write(undo: .head, operation: variant.commandLine) { try await Signposts.measure("pull", variant.commandLine) { try await worktree.pull(variant) } }
            context.state.size.outdate()
            var notes: [StatusLine.Note] = [.command(variant.commandLine)]
            if result.localChangesConflicted { notes.append(.autostashConflicts) }
            await context.refresh(notes: notes, focus: focus)
            if result.localChangesConflicted { delegate?.changesLeftInStash(await .autostash(in: worktree)) }
            return .succeeded
        } catch is CancellationError {
            await context.refreshAfterCancel(variant.commandLine, focus: focus)
            return .declined
        } catch let error as GitError where error.kind == .divergedPull {
            await context.refresh(focus: focus)
            await offerRebase(after: error)
        } catch {
            await context.refresh(focus: focus)
            if (error as? GitError)?.stoppedOnConflict == true {
                delegate?.pullDidStopOnConflicts(files: await ActionRunner.conflictedFiles(in: worktree))
            } else {
                delegate?.pullDidFail(error)
            }
        }
        return .failed
    }

    /// A fast-forward-only pull found commits on both sides; the local ones can go on top of the upstream, or the two can be merged.
    /// The pull fetched first, so the counts are read again rather than taken from before it.
    private func offerRebase(after error: GitError) async {
        let fresh: Branch? = if let branch { await context.state.repository.branch(branch) } else { nil }
        delegate?.pullDidStopDiverged(fresh.flatMap(DivergedBranch.init), error: error) { [self] mode in Task { await invoke(PullVariant(mode: mode)) } }
    }
}
