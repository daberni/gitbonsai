import Foundation
import GitEngine

extension PullUseCase {
    /// What to do about a branch checked out nowhere that has diverged from its upstream.
    package enum DivergedWayOut {
        /// Check the branch out and pull it there, in the user's pull mode.
        case checkoutAndPull
        /// Drop its own commits by resetting to the upstream.
        case reset
    }

    package enum BranchOperation {
        case pull
        case checkout
        case reset
    }

    /// Pulls `branch` wherever it is: checked out here with the normal pull in the configured mode, in another worktree with a fast-forward pull there, checked out nowhere as a ref.
    package func pullBranch(_ branch: Ref) async {
        let repository = context.state.repository
        // git moves a checked-out branch only with its working tree: the one shown here takes the normal pull, one in another worktree a fast-forward pull there, and one checked out nowhere moves as a ref.
        let owner: Worktree?
        do {
            owner = try await repository.worktree(checkingOut: branch)
        } catch {
            delegate?.pullBranchDidFail(.pull, error, for: branch)
            return
        }
        if let owner, context.state.isCurrent(owner) {
            await invoke(PullVariant(mode: state.snapshot.defaultPullMode))
            return
        }
        let fastForwardOnly = PullVariant(mode: .fastForwardOnly)
        let update: Result<BranchUpdate, Error> = await context.state.remoteActivity.run(.pull) { [context] in
            do {
                // A branch checked out in another worktree gets no Undo: it would move the ref without its files.
                let undo: UndoScope? = owner == nil ? .branch(branch) : nil
                let result = try await context.write(undo: undo, operation: fastForwardOnly.commandLine) {
                    if let owner { try await owner.pull(fastForwardOnly) } else { try await repository.fastForwardToUpstream(branch) }
                }
                return .success(result)
            } catch {
                return .failure(error)
            }
        }
        let result: BranchUpdate
        do {
            result = try update.get()
        } catch is CancellationError {
            await context.refreshAfterCancel(fastForwardOnly.commandLine, focus: .followHead)
            return
        } catch let error as GitError where error.kind == .divergedPull {
            let counts = await repository.branch(branch)
            result = BranchUpdate(outcome: .diverged(ahead: counts?.ahead ?? 0, behind: counts?.behind ?? 0), commandLine: fastForwardOnly.commandLine)
        } catch {
            await context.refresh(focus: .followHead)
            delegate?.pullBranchDidFail(.pull, error, for: branch)
            return
        }
        let commandLine = owner.map { "git -C \($0.path) " + fastForwardOnly.arguments.joined(separator: " ") } ?? result.commandLine ?? ""
        // The pull needed the upstream, so only a race can lose it here; the last read one stands in then.
        guard let upstream = await repository.branch(branch)?.upstream?.trackingBranch ?? context.state.snapshot.refs.branch(branch)?.upstream?.trackingBranch else {
            await context.refresh(notes: [.command(commandLine)], focus: .followHead)
            return
        }
        switch result.outcome {
        case .integrated:
            // A fast-forward-only pull never integrates; the refresh shows whatever happened.
            await context.refresh(notes: [.command(commandLine)], focus: .followHead)
        case .fastForwarded(let commits):
            // Only a pull in a worktree carries local changes; they conflict there, not in the shown one.
            guard let owner, result.localChangesConflicted else {
                await context.refresh(notes: [.command(commandLine)], focus: .followHead)
                delegate?.pullBranchDidFastForward(branch, by: commits, to: upstream, in: owner)
                return
            }
            await context.refresh(notes: [.command(commandLine), .autostashConflicts], focus: .followHead)
            delegate?.changesLeftInStash(await .autostash(in: owner))
        case .upToDate(let reported):
            let ahead = owner == nil ? reported : await repository.branch(branch)?.ahead ?? 0
            await context.refresh(notes: [.command(commandLine)])
            delegate?.pullBranchIsUpToDate(branch, with: upstream, ahead: ahead)
        case .diverged(let ahead, let behind):
            await context.refresh(notes: [.command(commandLine)])
            await offerWayOut(branch: branch, upstream: upstream, ahead: ahead, behind: behind, in: owner)
        }
    }

    // MARK: Diverged

    /// Nothing merges or rebases on its own: the branch can be checked out and pulled with the normal pull, or reset to its upstream.
    /// A branch checked out in another worktree is pulled there, so the tab moves to that worktree instead.
    private func offerWayOut(branch: Ref, upstream: Ref, ahead: Int, behind: Int, in owner: Worktree?) async {
        let diverged = DivergedBranch(branch: branch, upstream: upstream, ahead: ahead, behind: behind)
        if let worktree = owner {
            await delegate?.pullBranchOfferSwitch(to: worktree, for: diverged)
            return
        }
        switch await delegate?.pullBranchWayOut(for: diverged) {
        case .checkoutAndPull: await checkoutAndPull(branch)
        case .reset: await reset(branch, to: upstream)
        case nil: break
        }
    }

    private func checkoutAndPull(_ branch: Ref) async {
        do {
            // Changes that stay in the stash after the switch are told by the checkout; the pull waits until they are sorted out.
            guard try await checkout.run(.localBranch(branch)) == nil else { return }
            await invoke(PullVariant(mode: state.snapshot.defaultPullMode))
        } catch {
            delegate?.pullBranchDidFail(.checkout, error, for: branch)
        }
    }

    /// Runs without asking again: the status line offers Undo, which brings the local commits back. The reset refuses if the branch moved meanwhile.
    private func reset(_ branch: Ref, to upstream: Ref) async {
        let repository = context.state.repository
        guard let head = try? await repository.commit(of: branch.revision) else { return }
        do {
            try await context.write(undo: .branch(branch), operation: "git update-ref \(branch)") { try await repository.updateBranch(branch, to: Revision("\(branch.shortName)@{upstream}"), expecting: head) }
            await context.refresh(notes: [.command("git update-ref \(branch)")], focus: .followHead)
            delegate?.pullBranchDidReset(branch, to: upstream)
        } catch {
            await context.refresh(focus: .followHead)
            delegate?.pullBranchDidFail(.reset, error, for: branch)
        }
    }
}
