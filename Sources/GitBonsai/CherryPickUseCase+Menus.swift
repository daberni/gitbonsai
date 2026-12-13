import Foundation
import GitBonsaiCore
import GitEngine

extension CherryPickUseCase: CommitMenuContributing {
    func sections(for row: CommitMenuContext, subject _: PillRef?) -> MenuSections {
        guard let branch = row.state.currentBranch, !row.isReachableFromHead else { return MenuSections() }
        let commit = row.commit
        return MenuSections(integrate: [MenuEntry(LocalizedStringResource("commit.menu.cherryPick", defaultValue: "Cherry-Pick \(commit.id.pill) onto \(branch.pill)", bundle: .module)) { [weak self] in self?.cherryPick(commit) }.movingHead])
    }
}
