import AppKit
import GitEngine

/// Checking out from the history: what a row offers, and running the checkout with the questions it may raise.
@MainActor
final class CheckoutUseCase: NSObject {
    struct Choice {
        let title: RefString
        let target: CheckoutTarget
        /// Set when the branch is checked out in another worktree; going there is the checkout.
        let worktreePath: String?
        /// Set for a local branch behind the remote branch it follows that cannot simply be fast-forwarded on the way: once checked out it is brought up to this remote branch the way Pull joins them.
        var update: Ref? = nil
        /// Set for a local branch checked out nowhere and only behind the remote branch it follows: the branch moves there as a ref first, so the working tree switches once and a refused fast-forward leaves everything as it was.
        var fastForwardTo: Ref? = nil
    }

    /// A worktree was chosen instead of a checkout; returns the checkout of the tab that shows it now, which runs what follows there.
    var onSwitchWorktree: ((Worktree) -> CheckoutUseCase?)?
    let viewModel: GraphViewModel
    /// Gives the window that questions and errors are shown on.
    private let prompter: any Prompting


    init(context: RepositoryContext) {
        viewModel = context.model
        prompter = context.prompter
    }

    /// What a double click or the context menu offers on a history row: its branches first, the bare commit last.
    func choices(for commit: Commit) -> [Choice] {
        var choices = BranchCheckout.choices(at: commit.id, refs: viewModel.refs, checkedOut: viewModel.currentBranch).map(choice(for:))
        if commit.id != viewModel.headSHA || viewModel.currentBranch != nil {
            choices.append(Choice(title: RefString(LocalizedStringResource("checkout.choice.commit", defaultValue: "Checkout Commit \(commit.id.pill) (Detached HEAD)", bundle: .module)), target: .commit(commit.id), worktreePath: nil))
        }
        return choices
    }

    private func choice(for checkout: BranchCheckout) -> Choice {
        // A branch checked out in another worktree can only be reached by going there; behind its remote branch, it is updated there.
        if let worktree = viewModel.branchesInOtherWorktrees[checkout.branch] {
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
            if let worktree = viewModel.listedWorktree(at: path) { _ = onSwitchWorktree?(worktree) }
            return
        case .tag?, .detachedHead?, .other?: return
        }
        guard let row = viewModel.rowIndex(of: id), viewModel.kinds[row] == .commit || viewModel.kinds[row] == .merge else { return }
        let choices = choices(for: viewModel.commits[row])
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
    func perform(_ target: CheckoutTarget, worktreePath: String?) {
        if case .remoteBranch(let remote, let branch) = target, let choice = remoteChoice(remote: remote, branch: branch) { return perform(choice) }
        go(to: target, worktreePath: worktreePath)
    }

    /// A choice already resolved from a remote branch ends here; creating a tracking branch keeps `.remoteBranch` as its target and must not be resolved again.
    private func go(to target: CheckoutTarget, worktreePath: String?) {
        if let worktree = worktreePath.flatMap(viewModel.listedWorktree(at:)) { _ = onSwitchWorktree?(worktree) } else { checkout(target) }
    }

    /// `branch` as the remote names it, which is the name of the local branch too.
    private func remoteChoice(remote: Remote, branch: Ref) -> Choice? {
        let name = Ref.remoteBranch(branch.shortName, on: remote)
        guard let commit = viewModel.refs.remoteTrackingBranch(name)?.commit else { return nil }
        let checkouts = BranchCheckout.choices(at: commit, refs: viewModel.refs, checkedOut: viewModel.currentBranch)
        let tracking = BranchCheckout.Kind.createTracking(remote: remote)
        let matching = checkouts.first { $0.kind.upstream == name || ($0.kind == tracking && $0.branch == branch) } ?? checkouts.first { $0.branch == branch }
        return matching.map(choice(for:))
    }

    private func perform(_ choice: Choice) {
        if let upstream = choice.fastForwardTo, let branch = choice.target.branch { return fastForwardAndCheckout(branch, to: upstream) }
        guard let upstream = choice.update, let branch = choice.target.branch else { return go(to: choice.target, worktreePath: choice.worktreePath) }
        // The update runs in the tab that shows the worktree, so its Undo and its write gate are that tab's.
        if let path = choice.worktreePath, let worktree = viewModel.listedWorktree(at: path) {
            guard let shown = onSwitchWorktree?(worktree) else { return }
            Task { await shown.update(branch, to: upstream, shownPath: path) }
            return
        }
        Task { [weak self] in
            guard let self else { return }
            if branch != viewModel.currentBranch {
                guard await checkoutReportingFailure(choice.target) else { return }
            }
            await update(branch, to: upstream, shownPath: nil)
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

    /// Brings `branch`, checked out in this tab's worktree, up to `upstream` like Pull does, in the user's pull mode. With commits of its own the user first chooses between joining and resetting; a join that stops on conflicts goes on in the conflict view, as a pull's does.
    /// `shownPath` is set when the tab has just moved to that worktree, which the status line then names.
    private func update(_ branch: Ref, to upstream: Ref, shownPath: String?) async {
        let worktree = viewModel.worktree
        let mode = await worktree.repository.defaultPullMode()
        let preview = try? await worktree.updatePreview(to: upstream)
        let ownCommits: Int?? = switch preview {
        case .older: .some(nil)
        case .newer(let count) where count > 0: .some(count)
        case .same, .newer, nil: .none
        }
        if let ownCommits {
            switch await askJoinOrReset(branch, upstream, ownCommits: ownCommits, mode: mode) {
            case .join: break
            case .reset: return await reset(branch, to: upstream)
            case .keep: return
            }
        }
        let start = ContinuousClock.now
        let shown = shownPath.map(viewModel.worktreeShownNote(path:))
        do {
            let result = try await viewModel.write(undo: .branch(branch), operation: "git \(mode == .rebase ? "rebase" : "merge")") { try await worktree.integrate(upstream.revision, mode: mode) }
            let command = result.commandLine.map { "\($0) \(viewModel.elapsed(since: start))" }
            let conflicted = result.localChangesConflicted ? PullUseCase.conflictedChanges : nil
            await viewModel.refresh(note: [shown, command, conflicted].compactMap { $0 }.joined(separator: " · ").nilIfEmpty, focus: .followHead)
            if result.localChangesConflicted { prompter.toast(RefString(LocalizedStringResource("pull.toast.doneWithConflicts", defaultValue: "Pull done, local changes brought back with conflicts, stash “autostash” stays", bundle: .module)), action: prompter.showConflictsAction) }
            switch result.outcome {
            case .upToDate, .fastForwarded, .integrated: break
            case .diverged:
                await informNotUpdated(branch, upstream, reason: LocalizedStringResource("checkout.update.fastForwardOnly", defaultValue: "Both have commits of their own, and Pull is set to fast-forward only (git config pull.ff, pull.rebase). Pull with Merge or Rebase to join them.", bundle: .module))
            }
        } catch {
            await viewModel.refresh(note: shown, focus: .followHead)
            let title = LocalizedStringResource("checkout.update.notUpdated", defaultValue: "\(branch.pill) not updated to \(upstream.pill)", bundle: .module)
            await prompter.reportUnlessStopped(error, title: title, stop: .operation(mode == .rebase ? .rebase : .merge), actions: [], in: worktree)
        }
    }

    private enum JoinOrReset { case join, reset, keep }

    /// The local branch has commits that an update would leave on top (`ownCommits`) or, when the remote branch is an older state of it (nil), drop: they are joined with the remote branch the way Pull does, or dropped by a reset. For an older remote branch, or with fast-forward-only pulls, joining is not on offer and keeping them changes nothing.
    private func askJoinOrReset(_ branch: Ref, _ upstream: Ref, ownCommits: Int?, mode: PullMode) async -> JoinOrReset {
        let alert = NSAlert()
        let name = branch.pill.marked
        let remote = upstream.pill.marked
        let join: String? = switch mode {
        case _ where ownCommits == nil, .fastForwardOnly: nil
        case .rebase: String(localized: "checkout.own.rebase", defaultValue: "Rebase onto \(upstream.shortName)", bundle: .module, comment: "Button; the argument is a remote branch.")
        case .merge: String(localized: "checkout.own.merge", defaultValue: "Merge \(upstream.shortName)", bundle: .module, comment: "Button; the argument is a remote branch.")
        }
        if let count = ownCommits {
            let title = LocalizedStringResource("checkout.own.title", defaultValue: "\(name) has \(count) Commits of its own", bundle: .module)
            let info: LocalizedStringResource = if join == nil {
                LocalizedStringResource("checkout.own.infoFastForwardOnly", defaultValue: "\(remote) has new commits too, and Pull is set to fast-forward only (git config pull.ff, pull.rebase). Keep the branch as it is, or reset to \(remote) and drop them.", bundle: .module)
            } else {
                LocalizedStringResource("checkout.own.infoJoin", defaultValue: "\(remote) has new commits too. Join them as Pull does, or reset to \(remote) and drop the own commits.", bundle: .module)
            }
            alert.setText(title, info: info)
        } else {
            let title = LocalizedStringResource("checkout.older.title", defaultValue: "\(remote) is older than \(name)", bundle: .module)
            let info = LocalizedStringResource("checkout.own.infoOlder", defaultValue: "Keep the newer commits, or reset to \(remote) and drop them.", bundle: .module)
            alert.setText(title, info: info)
        }
        if let join { alert.addButton(withTitle: join) }
        addResetButton(to: alert, upstream: upstream, lostCommits: ownCommits)
        let keep = join == nil
            ? String(localized: "checkout.own.keep", defaultValue: "Keep Commits", bundle: .module, comment: "Button that leaves the branch with its own commits.")
            : String(localized: "common.cancel", defaultValue: "Cancel", bundle: .module)
        alert.addButton(withTitle: keep)
        alert.applyRefText()
        let response = await prompter.choose(alert)
        if join != nil, response == .alertFirstButtonReturn { return .join }
        if response == (join == nil ? .alertFirstButtonReturn : .alertSecondButtonReturn) { return .reset }
        return .keep
    }

    /// "Reset to origin/x" names how many commits it drops when that is known, and that it drops some when the count is unknown (nil); plain text only, as buttons take no pills.
    private func addResetButton(to alert: NSAlert, upstream: Ref, lostCommits: Int?) {
        let title = switch lostCommits {
        case nil: String(localized: "checkout.own.resetDroppingUnknown", defaultValue: "Reset to \(upstream.shortName), drop the own Commits", bundle: .module, comment: "Destructive button; the argument is a remote branch. The number of local commits it drops is not known.")
        case let count? where count > 0: String(localized: "checkout.own.resetDropping", defaultValue: "Reset to \(upstream.shortName), drop \(count) Commits", bundle: .module, comment: "Destructive button; a remote branch and the number of local commits it drops.")
        default: String(localized: "checkout.own.reset", defaultValue: "Reset to \(upstream.shortName)", bundle: .module, comment: "Destructive button; the argument is a remote branch.")
        }
        alert.addButton(withTitle: title).hasDestructiveAction = true
    }

    /// Drops the own commits of the branch checked out in this tab's worktree with `git reset --keep`, which refuses rather than lose uncommitted changes. Undo in the status line brings the commits back.
    private func reset(_ branch: Ref, to upstream: Ref) async {
        let worktree = viewModel.worktree
        let command = "git reset --keep \(upstream.shortName)"
        do {
            try await viewModel.write(undo: .head, operation: command) { try await worktree.reset(to: upstream.revision, mode: .keep) }
            await viewModel.refresh(note: command, focus: .followHead)
            prompter.toast(RefString(LocalizedStringResource("branch.reset.done", defaultValue: "\(branch.pill) reset to \(upstream.pill)", bundle: .module)))
        } catch {
            await viewModel.refresh(note: nil, focus: .followHead)
            prompter.report(error, title: LocalizedStringResource("failure.branch.notReset", defaultValue: "\(branch.pill) not reset", bundle: .module))
        }
    }

    private func informNotUpdated(_ branch: Ref, _ upstream: Ref, reason: LocalizedStringResource) async {
        let worktree = viewModel.worktree
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.setText(LocalizedStringResource("checkout.update.notUpdated", defaultValue: "\(branch.pill) not updated to \(upstream.pill)", bundle: .module), info: reason)
        alert.addButton(withTitle: String(localized: "common.ok", defaultValue: "OK", bundle: .module))
        // Only a preview that was read says how many commits the reset drops; a failed one must not read as none.
        let lost: Int? = switch try? await worktree.updatePreview(to: upstream) {
        case .newer(let count): count
        case .same: 0
        case .older, nil: nil
        }
        addResetButton(to: alert, upstream: upstream, lostCommits: lost)
        alert.applyRefText()
        if await prompter.choose(alert) == .alertSecondButtonReturn { await reset(branch, to: upstream) }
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
                present(alert) { _ in }
                return false
            case .failed(let message):
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = String(localized: "failure.checkout.switchFailed", defaultValue: "Switch failed", bundle: .module)
                alert.informativeText = message
                present(alert) { _ in }
                return false
        }
    }

    private func present(_ alert: NSAlert, completion: @escaping @MainActor (NSApplication.ModalResponse) -> Void) {
        guard let window = prompter.window else { return }
        alert.applyRefText()
        alert.beginSheetModal(for: window) { response in completion(response) }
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

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
