import System
import AppKit
import GitEngine

/// Checking out from the history: what a row offers, and running the checkout with the questions it may raise.
@MainActor
final class CheckoutUseCase {
    struct Choice {
        let title: RefString
        let target: CheckoutTarget
        /// Set when the branch is checked out in another worktree; going there is the checkout.
        let worktreePath: FilePath?
        /// Set for a local branch behind the remote branch it follows that cannot simply be fast-forwarded on the way: once checked out it is brought up to this remote branch the way Pull joins them.
        var update: Ref? = nil
        /// Set for a local branch checked out nowhere and only behind the remote branch it follows: the branch moves there as a ref first, so the working tree switches once and a refused fast-forward leaves everything as it was.
        var fastForwardTo: Ref? = nil
    }

    /// A worktree was chosen instead of a checkout; returns the checkout of the tab that shows it now, which runs what follows there.
    var onSwitchWorktree: ((Worktree) -> CheckoutUseCase?)?
    let viewModel: RepositoryViewModel
    /// Gives the window that questions and errors are shown on.
    let prompter: any Prompting
    /// Brings a checked-out branch up to its remote branch.
    let upstreamUpdate: UpstreamUpdateUseCase

    init(context: RepositoryContext) {
        viewModel = context.model
        prompter = context.prompter
        upstreamUpdate = UpstreamUpdateUseCase(viewModel: context.model, prompter: context.prompter)
    }

    /// What a double click or the context menu offers on a history row: its branches first, the bare commit last.
    func choices(for commit: Commit) -> [Choice] {
        var choices = BranchCheckout.choices(at: commit.id, refs: viewModel.snapshot.refs, checkedOut: viewModel.currentBranch).map(choice(for:))
        if commit.id != viewModel.headSHA || viewModel.currentBranch != nil {
            choices.append(Choice(title: RefString(LocalizedStringResource("checkout.choice.commit", defaultValue: "Checkout Commit \(commit.id.pill) (Detached HEAD)", bundle: .module)), target: .commit(commit.id), worktreePath: nil))
        }
        return choices
    }

    private func choice(for checkout: BranchCheckout) -> Choice {
        // A branch checked out in another worktree can only be reached by going there; behind its remote branch, it is updated there.
        if let worktree = viewModel.snapshot.worktreesByBranch[checkout.branch], worktree != viewModel.worktree {
            guard let upstream = checkout.kind.upstream else {
                return Choice(title: RefString(LocalizedStringResource("checkout.choice.switchWorktree", defaultValue: "Switch to Worktree \(worktree.pill) (\(checkout.branch.pill))", bundle: .module)), target: .localBranch(checkout.branch), worktreePath: worktree.path)
            }
            return Choice(title: RefString(LocalizedStringResource("checkout.choice.switchWorktreeAndUpdate", defaultValue: "Switch to Worktree \(worktree.pill) and update \(checkout.branch.pill) to \(upstream.pill)", bundle: .module)), target: .localBranch(checkout.branch), worktreePath: worktree.path, update: upstream)
        }
        var choice = Choice(title: title(of: checkout), target: checkout.target, worktreePath: nil)
        if case .fastForward(let upstream) = checkout.kind, checkout.branch != viewModel.currentBranch {
            choice.fastForwardTo = upstream
        } else {
            choice.update = checkout.kind.upstream
        }
        return choice
    }

    private func title(of checkout: BranchCheckout) -> RefString {
        let branch = checkout.branch.pill.marked
        let title: LocalizedStringResource = switch checkout.kind {
        case .local: LocalizedStringResource("checkout.action.branch", defaultValue: "Checkout \(branch)", bundle: .module)
        case .fastForward(let upstream) where checkout.branch == viewModel.currentBranch: LocalizedStringResource("checkout.choice.fastForward", defaultValue: "Fast-Forward \(branch) to \(upstream.pill)", bundle: .module)
        case .fastForward(let upstream): LocalizedStringResource("checkout.choice.checkoutAndFastForward", defaultValue: "Checkout \(branch) and Fast-Forward to \(upstream.pill)", bundle: .module)
        case .diverged(let upstream, _) where checkout.branch == viewModel.currentBranch: LocalizedStringResource("checkout.choice.update", defaultValue: "Update \(branch) to \(upstream.pill)", bundle: .module)
        case .diverged(let upstream, _): LocalizedStringResource("checkout.choice.checkoutAndUpdate", defaultValue: "Checkout \(branch) and update to \(upstream.pill)", bundle: .module)
        case .ahead(let upstream, _) where checkout.branch == viewModel.currentBranch: LocalizedStringResource("checkout.choice.keepOrReset", defaultValue: "Keep or drop the own Commits of \(branch) over \(upstream.pill)…", bundle: .module)
        case .ahead(let upstream, _): LocalizedStringResource("checkout.choice.checkoutAhead", defaultValue: "Checkout \(branch) (ahead of \(upstream.pill))…", bundle: .module)
        case .createTracking(let remote): LocalizedStringResource("checkout.action.asLocalBranch", defaultValue: "Checkout \(Ref.remoteBranch(checkout.branch.shortName, on: remote).pill) as local Branch", bundle: .module)
        }
        return RefString(title)
    }

    /// A double click checks out the branch at the row. A row without a branch does nothing: a detached HEAD should be asked for, not happen by accident.
    /// A double click on a branch pill checks out that branch rather than the row's first; one on another worktree's pill switches to that worktree; one on a tag or other non-branch pill does nothing, since it names no branch.
    func activate(commit id: ObjectName, pill: PillRef? = nil) {
        switch pill {
        case nil, .branch?: break
        case .worktree(let path)?:
            if let worktree = viewModel.snapshot.worktree(at: path)?.worktree { _ = onSwitchWorktree?(worktree) }
            return
        case .tag?, .detachedHead?, .other?: return
        }
        guard let row = viewModel.history.rowIndex(of: id), viewModel.history.kinds[row] == .commit || viewModel.history.kinds[row] == .merge else { return }
        let choices = choices(for: viewModel.history.commits[row])
        let onPill = choices.first { choice in pill.map { $0 == .branch(choice.target.branch?.shortName ?? "") } ?? false }
        guard let choice = onPill ?? choices.first, choice.target != .commit(id) else { return }
        perform(choice)
    }

    /// "Checkout Commit 1a2b3c4 (Detached HEAD)", the checkout that leads the commit section of the history menus; nil where HEAD already is that commit, detached.
    func detachedEntry(for commit: Commit) -> MenuEntry? {
        guard let choice = choices(for: commit).last, case .commit = choice.target else { return nil }
        return MenuEntry(choice.title) { [weak self] in self?.perform(choice) }
    }

    /// Branches from the sidebar come in here too. A remote branch is taken the way its history pill is: to its local branch, brought up to it.
    func perform(_ target: CheckoutTarget, worktreePath: FilePath?) {
        if case .remoteBranch(let remote, let branch) = target, let choice = remoteChoice(remote: remote, branch: branch) { return perform(choice) }
        go(to: target, worktreePath: worktreePath)
    }

    /// A choice already resolved from a remote branch ends here; creating a tracking branch keeps `.remoteBranch` as its target and must not be resolved again.
    private func go(to target: CheckoutTarget, worktreePath: FilePath?) {
        if let worktree = worktreePath.flatMap({ viewModel.snapshot.worktree(at: $0)?.worktree }) { _ = onSwitchWorktree?(worktree) } else { checkout(target) }
    }

    /// `branch` as the remote names it, which is the name of the local branch too.
    private func remoteChoice(remote: Remote, branch: Ref) -> Choice? {
        let name = Ref.remoteBranch(branch.shortName, on: remote)
        guard let commit = viewModel.snapshot.refs.remoteTrackingBranch(name)?.commit else { return nil }
        let checkouts = BranchCheckout.choices(at: commit, refs: viewModel.snapshot.refs, checkedOut: viewModel.currentBranch)
        let tracking = BranchCheckout.Kind.createTracking(remote: remote)
        let matching = checkouts.first { $0.kind.upstream == name || ($0.kind == tracking && $0.branch == branch) } ?? checkouts.first { $0.branch == branch }
        return matching.map(choice(for:))
    }

    private func perform(_ choice: Choice) {
        if let upstream = choice.fastForwardTo, let branch = choice.target.branch { return fastForwardAndCheckout(branch, to: upstream) }
        guard let upstream = choice.update, let branch = choice.target.branch else { return go(to: choice.target, worktreePath: choice.worktreePath) }
        // The update runs in the tab that shows the worktree, so its Undo and its write gate are that tab's.
        if let path = choice.worktreePath, let worktree = viewModel.snapshot.worktree(at: path)?.worktree {
            guard let shown = onSwitchWorktree?(worktree) else { return }
            Task { await shown.upstreamUpdate.update(branch, to: upstream, worktreePath: path) }
            return
        }
        Task { [weak self] in
            guard let self else { return }
            if branch != viewModel.currentBranch {
                guard await checkoutReportingFailure(choice.target) else { return }
            }
            await upstreamUpdate.update(branch, to: upstream, worktreePath: nil)
        }
    }

    private func fastForwardAndCheckout(_ branch: Ref, to upstream: Ref) {
        let repository = viewModel.repository
        let command = "git fetch . \(upstream.shortName):\(branch.shortName)"
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await viewModel.write(undo: .branch(branch), operation: command) { try await repository.fastForward(branch, to: upstream.revision) }
            } catch {
                await viewModel.refresh(note: nil)
                let title = LocalizedStringResource("checkout.update.notUpdated", defaultValue: "\(branch.pill) not updated to \(upstream.pill)", bundle: .module)
                return prompter.report(error, title: title)
            }
            _ = await checkoutReportingFailure(.localBranch(branch))
        }
    }

    func checkout(_ target: CheckoutTarget) {
        Task { await checkoutReportingFailure(target) }
    }

    /// True when the switch went through cleanly; anything else has been shown.
    @discardableResult
    private func checkoutReportingFailure(_ target: CheckoutTarget) async -> Bool {
        switch await viewModel.checkout(target) {
            case .done:
                return true
            case .changesLeftInStash(let conflict):
                let alert = NSAlert()
                alert.alertStyle = .warning
                let stash = conflict.stashMessage
                let info: LocalizedStringResource = if conflict.conflictedPaths.isEmpty {
                    LocalizedStringResource("checkout.conflict.info", defaultValue: "Resolve them in the working directory. The stash “\(stash)” keeps the changes until it is dropped.", bundle: .module)
                } else {
                    LocalizedStringResource("checkout.conflict.infoWithDetails", defaultValue: "Resolve them in the working directory. The stash “\(stash)” keeps the changes until it is dropped.\n\n\(Pill.paths(conflict.conflictedPaths, separator: "\n"))", bundle: .module)
                }
                alert.setText(LocalizedStringResource("checkout.conflict.title", defaultValue: "Switched, but the carried-over changes conflict", bundle: .module), info: info)
                alert.applyRefText()
                _ = await prompter.choose(alert)
                return false
            case .failed(let error):
                prompter.report(error, title: LocalizedStringResource("failure.checkout.switchFailed", defaultValue: "Switch failed", bundle: .module))
                return false
        }
    }
}

extension CheckoutTarget {
    /// The message of the stash that carries uncommitted changes across this checkout, in the interface's language like everything the app writes into a repository.
    var stashMessage: String {
        String(localized: "stash.message.switching", defaultValue: "GitBonsai: changes when switching to \(label)", bundle: .module, comment: "Message of the stash that carries local changes across a checkout; the argument is the branch or commit switched to.")
    }
}

private extension CheckoutTarget {
    /// The local branch a checkout lands on; nil for a detached HEAD.
    var branch: Ref? {
        switch self {
        case .localBranch(let branch), .remoteBranch(_, let branch), .newBranch(let branch, _): branch
        case .commit: nil
        }
    }
}

private extension BranchCheckout.Kind {
    /// The remote branch a local branch is behind, for the kinds that bring it there.
    var upstream: Ref? {
        switch self {
        case .fastForward(let upstream), .diverged(let upstream, _), .ahead(let upstream, _): upstream
        case .local, .createTracking: nil
        }
    }
}
