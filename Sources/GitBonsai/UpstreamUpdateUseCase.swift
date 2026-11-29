import System
import AppKit
import GitEngine

/// Bringing a branch up to the remote branch it was checked out from, the way Pull joins them, or dropping its own commits. A checkout runs it once the branch is checked out in the tab it belongs to.
@MainActor
struct UpstreamUpdateUseCase {
    let viewModel: RepositoryViewModel
    let prompter: any Prompting

    /// Brings `branch`, checked out in this tab's worktree, up to `upstream` like Pull does, in the user's pull mode. With commits of its own the user first chooses between joining and resetting; a join that stops on conflicts goes on in the conflict view, as a pull's does.
    /// `worktreePath` is set when the tab has just moved to that worktree, which the status line then names.
    func update(_ branch: Ref, to upstream: Ref, worktreePath: FilePath?) async {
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
        let shown = worktreePath.map(viewModel.worktreeShownNote(path:))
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
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
