import Foundation
import GitBonsaiCore
import GitEngine

extension BranchFromStashUseCase: StashMenuContributing {
    func sections(for id: ObjectName, state: RepositoryState) -> MenuSections {
        MenuSections(create: entry(for: id, state: state).map { [$0] } ?? [])
    }

    func entry(for id: ObjectName, state: RepositoryState) -> MenuEntry? {
        guard state.snapshot.stashesByCommit[id] != nil else { return nil }
        return MenuEntry(LocalizedStringResource("commit.menu.createBranch", defaultValue: "Create Branch…", bundle: .module)) { [weak self, weak state] in
            if let stash = state?.snapshot.stashesByCommit[id] { self?.createBranch(stash) }
        }
    }
}
