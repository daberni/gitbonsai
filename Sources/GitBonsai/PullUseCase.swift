import Foundation
import GitEngine

/// Pulling: the checked-out branch with the toolbar's modes, and any local branch from its menu. A branch that is not checked out is only ever fast-forwarded; a diverged one is left alone with a way out offered.
@MainActor
final class PullUseCase {
    let prompter: any Prompting
    let status: UpstreamStatus
    private let viewModel: RepositoryViewModel
    /// Moves the tab to another worktree, like a double click on it in the sidebar.
    var onSwitchWorktree: ((Worktree) -> Void)?

    init(context: RepositoryContext, status: UpstreamStatus) {
        viewModel = context.model
        prompter = context.prompter
        self.status = status
    }

    private var branch: Ref? { status.branch }
    private var upstream: Upstream? { status.upstream }
    var defaultMode: PullMode { status.defaultMode }

    // MARK: Menus

    /// The three modes, the default marked and first; every mode carries local changes. Without an upstream the Pull button is disabled and its menu stays empty.
    func groups() -> [[MenuEntry]] {
        guard let branch, let upstream else { return [] }
        let header = MenuEntry.header(LocalizedStringResource("pull.menu.header", defaultValue: "Pull \(upstream.trackingBranch.pill) into \(branch.pill)", bundle: .module))
        let modes = [defaultMode] + PullMode.allCases.filter { $0 != defaultMode }
        let entries = modes.map { mode in
            var entry = pullEntry(Self.title(of: mode), PullVariant(mode: mode))
            if mode == defaultMode { entry.marker = String(localized: "common.default", defaultValue: "Default", bundle: .module, comment: "Marks the default app in the list of editors or terminals.") }
            return entry
        }
        return [[header] + entries]
    }

    private static func title(of mode: PullMode) -> LocalizedStringResource {
        switch mode {
        case .fastForwardOnly: LocalizedStringResource("pull.menu.fastForwardOnly", defaultValue: "Fast-Forward only", bundle: .module)
        case .merge: LocalizedStringResource("pull.mode.merge", defaultValue: "Merge", bundle: .module, comment: "Pull mode.")
        case .rebase: LocalizedStringResource("pull.mode.rebase", defaultValue: "Rebase", bundle: .module, comment: "Pull mode.")
        }
    }

    /// "Pull <branch>" for a local branch with an upstream, nil for anything else.
    func entry(for ref: Ref) -> MenuEntry? {
        guard ref.kind == .branch, viewModel.snapshot.refs.branch(ref)?.upstream != nil else { return nil }
        let name = ref
        return MenuEntry(LocalizedStringResource("branch.menu.pull", defaultValue: "Pull \(name.pill)", bundle: .module)) { [weak self] in self?.pull(name) }
    }

    private func pullEntry(_ title: LocalizedStringResource, _ variant: PullVariant) -> MenuEntry {
        var entry = MenuEntry(title) { [weak self] in self?.pull(variant) }
        entry.toolTip = variant.commandLine
        return entry
    }

    // MARK: Current branch

    func pull(_ variant: PullVariant) {
        Task { await performPull(variant) }
    }

    /// Pulls and refreshes the tab; true when the pull went through. Local changes come along through `--autostash`: when they conflict on the way back, the working directory shows the conflicts, and the status line and a toast say so, without a sheet.
    @discardableResult
    func performPull(_ variant: PullVariant) async -> Bool {
        guard !viewModel.remoteActivity.isRunning(.pull) else { return false }
        return await viewModel.remoteActivity.run(.pull) { [self] in await pullAndRefresh(variant) }
    }

    private func pullAndRefresh(_ variant: PullVariant) async -> Bool {
        let worktree = viewModel.worktree
        let focus = HistoryFocusBehavior.followSelectedHead(from: viewModel.headSHA)
        let unknownUpstream = String(localized: "pull.diverged.upstreamName", defaultValue: "Upstream", bundle: .module, comment: "Stands for the upstream branch when its name is unknown.")
        let upstreamName = upstream?.trackingBranch.pill ?? Pill(text: unknownUpstream, kind: .remoteBranch)
        do {
            let result = try await viewModel.write(operation: variant.commandLine) { try await Signposts.measure("pull", variant.commandLine) { try await worktree.pull(variant) } }
            await viewModel.refresh(note: variant.commandLine + (result.localChangesConflicted ? " · " + Self.conflictedChanges : ""), focus: focus)
            if result.localChangesConflicted { prompter.toast(RefString(LocalizedStringResource("pull.toast.doneWithConflicts", defaultValue: "Pull done, local changes brought back with conflicts, stash “autostash” stays", bundle: .module)), action: prompter.showConflictsAction) }
            return true
        } catch is CancellationError {
            await viewModel.refreshAfterCancel(variant.commandLine, focus: focus)
        } catch let error as GitError where error.kind == .divergedPull {
            await viewModel.refresh(note: nil, focus: focus)
            await offerRebase(after: error, upstream: upstreamName)
        } catch {
            await viewModel.refresh(note: nil, focus: focus)
            await prompter.reportUnlessStopped(error, title: LocalizedStringResource("failure.pull.failed", defaultValue: "Pull failed", bundle: .module), stop: .pull, actions: [], in: worktree)
        }
        return false
    }

    /// The status line after a pull whose carried changes conflicted on the way back.
    static let conflictedChanges = String(localized: "pull.toast.conflictedChanges", defaultValue: "local changes brought back with conflicts, stash “autostash” stays", bundle: .module, comment: "Status line after a pull, after the git command.")

    /// A fast-forward-only pull found commits on both sides; the local ones can go on top of the upstream, or the two can be merged.
    /// The pull fetched first, so the counts are read again rather than taken from before it.
    private func offerRebase(after error: GitError, upstream: Pill) async {
        let fresh: Branch? = if let branch { await viewModel.repository.branch(branch) } else { nil }
        let summary: LocalizedStringResource = if let ahead = fresh?.ahead, let behind = fresh?.behind {
            LocalizedStringResource("pull.diverged.infoCounts", defaultValue: "Local commits: \(ahead), new on \(upstream.pill): \(behind).", bundle: .module)
        } else {
            .verbatim(RefString(verbatim: ""))
        }
        prompter.showSheet(title: LocalizedStringResource("pull.diverged.title", defaultValue: "Branches have diverged", bundle: .module), summary: summary, details: GitFailureText.details(of: error), actions: [
            FailureAction(title: LocalizedStringResource("pull.diverged.rebase", defaultValue: "Pull using rebase", bundle: .module)) { [weak self] in self?.pull(PullVariant(mode: .rebase)) },
            FailureAction(title: LocalizedStringResource("pull.diverged.merge", defaultValue: "Pull using merge", bundle: .module)) { [weak self] in self?.pull(PullVariant(mode: .merge)) },
        ])
    }

    // MARK: Any branch

    func pull(_ branch: Ref) {
        let repository = viewModel.repository
        Task {
            // git moves a checked-out branch only with its working tree: the one shown here takes the normal pull, one in another worktree a fast-forward pull there, and one checked out nowhere moves as a ref.
            let owner: Worktree?
            do {
                owner = try await repository.worktree(checkingOut: branch)
            } catch {
                return prompter.report(error, title: LocalizedStringResource("failure.branch.notPulled", defaultValue: "\(branch.pill) not pulled", bundle: .module))
            }
            if let owner, viewModel.isCurrent(owner) { return pull(PullVariant(mode: defaultMode)) }
            let fastForwardOnly = PullVariant(mode: .fastForwardOnly)
            var result: BranchUpdate
            do {
                result = try await viewModel.write(operation: fastForwardOnly.commandLine) { if let owner { try await owner.pull(fastForwardOnly) } else { try await repository.fastForwardToUpstream(branch) } }
            } catch let error as GitError where error.kind == .divergedPull {
                let counts = await repository.branch(branch)
                result = BranchUpdate(outcome: .diverged(ahead: counts?.ahead ?? 0, behind: counts?.behind ?? 0), commandLine: fastForwardOnly.commandLine)
            } catch {
                await viewModel.refresh(note: nil, focus: .followHead)
                prompter.report(error, title: LocalizedStringResource("failure.branch.notPulled", defaultValue: "\(branch.pill) not pulled", bundle: .module))
                return
            }
            let commandLine = owner.map { "git -C \($0.path) " + fastForwardOnly.arguments.joined(separator: " ") } ?? result.commandLine ?? ""
            // The pull needed the upstream, so only a race can lose it here; the last read one stands in then.
            guard let upstream = await repository.branch(branch)?.upstream?.trackingBranch ?? viewModel.snapshot.refs.branch(branch)?.upstream?.trackingBranch else {
                await viewModel.refresh(note: commandLine, focus: .followHead)
                return
            }
            switch result.outcome {
            case .integrated:
                // A fast-forward-only pull never integrates; the refresh shows whatever happened.
                await viewModel.refresh(note: commandLine, focus: .followHead)
            case .fastForwarded(let commits):
                let summary = Self.fastForwarded(branch, by: commits, to: upstream, in: owner, conflicted: result.localChangesConflicted)
                await viewModel.refresh(note: summary.plain + " · " + commandLine, focus: .followHead)
                prompter.toast(summary)
            case .upToDate(let reported):
                let ahead = owner == nil ? reported : await repository.branch(branch)?.ahead ?? 0
                let summary: RefString = if ahead > 0 {
                    RefString(LocalizedStringResource("branch.pull.upToDateUnpushed", defaultValue: "\(branch.pill) is up to date with \(upstream.pill), \(ahead) local commits not pushed yet", bundle: .module))
                } else {
                    RefString(LocalizedStringResource("branch.pull.upToDate", defaultValue: "\(branch.pill) is up to date with \(upstream.pill)", bundle: .module))
                }
                await viewModel.refresh(note: summary.plain + " · " + commandLine)
                prompter.toast(summary)
            case .diverged(let ahead, let behind):
                let diverged = String(localized: "branch.pull.diverged", defaultValue: "\(branch.shortName) has diverged from \(upstream.shortName)", bundle: .module, comment: "Status line; the arguments are a local branch and its upstream.")
                await viewModel.refresh(note: diverged + " · " + commandLine)
                await offerWayOut(branch: branch, upstream: upstream, ahead: ahead, behind: behind, in: owner)
            }
        }
    }

    /// A pull in another worktree carries its local changes; only there can bringing them back conflict.
    private static func fastForwarded(_ branch: Ref, by commits: Int, to upstream: Ref, in worktree: Worktree?, conflicted: Bool) -> RefString {
        let name = branch.pill.marked
        let target = upstream.pill.marked
        guard let worktree else { return RefString(LocalizedStringResource("branch.pull.fastForwarded", defaultValue: "Fast-forwarded \(name) by \(commits) commits to \(target)", bundle: .module)) }
        let folder = worktree.pill.marked
        if conflicted {
            return RefString(LocalizedStringResource("branch.pull.fastForwardedInWorktreeConflicts", defaultValue: "Fast-forwarded \(name) by \(commits) commits to \(target) (in worktree \(folder)); local changes came back with conflicts, the stash “autostash” stays", bundle: .module))
        }
        return RefString(LocalizedStringResource("branch.pull.fastForwardedInWorktree", defaultValue: "Fast-forwarded \(name) by \(commits) commits to \(target) (in worktree \(folder))", bundle: .module))
    }

    // MARK: Diverged

    /// Nothing merges or rebases on its own: the branch can be checked out and pulled with the normal pull, or reset to its upstream.
    /// A branch checked out in another worktree is pulled there, so the tab moves to that worktree instead.
    private func offerWayOut(branch: Ref, upstream: Ref, ahead: Int, behind: Int, in owner: Worktree?) async {
        let title = LocalizedStringResource("branch.diverged.title", defaultValue: "Branch and Upstream have diverged", bundle: .module)
        let names = RefString(marked: branch.pill.marked + " ↔ " + upstream.pill.marked)
        let counts = RefString(LocalizedStringResource("branch.pull.divergedInfo", defaultValue: "Local has \(Self.newCommits(ahead)), the upstream \(Self.newCommits(behind)).", bundle: .module))
        if let worktree = owner {
            let folder = worktree.path.name
            let info = RefString(LocalizedStringResource("branch.pull.divergedInWorktree", defaultValue: "Pull in its worktree \(worktree.pill).", bundle: .module))
            let switchTo = Confirmation<Bool>.Button(title: String(localized: "worktree.action.switchTo", defaultValue: "Switch to Worktree \(folder)", bundle: .module), choice: true)
            if await prompter.confirm(Confirmation(title: RefString(title), names: names, info: info, buttons: [switchTo, .cancel])).isConfirmed { onSwitchWorktree?(worktree) }
            return
        }
        let checkoutButton = Confirmation<DivergedWayOut>.Button(title: String(localized: "branch.pull.checkoutAndPull", defaultValue: "Checkout and Pull…", bundle: .module), choice: .checkoutAndPull)
        let resetButton = Confirmation<DivergedWayOut>.Button(title: String(localized: "branch.pull.resetTo", defaultValue: "Reset to \(upstream.shortName)", bundle: .module), choice: .reset)
        switch await prompter.confirm(Confirmation(title: RefString(title), names: names, info: counts, buttons: [checkoutButton, resetButton, .cancel])).choice {
        case .checkoutAndPull: await checkoutAndPull(branch)
        case .reset: await reset(branch, to: upstream)
        case nil: break
        }
    }

    private enum DivergedWayOut { case checkoutAndPull, reset }

    private func checkoutAndPull(_ branch: Ref) async {
        switch await viewModel.checkout(.localBranch(branch)) {
        case .done:
            // The toolbar's pull works on what it last read, which was the branch before the checkout.
            await status.refresh().value
            pull(PullVariant(mode: defaultMode))
        case .changesLeftInStash(let conflict):
            prompter.report(GitError(arguments: ["switch", branch.shortName], exitCode: 1, stderr: conflict.conflictedPaths.joined(separator: "\n")), title: LocalizedStringResource("failure.branch.switchedNotPulled", defaultValue: "Switched, but the carried-over changes conflict; not pulled", bundle: .module))
        case .failed(let error):
            prompter.report(error, title: LocalizedStringResource("failure.checkout.notCheckedOut", defaultValue: "\(branch.pill) not checked out", bundle: .module))
        }
    }

    /// Runs without asking again: the status line offers Undo, which brings the local commits back. The reset refuses if the branch moved meanwhile.
    private func reset(_ branch: Ref, to upstream: Ref) async {
        let repository = viewModel.repository
        guard let head = try? await repository.commit(of: branch.revision) else { return }
        do {
            try await viewModel.write(undo: .branch(branch), operation: "git update-ref \(branch)") { try await repository.updateBranch(branch, to: Revision("\(branch.shortName)@{upstream}"), expecting: head) }
            let done = String(localized: "branch.reset.done", defaultValue: "\(branch.shortName) reset to \(upstream.shortName)", bundle: .module)
            await viewModel.refresh(note: done + " · git update-ref \(branch)", focus: .followHead)
            prompter.toast(RefString(LocalizedStringResource("branch.reset.done", defaultValue: "\(branch.pill) reset to \(upstream.pill)", bundle: .module)))
        } catch {
            await viewModel.refresh(note: nil, focus: .followHead)
            prompter.report(error, title: LocalizedStringResource("failure.branch.notReset", defaultValue: "\(branch.pill) not reset", bundle: .module))
        }
    }

    /// A count of its own inside the diverged message, which names two of them.
    private static func newCommits(_ count: Int) -> String {
        String(localized: "branch.pull.newCommits", defaultValue: "\(count) new commits", bundle: .module, comment: "One side's count in “Local has 2 new commits, origin/main has 1 new commit.”")
    }
}
