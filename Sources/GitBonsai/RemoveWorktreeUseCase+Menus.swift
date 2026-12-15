import Foundation
import GitBonsaiCore
import GitEngine

extension RemoveWorktreeUseCase: WorktreeMenuContributing, BranchMenuContributing {
    func sections(for worktree: Worktree, isShown: Bool) -> MenuSections {
        if worktree.isPrunable {
            let entry = MenuEntry(LocalizedStringResource("common.remove", defaultValue: "Remove", bundle: .module)) { [weak self] in self?.removeMissing(worktree) }
            return MenuSections(remove: [entry])
        }
        guard !worktree.isMain else { return MenuSections() }
        let currentReason = isShown ? String(localized: "worktree.menu.currentlyOpen", defaultValue: "Currently open", bundle: .module, comment: "Why the worktree shown in this tab cannot be removed.") : nil
        let entry = MenuEntry.action(LocalizedStringResource("worktree.menu.remove", defaultValue: "Remove…", bundle: .module), disabledBecause: currentReason) { [weak self] in self?.remove(worktree) }
        return MenuSections(remove: [entry])
    }

    /// A branch checked out in another worktree offers to remove that worktree next to deleting the branch.
    func sections(for menu: BranchMenuContext) -> MenuSections {
        let ref = menu.ref
        guard ref.kind == .branch, !menu.state.isCheckedOut(ref), let worktree = menu.state.otherWorktree(checkingOut: ref), !worktree.isMain else { return MenuSections() }
        let entry = MenuEntry(LocalizedStringResource("branch.menu.removeWorktree", defaultValue: "Remove Worktree…", bundle: .module)) { [weak self] in
            if worktree.isPrunable { self?.removeMissing(worktree) } else { self?.remove(worktree) }
        }
        return MenuSections(remove: [entry])
    }
}
