import Foundation
import GitBonsaiCore
import GitEngine

extension SquashUseCase: CommitMenuContributing, CommandProvider {
    /// The entry belongs to a row selected with other commits.
    func sections(for row: CommitMenuContext, subject _: PillRef?) -> MenuSections {
        let commit = row.commit
        let selected = selectedCommitIDs?() ?? []
        guard selected.count > 1, selected.contains(commit.id) else { return MenuSections() }
        let entry = MenuEntry.action(CommandSpec.squash.title, disabledBecause: blocker(for: selected)?.reason.text) { [weak self] in self?.squash(selected) }
        return MenuSections(change: [entry.movingHead])
    }

    func commands(_: CommandRules.State) -> [Command] {
        let selected = selectedCommitIDs?() ?? []
        let blocker = blocker(for: selected)
        let context = selected.count > 1 ? String(localized: "common.commitCount", defaultValue: "\(selected.count) commits", bundle: .module) : nil
        return [Command(.squash, subtitle: context, blocker: blocker, action: .run { [weak self] in self?.squash(selected) })]
    }
}
