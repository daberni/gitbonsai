import Foundation
import GitBonsaiCore
import GitEngine

extension RemoveWorktreeUseCase: WorktreeMenuContributing {
    func sections(for worktree: Worktree, isShown: Bool, in place: WorktreeMenuPlace) -> MenuSections {
        if worktree.isPrunable {
            let entry = MenuEntry(LocalizedStringResource("common.remove", defaultValue: "Remove", bundle: .module)) { [weak self] in self?.removeMissing(worktree) }
            return MenuSections(remove: [entry])
        }
        guard !worktree.isMain else { return MenuSections() }
        let currentReason = isShown ? String(localized: "worktree.menu.currentlyOpen", defaultValue: "Currently open", bundle: .module, comment: "Why the worktree shown in this tab cannot be removed.") : nil
        let title = place == .historyPill ? LocalizedStringResource("worktree.menu.removeWorktree", defaultValue: "Remove Worktree…", bundle: .module) : LocalizedStringResource("worktree.menu.remove", defaultValue: "Remove…", bundle: .module)
        let entry = MenuEntry.action(title, disabledBecause: currentReason) { [weak self] in self?.remove(worktree) }
        return MenuSections(remove: [entry])
    }
}
