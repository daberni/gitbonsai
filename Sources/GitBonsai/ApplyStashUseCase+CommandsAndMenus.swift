import Foundation
import GitBonsaiCore
import GitEngine

extension ApplyStashUseCase: CommandProvider, StashMenuContributing {
    func commands(_ state: CommandRules.State) -> [Command] {
        [Command(.pop, subtitle: state.stashCount > 0 ? "stash@{0}" : nil, blocker: CommandRules.pop(state), action: .run { [weak self] in self?.popNewest() })]
    }

    func sections(for id: ObjectName, state: RepositoryState) -> MenuSections {
        MenuSections(integrate: [applyEntry(for: id, state: state), popEntry(for: id, state: state)])
    }

    func applyEntry(for id: ObjectName, state: RepositoryState) -> MenuEntry {
        entry(LocalizedStringResource("stash.action.apply", defaultValue: "Apply Stash", bundle: .module), for: id, state: state) { [weak self] in self?.apply($0) }
    }

    func popEntry(for id: ObjectName, state: RepositoryState) -> MenuEntry {
        entry(CommandSpec.pop.title, for: id, state: state) { [weak self] in self?.pop($0) }
    }

    private func entry(_ title: LocalizedStringResource, for id: ObjectName, state: RepositoryState, perform: @escaping (StashEntry) -> Void) -> MenuEntry {
        let blocker = CommandRules.movingHead(operation: state.operationProgress?.kind)
        return MenuEntry.action(title, disabledBecause: blocker?.reason.text) { [weak state] in
            guard let stash = state?.snapshot.stashesByCommit[id] else { return }
            perform(stash)
        }
    }
}
