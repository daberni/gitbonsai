import Foundation
import GitBonsaiCore
import GitEngine

extension RevertCommitUseCase: CommitMenuContributing {
    func sections(for row: CommitMenuContext, subject _: PillRef?) -> MenuSections {
        guard row.state.currentBranch != nil, row.isReachableFromHead else { return MenuSections() }
        let commit = row.commit
        return MenuSections(integrate: [MenuEntry(LocalizedStringResource("commit.menu.revert", defaultValue: "Revert \(commit.id.pill)", bundle: .module)) { [weak self] in self?.revert(commit) }.movingHead])
    }
}
