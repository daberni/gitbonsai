import Foundation
import GitBonsaiCore
import GitEngine

extension WorktreeLockUseCase: WorktreeMenuContributing {
    func sections(for worktree: Worktree, isShown _: Bool, in _: WorktreeMenuPlace) -> MenuSections {
        guard !worktree.isMain, !worktree.isPrunable else { return MenuSections() }
        if worktree.isLocked {
            let entry = MenuEntry(LocalizedStringResource("worktree.menu.unlock", defaultValue: "Unlock", bundle: .module)) { [weak self] in self?.unlock(worktree.path) }
            return MenuSections(change: [entry])
        }
        let entry = MenuEntry(LocalizedStringResource("worktree.menu.lock", defaultValue: "Lock…", bundle: .module)) { [weak self] in self?.lock(worktree) }
        return MenuSections(change: [entry])
    }
}
