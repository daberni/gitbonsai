import Foundation
import GitBonsaiCore
import GitEngine

extension CherryPickUseCase: CommitMenuContributing {
    func sections(for row: CommitMenuContext, subject _: PillRef?) -> MenuSections {
        let entry = entry(for: row)
        guard entry.isEnabled else { return MenuSections() }
        return MenuSections(integrate: [entry])
    }

    /// Cherry-Pick for `row`, disabled with the reason when the rule blocks it; the history menu leaves a blocked one out, the detail panel shows it disabled.
    func entry(for row: CommitMenuContext) -> MenuEntry {
        let commit = row.commit
        let blocker = CommandRules.cherryPick(currentBranch: row.state.currentBranch, isReachableFromHead: row.isReachableFromHead)
        let title: LocalizedStringResource
        if let branch = row.state.currentBranch {
            title = LocalizedStringResource("commit.menu.cherryPick", defaultValue: "Cherry-Pick \(commit.id.pill) onto \(branch.pill)", bundle: .module)
        } else {
            title = DetailView.cherryPickTitle
        }
        var entry = MenuEntry(title) { [weak self] in self?.cherryPick(commit) }.movingHead
        entry.disabledReason = blocker?.reason.text
        return entry
    }
}
