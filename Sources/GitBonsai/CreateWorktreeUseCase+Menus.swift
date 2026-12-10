import Foundation
import GitBonsaiCore
import GitEngine

extension CreateWorktreeUseCase: BranchMenuContributing, CommitMenuContributing {
    func sections(for menu: BranchMenuContext) -> MenuSections {
        guard menu.place == .sidebar, menu.remote != nil || menu.snapshot.canCreateWorktree(for: menu.ref, currentBranch: menu.state.currentBranch) else { return MenuSections() }
        return creationSection(start: .ref(menu.ref))
    }

    func sections(for row: CommitMenuContext, subject: PillRef?) -> MenuSections {
        if case .branch(let name) = subject {
            let (local, remotes) = row.branches(named: name)
            if let local, row.snapshot.canCreateWorktree(for: local, currentBranch: row.state.currentBranch) {
                return creationSection(start: .ref(local))
            }
            if local == nil, remotes.count == 1, let remote = remotes.first {
                return creationSection(start: .ref(remote))
            }
        }
        return creationSection(start: .commit(row.commit))
    }

    private func creationSection(start: CreationStart) -> MenuSections {
        let entry = MenuEntry(LocalizedStringResource("commit.menu.createWorktree", defaultValue: "Create Worktree…", bundle: .module)) { [weak self] in self?.delegate?.showWorktreeCreation(from: start) }
        return MenuSections(create: [entry])
    }
}
