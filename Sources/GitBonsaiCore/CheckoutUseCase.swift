import Foundation
import GitEngine

/// How a checkout ended when it did not go through cleanly. It asks nothing itself; the update of a checked-out branch to its remote branch asks through `UpstreamUpdateDelegate`.
@MainActor
package protocol CheckoutDelegate: ChangesLeftInStashReporting {
    /// The switch went through, but the changes carried over stay in a stash.
    /// `branch` could not be moved up to `upstream` ahead of its checkout, which did not run then.
    func checkoutDidFail(_ error: Error, fastForwarding branch: Ref, to upstream: Ref)
    func checkoutDidFail(_ error: Error)
}

/// Checking out a branch, a commit or a new branch, with the questions it may raise.
@MainActor
package final class CheckoutUseCase {
    private struct Choice {
        let target: CheckoutTarget
        /// Set when the branch is checked out in another worktree; going there is the checkout.
        let worktree: Worktree?
        /// Set for a local branch behind the remote branch it follows that cannot simply be fast-forwarded on the way: once checked out it is brought up to this remote branch the way Pull joins them.
        var update: Ref? = nil
        /// Set for a local branch checked out nowhere and only behind the remote branch it follows: the branch moves there as a ref first, so the working tree switches once and a refused fast-forward leaves everything as it was.
        var fastForwardTo: Ref? = nil
    }

    /// A worktree was chosen instead of a checkout; returns the checkout of the tab that shows it now, which runs what follows there.
    package var onSwitchWorktree: ((Worktree) -> CheckoutUseCase?)?
    private let context: RepositoryContext
    package var state: RepositoryState { context.state }
    package weak var delegate: (any CheckoutDelegate)?
    /// Brings a checked-out branch up to its remote branch.
    var upstreamUpdate: UpstreamUpdateUseCase { UpstreamUpdateUseCase(context: context, delegate: upstreamUpdateDelegate) }
    /// Asks and tells for the update of a checked-out branch to its remote branch.
    package weak var upstreamUpdateDelegate: (any UpstreamUpdateDelegate)?

    package init(context: RepositoryContext) {
        self.context = context
    }

    private func choice(for checkout: BranchCheckout) -> Choice {
        // A branch checked out in another worktree can only be reached by going there; behind its remote branch, it is updated there.
        if let worktree = state.snapshot.worktreesByBranch[checkout.branch], worktree != state.worktree {
            return Choice(target: .localBranch(checkout.branch), worktree: worktree, update: upstream(of: checkout.kind))
        }
        var choice = Choice(target: checkout.target, worktree: nil)
        if case .fastForward(let upstream) = checkout.kind, checkout.branch != state.currentBranch {
            choice.fastForwardTo = upstream
        } else {
            choice.update = upstream(of: checkout.kind)
        }
        return choice
    }

    /// A row without a branch does nothing: detached checkout requires an explicit command.
    package func activate(commit id: ObjectName, branch: String?) {
        guard let row = state.history.rowIndex(of: id), state.history.kinds[row] == .commit || state.history.kinds[row] == .merge else { return }
        let choices = BranchCheckout.choices(at: id, refs: state.snapshot.refs, checkedOut: state.currentBranch, named: branch)
        if let checkout = choices.first { perform(choice(for: checkout)) }
    }

    private func choice(for target: CheckoutTarget) -> Choice? {
        switch target {
        case .localBranch(let ref):
            guard !state.isCheckedOut(ref) else { return nil }
            return Choice(target: target, worktree: state.otherWorktree(checkingOut: ref))
        case .remoteBranch(let remote, let branch):
            let ref = Ref.remoteBranch(branch.shortName, on: remote)
            guard let tracking = state.snapshot.refs.remoteTrackingBranch(ref), let checkout = remoteCheckout(for: tracking) else { return nil }
            return choice(for: checkout)
        case .commit(let id):
            guard state.currentBranch != nil || id != state.headSHA else { return nil }
        case .newBranch:
            break
        }
        return Choice(target: target, worktree: nil)
    }

    package func blocker(for target: CheckoutTarget) -> CommandRules.Blocker? {
        guard let choice = choice(for: target) else { return .checkedOut }
        return blocker(for: choice)
    }

    private func blocker(for choice: Choice) -> CommandRules.Blocker? {
        // Going to another worktree moves no HEAD here; an update there is checked against that worktree once it is shown.
        if choice.worktree != nil { return nil }
        return CommandRules.movingHead(operation: state.operationProgress?.kind)
    }

    package func perform(_ target: CheckoutTarget) {
        if let choice = choice(for: target) { perform(choice) }
    }

    package func checkoutBranch(for remote: RemoteTrackingBranch) -> Ref? {
        remoteCheckout(for: remote)?.branch
    }

    private func remoteCheckout(for remote: RemoteTrackingBranch) -> BranchCheckout? {
        BranchCheckout.choice(for: remote, refs: state.snapshot.refs, checkedOut: state.currentBranch)
    }

    private func perform(_ choice: Choice) {
        guard blocker(for: choice) == nil else { return }
        if let upstream = choice.fastForwardTo, let branch = choice.target.branch { return fastForwardAndCheckout(branch, to: upstream) }
        if let worktree = choice.worktree {
            let shown = onSwitchWorktree?(worktree)
            guard let shown, let upstream = choice.update, let branch = choice.target.branch else { return }
            // The update uses the Undo and write gate of the tab that now shows the worktree. Its state may still be loading, so the operation is read from git.
            Task {
                guard CommandRules.movingHead(operation: await worktree.operationInProgress()?.kind) == nil else { return }
                await shown.upstreamUpdate.update(branch, to: upstream, worktreePath: worktree.path)
            }
            return
        }
        guard let upstream = choice.update, let branch = choice.target.branch else {
            Task { await checkoutReportingFailure(choice.target) }
            return
        }
        Task { [weak self] in
            guard let self else { return }
            if branch != state.currentBranch {
                guard await checkoutReportingFailure(choice.target) else { return }
            }
            await upstreamUpdate.update(branch, to: upstream, worktreePath: nil)
        }
    }

    private func fastForwardAndCheckout(_ branch: Ref, to upstream: Ref) {
        let repository = state.repository
        let command = "git fetch . \(upstream.shortName):\(branch.shortName)"
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await context.write(undo: .branch(branch), operation: command) { try await repository.fastForward(branch, to: upstream.revision) }
            } catch {
                await context.refresh()
                delegate?.checkoutDidFail(error, fastForwarding: branch, to: upstream)
                return
            }
            _ = await checkoutReportingFailure(.localBranch(branch))
        }
    }

    /// Runs the switch for checkout, branch creation and pull, carrying the local changes over in a stash. Each caller presents failures in its own UI; changes that stay in the stash are told to the delegate and returned.
    @discardableResult
    func run(_ target: CheckoutTarget) async throws -> ChangesLeftInStash? {
        let worktree = state.worktree
        // The target is part of the name: the write queue drops a waiting write named like one already waiting, and two checkouts differ by where they go.
        let command = target.commandLine
        context.setNotes([.switching])
        let start = ContinuousClock.now
        let left: ChangesLeftInStash?
        do {
            left = try await context.write(undo: target.undoScope, operation: command) {
                if let blocker = CommandRules.movingHead(operation: await worktree.operationInProgress()?.kind) { throw blocker }
                return try await ActionRunner.withStashedChanges(in: worktree, message: "GitBonsai: changes when switching to \(target.label)") { try await worktree.switchTo(target) }.left
            }
        } catch let failure as StashedOperationFailure {
            await context.refresh()
            delegate?.changesLeftInStash(failure.left)
            throw failure.operationError
        } catch let error as GitError {
            // The switch may already have changed the worktree.
            await context.refresh()
            throw error
        } catch {
            context.setNotes([])
            throw error
        }
        await context.refresh(notes: [.completed(command, elapsed: start.duration(to: .now))], focus: .current)
        if let left { delegate?.changesLeftInStash(left) }
        return left
    }

    @discardableResult
    private func checkoutReportingFailure(_ target: CheckoutTarget) async -> Bool {
        do {
            return try await run(target) == nil
        } catch {
            delegate?.checkoutDidFail(error)
        }
        return false
    }

    /// The remote branch a local branch is behind, for the kinds that bring it there.
    private func upstream(of kind: BranchCheckout.Kind) -> Ref? {
        switch kind {
        case .fastForward(let upstream), .diverged(let upstream, _), .ahead(let upstream, _): upstream
        case .local, .createTracking: nil
        }
    }
}

private extension CheckoutTarget {
    var commandLine: String {
        switch self {
        case .localBranch(let branch), .remoteBranch(_, let branch): "git switch \(branch.shortName)"
        case .newBranch(let branch, _): "git switch -c \(branch.shortName)"
        case .commit(let id): "git switch --detach \(id.short)"
        }
    }

    /// The local branch a checkout lands on; nil for a detached HEAD.
    var branch: Ref? {
        switch self {
        case .localBranch(let branch), .remoteBranch(_, let branch), .newBranch(let branch, _): branch
        case .commit: nil
        }
    }
}
