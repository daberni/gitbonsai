import Foundation
import GitBonsaiCore
import GitEngine

extension DeleteBranchUseCase: BranchMenuContributing {
    func sections(for menu: BranchMenuContext) -> MenuSections {
        let ref = menu.ref
        if let remote = menu.remote, !menu.sharesLocalPill {
            let entry = MenuEntry(LocalizedStringResource("branch.menu.deleteAsking", defaultValue: "Delete \(ref.pill)…", bundle: .module)) { [weak self] in self?.deleteRemote(remote.branchOnRemote, on: remote.remote) }
            return MenuSections(remove: [entry])
        }
        guard ref.kind == .branch, !menu.state.isCheckedOut(ref) else { return MenuSections() }
        let worktree = menu.state.otherWorktree(checkingOut: ref)
        let hasOwnCommits = menu.snapshot.refs.branch(ref).map { !menu.state.isKeptByAnotherBranch($0.commit, deleting: ref) } ?? true
        let asksBeforeDeleting = worktree != nil || hasOwnCommits
        let title = asksBeforeDeleting ? LocalizedStringResource("branch.menu.deleteAsking", defaultValue: "Delete \(ref.pill)…", bundle: .module) : LocalizedStringResource("branch.menu.delete", defaultValue: "Delete \(ref.pill)", bundle: .module)
        var entries = [MenuEntry(title) { [weak self] in self?.delete(ref, worktree: worktree) }]
        if menu.snapshot.hasRemoteCounterpart(of: ref) {
            entries.append(MenuEntry(LocalizedStringResource("branch.menu.deleteBranches", defaultValue: "Delete Branches…", bundle: .module)) { [weak self] in self?.deleteEverywhere(ref, worktree: worktree) })
        }
        return MenuSections(remove: entries)
    }
}
