import System
import Foundation
import GitEngine

/// What an update to the remote branch leaves to whoever runs it: the decisions it waits for, and how the update ended. The caller picks how to ask and tell.
@MainActor
package protocol UpstreamUpdateDelegate: ChangesLeftInStashReporting, UseCaseDelegate {
    // MARK: Decisions

    /// `branch` has commits that the update would leave on top (`ownCommits`), or, when the remote branch is an older state of it (nil), drop.
    func upstreamUpdateChoice(forOwnCommitsOf branch: Ref, upstream: Ref, ownCommits: Int?, mode: PullMode) async -> UpstreamUpdateUseCase.OwnCommitsChoice
    /// The update stopped because both have commits and pulls are fast-forward only; true resets to the remote branch, dropping `lostCommits` (nil when unknown).
    func upstreamUpdateShouldReset(_ branch: Ref, to upstream: Ref, lostCommits: Int?) async -> Bool

    // MARK: Outcomes

    /// The update went through; the local changes conflicted on their way back and stay in git's autostash.
    /// The merge or rebase stopped on conflicts in `files`, empty when they could not be read; it goes on in the conflict view.
    func upstreamUpdateDidStopOnConflicts(_ operation: OperationProgress.Kind, files: [String])
    func upstreamUpdateDidFail(_ error: Error, updating branch: Ref, to upstream: Ref)
    /// The own commits of `branch` are dropped; it is at `upstream` now.
    func upstreamUpdateDidReset(_ branch: Ref, to upstream: Ref)
    func upstreamUpdateDidFail(_ error: Error, resetting branch: Ref, to upstream: Ref)
}

/// Bringing a branch up to the remote branch it was checked out from, the way Pull joins them, or dropping its own commits. A checkout runs it once the branch is checked out in the tab it belongs to.
@MainActor
package struct UpstreamUpdateUseCase {
    /// What to do with the commits a branch has of its own when it is brought up to its remote branch.
    package enum OwnCommitsChoice {
        /// Join them with the remote branch, in the user's pull mode.
        case join
        /// Drop them by resetting to the remote branch.
        case reset
        /// Leave the branch as it is.
        case keep
    }

    let context: RepositoryContext
    /// Without one, own commits are kept, a refused fast-forward resets nothing and outcomes go untold.
    package weak var delegate: (any UpstreamUpdateDelegate)?

    package init(context: RepositoryContext, delegate: (any UpstreamUpdateDelegate)? = nil) {
        self.context = context
        self.delegate = delegate
    }

    /// Brings `branch`, checked out in this tab's worktree, up to `upstream` like Pull does, in the user's pull mode. With commits of its own the user first chooses between joining and resetting; a join that stops on conflicts goes on in the conflict view, as a pull's does.
    /// `worktreePath` is set when the tab has just moved to that worktree, which the status line then names.
    func update(_ branch: Ref, to upstream: Ref, worktreePath: FilePath?) async {
        let outcome = await bringUp(branch, to: upstream, worktreePath: worktreePath)
        delegate?.useCaseDidFinish(outcome)
    }

    private func bringUp(_ branch: Ref, to upstream: Ref, worktreePath: FilePath?) async -> UseCaseOutcome {
        let worktree = context.state.worktree
        let mode = context.state.snapshot.defaultPullMode
        let preview: BranchUpdatePreview
        do {
            preview = try await worktree.updatePreview(to: upstream)
        } catch {
            // Own commits that were not counted must not be joined unasked.
            delegate?.upstreamUpdateDidFail(error, updating: branch, to: upstream)
            return .failed
        }
        let choice: OwnCommitsChoice
        switch preview {
        case .older:
            choice = await delegate?.upstreamUpdateChoice(forOwnCommitsOf: branch, upstream: upstream, ownCommits: nil, mode: mode) ?? .keep
        case .newer(let count) where count > 0:
            choice = await delegate?.upstreamUpdateChoice(forOwnCommitsOf: branch, upstream: upstream, ownCommits: count, mode: mode) ?? .keep
        case .same, .newer:
            choice = .join
        }
        switch choice {
        case .keep: return .declined
        case .reset: return await reset(branch, to: upstream)
        case .join: break
        }
        let start = ContinuousClock.now
        let shown: [StatusLine.Note] = worktreePath.map { [.showingWorktree($0.name)] } ?? []
        do {
            let result = try await context.write(undo: .branch(branch), operation: "git \(mode == .rebase ? "rebase" : "merge")") { try await worktree.integrate(upstream.revision, mode: mode) }
            var notes = shown
            if let command = result.commandLine { notes.append(.completed(command, elapsed: start.duration(to: .now))) }
            if result.localChangesConflicted { notes.append(.autostashConflicts) }
            await context.refresh(notes: notes, focus: .followHead)
            switch result.outcome {
            case .upToDate, .fastForwarded, .integrated:
                if result.localChangesConflicted { delegate?.changesLeftInStash(await .autostash(in: worktree)) }
                return .succeeded
            case .diverged:
                return await informNotUpdated(branch, upstream)
            }
        } catch {
            await context.refresh(notes: shown, focus: .followHead)
            if (error as? GitError)?.stoppedOnConflict == true {
                delegate?.upstreamUpdateDidStopOnConflicts(mode == .rebase ? .rebase : .merge, files: await ActionRunner.conflictedFiles(in: worktree))
            } else {
                delegate?.upstreamUpdateDidFail(error, updating: branch, to: upstream)
            }
            return .failed
        }
    }

    /// Drops the own commits of the branch checked out in this tab's worktree with `git reset --keep`, which refuses rather than lose uncommitted changes. Undo in the status line brings the commits back.
    /// Known limitation: a commit that lands between the question and the reset is dropped too, because `git reset` on the checked-out branch takes no expected old commit; Undo brings it back as well.
    private func reset(_ branch: Ref, to upstream: Ref) async -> UseCaseOutcome {
        let worktree = context.state.worktree
        let command = "git reset --keep \(upstream.shortName)"
        do {
            try await context.write(undo: .head, operation: command) { try await worktree.reset(to: upstream.revision, mode: .keep) }
            await context.refresh(notes: [.command(command)], focus: .followHead)
            delegate?.upstreamUpdateDidReset(branch, to: upstream)
            return .succeeded
        } catch {
            await context.refresh(focus: .followHead)
            delegate?.upstreamUpdateDidFail(error, resetting: branch, to: upstream)
            return .failed
        }
    }

    private func informNotUpdated(_ branch: Ref, _ upstream: Ref) async -> UseCaseOutcome {
        let worktree = context.state.worktree
        // Only a preview that was read says how many commits the reset drops; a failed one must not read as none.
        let lost: Int? = switch try? await worktree.updatePreview(to: upstream) {
        case .newer(let count): count
        case .same: 0
        case .older, nil: nil
        }
        guard await delegate?.upstreamUpdateShouldReset(branch, to: upstream, lostCommits: lost) == true else { return .declined }
        return await reset(branch, to: upstream)
    }
}
