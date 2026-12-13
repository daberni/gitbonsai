import Foundation
import GitBonsaiCore
import GitEngine

extension InteractiveRebaseUseCase: CommandProvider, CommitMenuContributing {
    func commands(_ state: CommandRules.State) -> [Command] {
        [Command(.rebaseInteractive, context: state.branch?.shortName, blocker: CommandRules.movingCurrentBranch(state), action: .choose(placeholder: LocalizedStringResource("rebase.command.ontoPlaceholder", defaultValue: "Rebase onto branch or tag", bundle: .module)) { [weak self] in self?.interactiveRebaseChoices() ?? [] })]
    }

    /// Branches and tags to rebase the current branch onto, with the base the commit menu would detect.
    /// A target on the branch's own line rebases in place; one that is not loaded in the history yet cannot open the sheet.
    private func interactiveRebaseChoices() -> [Command] {
        candidates().map { candidate in
            let ref = candidate.ref
            let glyph: Glyph = switch ref.kind {
            case .branch: .localBranch(checkedOutIn: candidate.worktree)
            case .tag: .tag
            default: .cloud
            }
            guard let commit = candidate.commit else {
                return Command(id: ref.rawValue, title: .verbatim(ref.shortName), glyph: .glyph(glyph), disabledReason: LocalizedStringResource("rebase.command.notLoaded", defaultValue: "Not in the loaded history", bundle: .module), action: .run {})
            }
            return Command(id: ref.rawValue, title: .verbatim(ref.shortName), glyph: .glyph(glyph), context: commit.id.short, disabledReason: candidate.blocker.map { .verbatim($0.reason) }, action: .run { [weak self] in self?.planRebase(onto: candidate) })
        }
    }

    func sections(for row: CommitMenuContext, subject _: PillRef?) -> MenuSections {
        let commit = row.commit
        guard let steps = steps(for: commit) else { return MenuSections() }
        let branch = steps.branch
        let changes: [MenuEntry] = [
            .action(LocalizedStringResource("rebase.menu.moveUp", defaultValue: "Move up", bundle: .module), disabledBecause: steps.moveUp.map(\.reason)) { [weak self] in self?.singleStep(.moveUp, commit, branch: branch) },
            .action(LocalizedStringResource("rebase.menu.moveDown", defaultValue: "Move down", bundle: .module), disabledBecause: steps.moveDown.map(\.reason)) { [weak self] in self?.singleStep(.moveDown, commit, branch: branch) },
        ]
        let drop = MenuEntry.action(LocalizedStringResource("rebase.menu.drop", defaultValue: "Drop \(commit.id.pill)", bundle: .module), disabledBecause: steps.drop.map(\.reason)) { [weak self] in self?.singleStep(.drop, commit, branch: branch) }
        return MenuSections(remove: [drop.movingHead], change: changes.map(\.movingHead))
    }
}
