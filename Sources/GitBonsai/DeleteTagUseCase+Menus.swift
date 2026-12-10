import Foundation
import GitBonsaiCore
import GitEngine

extension DeleteTagUseCase: TagMenuContributing {
    func sections(for name: Ref, commit: ObjectName?, state: RepositoryState) -> MenuSections {
        guard let commit = commit ?? state.snapshot.refs.tag(name)?.commit else {
            let entries = TagRules.remotesOnlyHaving(state.remoteStates(ofTag: name)).map { remote in
                MenuEntry(LocalizedStringResource("tag.menu.deleteOn", defaultValue: "Delete on \(remote.pill)…", bundle: .module)) { [weak self] in self?.deleteRemotely(name, on: remote) }
            }
            return MenuSections(remove: entries)
        }
        return MenuSections(remove: [localEntry(name, at: commit)])
    }

    func localEntry(_ name: Ref, at commit: ObjectName) -> MenuEntry {
        let asks = !remoteDeletions(name).isEmpty || !state.isKeptByAnotherBranch(commit, deleting: name)
        let title: LocalizedStringResource = asks ? LocalizedStringResource("tag.menu.deleteAsking", defaultValue: "Delete \(name.pill)…", bundle: .module) : LocalizedStringResource("tag.menu.delete", defaultValue: "Delete \(name.pill)", bundle: .module)
        // The remotes are read again when the entry is chosen: one may have answered since the menu opened.
        return MenuEntry(title) { [weak self] in
            if let self { delete(name, remoteCandidates: remoteDeletions(name)) }
        }
    }

    private func remoteDeletions(_ name: Ref) -> [(remote: Remote, isChecked: Bool)] {
        TagRules.remoteDeletions(state.remoteStates(ofTag: name))
    }
}
