import Foundation
import GitBonsaiCore
import GitEngine

extension SyncTagUseCase: TagMenuContributing {
    func sections(for name: Ref, commit: ObjectName?, state: RepositoryState) -> MenuSections {
        let states = state.remoteStates(ofTag: name)
        if commit == nil, state.snapshot.refs.tag(name) == nil {
            let entries = TagRules.remotesOnlyHaving(states).map { remote in
                MenuEntry(LocalizedStringResource("tag.menu.fetchFrom", defaultValue: "Fetch from \(remote.pill)", bundle: .module)) { [weak self] in self?.fetch(name, from: remote) }
            }
            return MenuSections(sync: entries)
        }
        let entries = TagRules.remotesForPush(states).map { remote in
            MenuEntry(LocalizedStringResource("tag.menu.pushTo", defaultValue: "Push \(name.pill) to \(remote.pill)", bundle: .module)) { [weak self] in self?.push(name, to: remote) }
        }
        return MenuSections(sync: entries)
    }
}
