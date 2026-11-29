import AppKit
import GitEngine

extension CheckoutUseCase: CommandProvider {
    func commands(_ state: RepositoryCommandState) -> [Command] {
        [Command(.checkout, context: state.branch?.shortName, blocker: CommandRules.checkout(state), action: .choose(placeholder: LocalizedStringResource("checkout.command.searchPlaceholder", defaultValue: "Search Branches", bundle: .module)) { [weak self] in self?.branchChoices() ?? [] })]
    }

    /// Local branches with the sidebar's glyphs, then remote branches; the checked-out branch stays listed, greyed out.
    /// A branch checked out in another worktree switches there, as a double-click in the sidebar does.
    private func branchChoices() -> [Command] {
        let elsewhere = viewModel.branchesInOtherWorktrees
        var commands: [Command] = []
        for ref in viewModel.refs.branches.map(\.ref) {
            let worktree = elsewhere[ref]
            let context = worktree.map { String(localized: "checkout.command.inWorktree", defaultValue: "in worktree \(($0.path as NSString).lastPathComponent)", bundle: .module, comment: "Where a branch in the checkout list is checked out.") }
            commands.append(Command(id: ref.rawValue, title: .verbatim(ref.shortName), glyph: .glyph(viewModel.isCheckedOut(ref) ? .check : .localBranch(checkedOutIn: viewModel.branchesInOtherWorktrees[ref])), context: context, disabledReason: viewModel.isCheckedOut(ref) ? LocalizedStringResource("checkout.command.checkedOut", defaultValue: "Checked out", bundle: .module) : nil) { [weak self] in
                self?.perform(.localBranch(ref), worktreePath: worktree?.path)
            })
        }
        for remoteBranch in viewModel.refs.remoteTrackingBranches where !remoteBranch.name.hasSuffix("/HEAD") {
            let remote = remoteBranch.remote
            let branch = remoteBranch.branchOnRemote
            commands.append(Command(id: remoteBranch.ref.rawValue, title: .verbatim(remoteBranch.name), glyph: .glyph(.cloud), context: remote.name) { [weak self] in
                self?.perform(.remoteBranch(remote: remote, branch: branch), worktreePath: nil)
            })
        }
        return commands
    }
}
