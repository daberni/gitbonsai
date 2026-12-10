import Foundation
import GitBonsaiCore
import GitEngine

extension CheckoutUseCase: CommandProvider, CommitMenuContributing, BranchMenuContributing {
    func commands(_ state: CommandRules.State) -> [Command] {
        [Command(.checkout, context: state.branch?.shortName, blocker: CommandRules.movingHead(operation: state.operation), action: .choose(placeholder: LocalizedStringResource("checkout.command.searchPlaceholder", defaultValue: "Search Branches", bundle: .module)) { [weak self] in self?.checkoutChoices() ?? [] })]
    }

    func sections(for row: CommitMenuContext, subject _: PillRef?) -> MenuSections {
        let commit = row.commit
        let target = CheckoutTarget.commit(commit.id)
        guard blocker(for: target) != .checkedOut else { return MenuSections() }
        let entry = MenuEntry(LocalizedStringResource("checkout.choice.commit", defaultValue: "Checkout Commit \(commit.id.pill) (Detached HEAD)", bundle: .module)) { [weak self] in self?.perform(target) }
        return MenuSections(goThere: [entry.movingHead])
    }

    /// Local branches with the sidebar's glyphs, then remote branches; the checked-out branch stays listed, greyed out.
    /// A branch checked out in another worktree switches there, as a double-click in the sidebar does.
    private func checkoutChoices() -> [Command] {
        let snapshot = state.snapshot
        let locals = snapshot.refs.branches.map { branch in
            let ref = branch.ref
            let isCheckedOut = state.isCheckedOut(ref)
            let worktree = isCheckedOut ? nil : snapshot.worktreesByBranch[ref]
            let context = worktree.map { String(localized: "checkout.command.inWorktree", defaultValue: "in worktree \($0.path.name)", bundle: .module, comment: "Where a branch in the checkout list is checked out.") }
            let target = CheckoutTarget.localBranch(ref)
            return Command(id: ref.rawValue, title: .verbatim(ref.shortName), glyph: .glyph(isCheckedOut ? .check : .localBranch(checkedOutIn: worktree)), context: context, blocker: blocker(for: target), action: .run { [weak self] in
                self?.perform(target)
            })
        }
        let remotes = snapshot.refs.remoteTrackingBranches.map { remoteBranch in
            let remote = remoteBranch.remote
            let branch = remoteBranch.branchOnRemote
            let target = CheckoutTarget.remoteBranch(remote: remote, branch: branch)
            return Command(id: remoteBranch.ref.rawValue, title: .verbatim(remoteBranch.name), glyph: .glyph(.cloud), context: remote.name, blocker: blocker(for: target), action: .run { [weak self] in
                self?.perform(target)
            })
        }
        return locals + remotes
    }

    func sections(for menu: BranchMenuContext) -> MenuSections {
        let ref = menu.ref
        if ref.kind == .branch {
            guard !state.isCheckedOut(ref), state.otherWorktree(checkingOut: ref) == nil else { return MenuSections() }
            let entry = MenuEntry(LocalizedStringResource("checkout.action.branch", defaultValue: "Checkout \(ref.pill)", bundle: .module)) { [weak self] in self?.perform(.localBranch(ref)) }
            return MenuSections(goThere: [entry.movingHead])
        }
        guard let remote = menu.remote, !menu.sharesLocalPill, let branch = checkoutBranch(for: remote) else { return MenuSections() }
        let target = CheckoutTarget.remoteBranch(remote: remote.remote, branch: remote.branchOnRemote)
        let title = LocalizedStringResource("checkout.action.branch", defaultValue: "Checkout \(branch.pill)", bundle: .module)
        let entry = MenuEntry.action(title, disabledBecause: blocker(for: target)?.reason.text) { [weak self] in self?.perform(target) }
        return MenuSections(goThere: [entry])
    }
}
