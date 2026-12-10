import Foundation
import GitBonsaiCore
import GitEngine

extension DropStashUseCase: StashMenuContributing {
    func sections(for id: ObjectName, state: RepositoryState) -> MenuSections {
        MenuSections(remove: entry(for: id, state: state).map { [$0] } ?? [])
    }

    func entry(for id: ObjectName, state: RepositoryState) -> MenuEntry? {
        guard state.snapshot.stashesByCommit[id] != nil else { return nil }
        return MenuEntry(LocalizedStringResource("stash.action.drop", defaultValue: "Drop Stash…", bundle: .module)) { [weak self, weak state] in
            if let stash = state?.snapshot.stashesByCommit[id] { self?.drop(stash) }
        }
    }
}
